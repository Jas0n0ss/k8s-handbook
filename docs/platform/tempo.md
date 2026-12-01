---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "链路追踪原理、OpenTelemetry Operator、kube-prometheus-stack，可选 Loki"
---

# Tempo 与 Grafana：trace、指标、日志三者联动

> Jaeger 擅长「找到一条 trace 看细节」，但链路数据量大了以后，存储成本和「从告警一路查到根因」的体验就成了问题。Grafana Tempo 把 trace 存在便宜的对象存储里，用 TraceQL 查询，还能从 span 直接生成服务拓扑和 RED 指标。本章把上一篇的应用流量同时送进 Tempo，在 Grafana 里打通「指标 → trace → 日志」的跳转。

## 你将学到

- Tempo 的存储模型：不建索引、按块存对象存储、靠 TraceQL 扫描
- 用 Collector 把同一份数据扇出给两个后端，全量与采样分开
- metrics-generator：从 span 生成服务拓扑（service graph）和 RED 指标（span metrics）
- TraceQL 的常用写法：按服务、属性、耗时、状态、结构关系查询
- Grafana 数据源互链：trace → 日志、trace → 指标、日志 → trace、指标 exemplar → trace

## 为什么需要它

| | Jaeger（Elasticsearch 后端） | Tempo |
| --- | --- | --- |
| 存储 | ES 集群，按字段建倒排索引 | 对象存储（S3、GCS、本地磁盘），只存压缩块 |
| 每 TB 成本 | 高（索引膨胀、要 SSD、要副本） | 低（对象存储价格） |
| 按 trace_id 查 | 快 | 快（bloom filter 定位块） |
| 按条件搜索 | 快，依赖索引 | TraceQL 扫描，近期数据快，大范围慢一些 |
| 与指标、日志联动 | 需要额外配置 | Grafana 原生支持 |
| 从 trace 生成指标 | 需要额外组件（SPM） | 内置 metrics-generator |

Tempo 的思路是：**trace 主要靠 trace_id 查，而 trace_id 从别处来**——告警指标上的 exemplar、日志里的 trace_id、用户报错页面上的请求 ID。所以不必为每个字段建索引，把钱省在存储上。

## 核心概念

### 数据流

```mermaid
%% title: trace、指标、日志三者联动
flowchart TB
  app("frontend / backend<br/>自动埋点"):::frontend -- OTLP --> col("otel-collector"):::backend
  col -- 全量 --> t[("Tempo")]:::database
  col -- 尾部采样 --> j[("Jaeger")]:::database
  t -- "metrics-generator<br/>remote write" --> p[("Prometheus")]:::database
  app -- stdout --> al("Alloy"):::backend --> l[("Loki")]:::database
  g("Grafana"):::frontend -.-> t
  g -.-> p
  g -.-> l
```

为什么给 Tempo 全量、给 Jaeger 采样？因为 metrics-generator 基于收到的 span 计算请求数、错误数、耗时分布。如果只给它采样后的数据，错误被 100% 保留而正常请求只留 20%，算出来的错误率会虚高好几倍。

### metrics-generator

Tempo 收到 span 后，metrics-generator 实时计算两类指标并 remote write 到 Prometheus：

| processor | 生成的指标 | 用途 |
| --- | --- | --- |
| `service-graphs` | `traces_service_graph_request_total`、`..._failed_total`、`..._request_server_seconds_bucket` | Grafana 的 Service Graph 拓扑图 |
| `span-metrics` | `traces_spanmetrics_calls_total`、`traces_spanmetrics_latency_bucket` | 每个服务、每个接口的 RED（速率、错误、耗时） |
| `local-blocks` | 无（在本地保留最近的块） | TraceQL metrics 查询（`{ } \| rate()`） |

service graph 的原理：找到一对 CLIENT span 和 SERVER span（后者的父是前者），就记一条 `client → server` 的边。所以两边都必须被埋点。

这意味着即使应用自己没有暴露任何 Prometheus 指标，只要有 trace，就能拿到 RED 指标。

### TraceQL

TraceQL 的基本单位是 span 集合，用 `{ }` 筛选：

| 查询 | 含义 |
| --- | --- |
| `{ resource.service.name = "backend" }` | backend 服务的 span |
| `{ span.http.route = "/price" && span.http.response.status_code >= 500 }` | `/price` 接口的 5xx |
| `{ duration > 500ms }` | 耗时超过 500ms 的 span |
| `{ status = error }` | 状态为 ERROR 的 span |
| `{ resource.service.name = "frontend" } >> { status = error }` | frontend 的后代里有出错的 span |
| `{ span.http.route = "/checkout" } \| count() > 3` | 包含超过 3 个 `/checkout` span 的 trace |
| `{ resource.service.name = "backend" } \| rate() by (span.http.route)` | 按接口统计 span 速率（TraceQL metrics） |

前缀 `resource.` 指资源属性（服务名、Pod 名），`span.` 指 span 属性，不写前缀（如 `.http.route`）两者都匹配但更慢。`>>` 表示后代、`>` 表示直接子节点，这种结构查询是 TraceQL 独有的能力。

### 四种跳转

| 从 | 到 | 怎么实现 |
| --- | --- | --- |
| trace 的 span | 那段时间该服务的日志 | Tempo 数据源 `tracesToLogsV2` |
| trace 的 span | 该服务的 RED 指标 | Tempo 数据源 `tracesToMetrics` |
| 日志行 | 对应的 trace | Loki 数据源 `derivedFields`，正则提取 trace_id |
| 指标图上的点 | 对应的 trace | Prometheus exemplar（指标样本附带 trace_id） |

## 动手实验

### 实验：全量进 Tempo，在 Grafana 里从拓扑查到日志

**目标**：Tempo 接收全量 trace；Prometheus 里出现 metrics-generator 生成的指标；Grafana 能看到 Service Graph；能用 TraceQL 找出错误 trace，并从 trace 跳到 Loki 日志、从日志跳回 trace。

**环境**：

- 已完成[链路追踪原理](tracing)与 [OpenTelemetry Operator](otel-operator) 两篇的实验（Collector、Jaeger、`demo-tracing` 应用在运行）
- 已安装 kube-prometheus-stack，release 名 `prometheus`，namespace `monitoring`（见 [kube-prometheus-stack](prometheus-stack)）
- 可选：Loki + Alloy（见 [Loki 与 Alloy](loki-alloy)），用于 trace 与日志互跳

清单在 [`labs/observability/tracing/tempo/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/tracing/tempo)。

**步骤 1 · 让 Prometheus 接收 remote write 与 exemplar**

```yaml [labs/observability/tracing/tempo/prometheus-values-tempo.yaml]
prometheus:
  prometheusSpec:
    enableRemoteWriteReceiver: true
    enableFeatures:
      - exemplar-storage
```

```bash
cd labs/observability/tracing/tempo
helm upgrade prometheus prometheus-community/kube-prometheus-stack -n monitoring \
  --reuse-values -f prometheus-values-tempo.yaml
kubectl -n monitoring rollout status statefulset/prometheus-prometheus-kube-prometheus-prometheus
kubectl -n monitoring get prometheus -o jsonpath='{.items[0].spec.enableRemoteWriteReceiver}{"\n"}'
```

```console
true
```

**步骤 2 · 安装 Tempo**

Tempo 的 Helm chart 已从 `grafana/helm-charts` 迁到 `grafana-community/helm-charts`，旧仓库停在 Tempo 2.9。

```yaml [labs/observability/tracing/tempo/tempo-values.yaml]
tempo:
  retention: 72h
  reportingEnabled: false
  receivers:
    otlp:
      protocols:
        grpc:
          endpoint: 0.0.0.0:4317
        http:
          endpoint: 0.0.0.0:4318
  storage:
    trace:
      backend: local
      local:
        path: /var/tempo/traces
      wal:
        path: /var/tempo/wal
  metricsGenerator:
    enabled: true
    remoteWriteUrl: http://prometheus-kube-prometheus-prometheus.monitoring.svc:9090/api/v1/write
    processor:
      service_graphs:
        dimensions: [k8s.namespace.name]
      span_metrics:
        dimensions: [k8s.namespace.name, http.response.status_code]
    storage:
      path: /var/tempo/generator
  overrides:
    defaults:
      metrics_generator:
        processors: [service-graphs, span-metrics, local-blocks]
  resources:
    requests:
      cpu: 200m
      memory: 512Mi
    limits:
      memory: 2Gi

persistence:
  enabled: true
  size: 10Gi
```

- `backend: local` 把块写在 PVC 上，实验够用。生产改成 `s3`，指向 SeaweedFS 或云对象存储（参考 [Velero](velero) 里的 SeaweedFS 部署）。
- `dimensions` 决定生成的指标带哪些额外标签。别放高基数属性（用户 ID、订单号），否则 Prometheus 的时间序列会爆炸。

```bash
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo update
helm install tempo grafana-community/tempo --version 3.2.1 -n observability -f tempo-values.yaml
kubectl -n observability rollout status statefulset/tempo
kubectl -n observability get svc tempo
```

```console
NAME    TYPE        CLUSTER-IP     PORT(S)
tempo   ClusterIP   10.96.140.12   3200/TCP,4317/TCP,4318/TCP,...
```

3200 是查询 API，4317/4318 是 OTLP 接收端口。

**步骤 3 · Collector 扇出到 Tempo**

```yaml [labs/observability/tracing/tempo/collector-values.yaml（pipelines 部分）]
exporters:
  otlp_grpc/jaeger:
    endpoint: jaeger.observability.svc.cluster.local:4317
    tls:
      insecure: true
  otlp_grpc/tempo:
    endpoint: tempo.observability.svc.cluster.local:4317
    tls:
      insecure: true
service:
  pipelines:
    traces/all:
      receivers: [otlp]
      processors: [memory_limiter, attributes/scrub, batch]
      exporters: [otlp_grpc/tempo]
    traces/sampled:
      receivers: [otlp]
      processors: [memory_limiter, attributes/scrub, tail_sampling, batch]
      exporters: [otlp_grpc/jaeger, debug]
```

同一个 `otlp` 接收器可以被多条 pipeline 引用，每条 pipeline 拿到一份完整副本。pipeline 名用 `traces/<后缀>` 区分。

```bash
helm upgrade otel-collector open-telemetry/opentelemetry-collector --version 0.184.1 \
  -n observability -f collector-values.yaml
kubectl -n observability rollout status deploy/otel-collector
```

**步骤 4 · 验证 Tempo 收到数据**

```bash
kubectl -n observability port-forward svc/tempo 3200:3200 &
sleep 2
curl -s "localhost:3200/api/search?tags=service.name%3Dfrontend&limit=3" | jq '.traces[] | {traceID, rootServiceName, rootTraceName, durationMs}'
```

```json
{
  "traceID": "6e0c63257de34c926f9efcd03927272e",
  "rootServiceName": "frontend",
  "rootTraceName": "GET /checkout",
  "durationMs": 34
}
```

按 trace_id 取完整 trace：

```bash
TID=$(curl -s "localhost:3200/api/search?tags=service.name%3Dfrontend&limit=1" | jq -r '.traces[0].traceID')
curl -s "localhost:3200/api/traces/$TID" | jq '[.batches[].scopeSpans[].spans[]] | length'
```

```console
4
```

用 TraceQL 查：

```bash
curl -sG localhost:3200/api/search --data-urlencode 'q={ resource.service.name = "backend" && span.http.route = "/price" }' --data-urlencode limit=2 | jq '.traces | length'
kill %1
```

**步骤 5 · 验证 metrics-generator 的指标**

等一两分钟，让 metrics-generator 推几轮数据：

```bash
kubectl -n monitoring port-forward svc/prometheus-kube-prometheus-prometheus 9090:9090 &
sleep 2
curl -sG localhost:9090/api/v1/query --data-urlencode 'query=sum by (client, server) (rate(traces_service_graph_request_total[1m]))' | jq -r '.data.result[] | "\(.metric.client) -> \(.metric.server)  \(.value[1])"'
curl -sG localhost:9090/api/v1/query --data-urlencode 'query=sum by (service, span_name) (rate(traces_spanmetrics_calls_total{span_kind="SPAN_KIND_SERVER"}[1m]))' | jq -r '.data.result[] | "\(.metric.service) \(.metric.span_name)  \(.value[1])"'
kill %1
```

```console
frontend -> backend  4.0
user -> frontend  2.0
backend GET /price  2.0
backend GET /stock  2.0
frontend GET /checkout  2.0
```

loadgen 每秒 2 次 checkout，每次 frontend 调 backend 两次，数字完全对得上。`user -> frontend` 是 metrics-generator 对没有上游 CLIENT span 的根 span 用的默认客户端名。

一个 P95 耗时的例子：

```promql
histogram_quantile(0.95,
  sum by (le, service, span_name) (
    rate(traces_spanmetrics_latency_bucket{span_kind="SPAN_KIND_SERVER"}[5m])))
```

**步骤 6 · 配置 Grafana 数据源**

kube-prometheus-stack 的 Grafana 有一个 sidecar，会自动加载带 `grafana_datasource: "1"` 标签的 ConfigMap：

```yaml [labs/observability/tracing/tempo/grafana-datasources.yaml（Tempo 部分）]
- name: Tempo
  uid: tempo
  type: tempo
  access: proxy
  url: http://tempo.observability.svc.cluster.local:3200
  jsonData:
    tracesToLogsV2:
      datasourceUid: loki-tracing
      filterByTraceID: true
      spanStartTimeShift: "-5m"
      spanEndTimeShift: "5m"
    tracesToMetrics:
      datasourceUid: prometheus
      tags:
        - key: service.name
          value: service
      queries:
        - name: 请求速率
          query: 'sum(rate(traces_spanmetrics_calls_total{$$__tags}[5m]))'
    serviceMap:
      datasourceUid: prometheus
    nodeGraph:
      enabled: true
```

```yaml [labs/observability/tracing/tempo/grafana-datasources.yaml（Loki 部分）]
- name: Loki (tracing)
  uid: loki-tracing
  type: loki
  access: proxy
  url: http://loki-gateway.loki.svc.cluster.local
  jsonData:
    httpHeaderName1: X-Scope-OrgID
    derivedFields:
      - name: TraceID
        matcherRegex: 'trace_id=([0-9a-f]{32})'
        datasourceUid: tempo
        url: '$${__value.raw}'
  secureJsonData:
    httpHeaderValue1: tenant1
```

- `datasourceUid: prometheus` 是 kube-prometheus-stack 预置 Prometheus 数据源的 uid。
- provisioning 文件里 `$` 有特殊含义（环境变量替换），字面量要写成 `$$`。
- `derivedFields` 用正则从日志行里提取 trace_id，生成一个跳到 Tempo 的链接。上一篇的 Instrumentation 让 Python 日志带上了 `trace_id=...`，正好匹配。
- 没装 Loki 的话 Loki 数据源会显示连接失败，不影响其他功能。

```bash
kubectl apply -f grafana-datasources.yaml
kubectl -n monitoring logs deploy/prometheus-grafana -c grafana-sc-datasources --tail=3
```

```console
{"msg": "Writing /etc/grafana/provisioning/datasources/tracing-datasources.yaml (ascii)", "level": "INFO"}
{"msg": "Contents of tracing-datasources.yaml changed. Reloading datasources", "level": "INFO"}
```

**步骤 7 · 在 Grafana 里探索**

打开 Grafana（kube-prometheus-stack 的 Ingress 或 `kubectl -n monitoring port-forward svc/prometheus-grafana 3000:80`），进入 Explore，数据源选 Tempo：

1. **Service Graph** 页签：看到 `user → frontend → backend` 三个节点，节点上显示请求速率和错误率，边上显示 P95 耗时。点击 backend 节点可以直接跳到它的 span 列表或 RED 指标。
2. **Search** 页签：Service Name 选 `backend`，Span Name 选 `GET /price`，Run query。
3. **TraceQL** 页签：输入 `{ resource.service.name = "frontend" } >> { span.http.route = "/price" }`，找出 frontend 调用 `/price` 的所有 trace。
4. 打开一条 trace，点 backend 的 span，右侧出现 **Logs for this span** 按钮（需要 Loki）和 **请求速率** 链接。

**步骤 8 · 故障演练：从拓扑一路查到日志**

```bash
kubectl -n demo-tracing set env deploy/backend ERROR_RATE=0.3
kubectl -n demo-tracing rollout status deploy/backend
sleep 60
```

按真实排障的顺序走一遍：

1. **发现**：Service Graph 上 backend 节点外圈变红，错误率约 30%。
2. **定位接口**：Prometheus 数据源执行

   ```promql
   sum by (span_name) (rate(traces_spanmetrics_calls_total{service="backend", status_code="STATUS_CODE_ERROR"}[1m]))
   ```

   只有 `GET /price` 有值。
3. **找样本**：Tempo 数据源执行 TraceQL `{ resource.service.name = "backend" && status = error }`，打开一条，`http.response.status_code=503`。
4. **看日志**：点 backend span 的 Logs for this span，跳到 Loki，看到 `ERROR [trace_id=... ] price lookup failed`。
5. **反向验证**：在 Loki 里点那行日志的 TraceID 链接，回到同一条 trace。

恢复：

```bash
kubectl -n demo-tracing set env deploy/backend ERROR_RATE=0
```

**步骤 9 · 对比采样对指标的影响**

把 Tempo 改成接收采样后的数据，看错误率怎么变（先确保 backend 的 `ERROR_RATE=0.3`）：

```bash
kubectl -n demo-tracing set env deploy/backend ERROR_RATE=0.3
helm upgrade otel-collector open-telemetry/opentelemetry-collector --version 0.184.1 -n observability \
  -f collector-values.yaml \
  --set 'alternateConfig.service.pipelines.traces/all.processors={memory_limiter,attributes/scrub,tail_sampling,batch}'
sleep 120
```

```promql
sum(rate(traces_spanmetrics_calls_total{service="backend", span_name="GET /price", status_code="STATUS_CODE_ERROR"}[1m]))
/
sum(rate(traces_spanmetrics_calls_total{service="backend", span_name="GET /price"}[1m]))
```

错误率从约 0.3 升到 0.6 以上：错误 trace 被 100% 保留，正常 trace 只留 20%，分母被压小了。这就是要把全量数据交给 metrics-generator 的原因。改回来：

```bash
helm upgrade otel-collector open-telemetry/opentelemetry-collector --version 0.184.1 -n observability -f collector-values.yaml
kubectl -n demo-tracing set env deploy/backend ERROR_RATE=0
```

**步骤 10 · 清理**

```bash
kubectl delete -f grafana-datasources.yaml
helm -n observability uninstall tempo
kubectl -n observability delete pvc -l app.kubernetes.io/name=tempo
helm upgrade otel-collector open-telemetry/opentelemetry-collector --version 0.184.1 \
  -n observability -f ../basics/collector-values.yaml
```

整个链路追踪实验全部清理：

```bash
kubectl delete -f ../operator/apps.yaml -f ../operator/instrumentation.yaml
helm -n opentelemetry-operator-system uninstall opentelemetry-operator
helm -n observability uninstall otel-collector
kubectl delete -f ../basics/jaeger.yaml
```

### 验证清单

- [ ] Tempo `1/1 Running`，`/api/search` 能按服务名查到 trace
- [ ] Prometheus 里有 `traces_service_graph_request_total` 与 `traces_spanmetrics_calls_total`，数值与 loadgen 速率吻合
- [ ] Grafana Service Graph 显示 `user → frontend → backend`
- [ ] TraceQL `{ status = error }` 在注入错误后有结果
- [ ] （装了 Loki 时）trace → 日志、日志 → trace 两个方向都能跳转
- [ ] 理解为什么 metrics-generator 要接收全量数据

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| Tempo 日志 `remote write ... 404` | Prometheus 没开 remote write receiver | 按步骤 1 开启 `enableRemoteWriteReceiver` |
| Prometheus 里没有 `traces_*` 指标 | `overrides` 里没列 processor；metrics-generator 未启用 | 检查 `tempo.overrides.defaults.metrics_generator.processors` |
| Service Graph 为空 | 只有一侧被埋点，配不成 CLIENT/SERVER 对 | 两个服务都要埋点；检查 `traces_service_graph_unpaired_spans_total` |
| Grafana 里没有 Tempo 数据源 | ConfigMap 不在 Grafana 所在 namespace，或缺标签 | 放 `monitoring`，标签 `grafana_datasource: "1"` |
| Logs for this span 查不到 | 日志没带 trace_id；时间偏移不够；Loki 标签名不同 | 看日志格式；调大 `spanStartTimeShift`；按实际标签改查询 |
| TraceQL 查询很慢 | 时间范围太大，Tempo 要扫描很多块 | 缩小时间范围，尽量带 `resource.service.name` 条件 |
| span metrics 时间序列暴涨 | `dimensions` 用了高基数属性 | 只用低基数属性，必要时在 Collector 里先删掉 |

## 进阶挑战

1. 把 Tempo 的存储改成 S3，接到 SeaweedFS 的 bucket，删除 Tempo Pod 后验证历史 trace 仍可查询。
2. 写一条基于 span metrics 的告警：`backend` 的 `GET /price` 错误率 5 分钟内超过 5% 时触发，并在告警注释里放一个预填 TraceQL 的 Grafana Explore 链接。
3. 用 TraceQL metrics 画图：`{ resource.service.name = "backend" } | quantile_over_time(duration, .95) by (span.http.route)`，与 Prometheus 里 `histogram_quantile` 的结果对比。
4. 把 [微服务商城](../delivery/microservices) 的 Collector 也接到 Tempo，看 11 个服务的 Service Graph。

## 小结

- Tempo 不建索引、存对象存储，靠 trace_id 和 TraceQL 查询，成本远低于基于 ES 的方案。
- metrics-generator 从 span 生成服务拓扑和 RED 指标，前提是拿到全量数据。
- Grafana 的四种跳转（trace↔日志、trace→指标、exemplar→trace）把三类信号串成一条排障路径。
- 实际排障顺序：拓扑或指标发现异常 → 定位接口 → TraceQL 找样本 → 看日志确认原因。

## 延伸阅读

- [Grafana Tempo 文档](https://grafana.com/docs/tempo/latest/)
- [TraceQL](https://grafana.com/docs/tempo/latest/traceql/)
- [metrics-generator](https://grafana.com/docs/tempo/latest/metrics-generator/)
- [grafana-community/helm-charts](https://github.com/grafana-community/helm-charts)
- 下一篇：[Kubernetes 组件链路追踪](k8s-tracing)；相关章节：[链路追踪原理](tracing)、[OpenTelemetry Operator](otel-operator)、[Loki 与 Alloy](loki-alloy)
