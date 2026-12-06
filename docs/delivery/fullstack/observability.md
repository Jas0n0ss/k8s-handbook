---
level: "L4 · 实战"
difficulty: "实战"
duration: "65 分钟"
prereq: "Prometheus、Loki、OpenTelemetry 基础"
---

# 可观测与告警：从指标到飞书

> 可观测性不是「装个 Grafana」。真正的验收标准是：出问题时，你能在 5 分钟内回答三个问题——哪个服务、哪条链路、什么原因。这一章把 OTLP、指标、日志、链路收进同一套后端，并用一条 SLO 规则把告警推到飞书。

## 你将学到

- OTel Collector 的两种形态：网关（trace/metric）与 DaemonSet（日志）
- 为什么应用指标走 Istio 的 15020 合并端点，而不是直接抓 8080
- Micrometer / OTel 的指标命名约定，以及 PromQL 怎么写 RED 指标
- Loki 的标签设计与 LogQL 查询
- Tempo 的 trace 查询与「trace → log」跳转
- Alertmanager 路由、抑制规则与飞书卡片桥接
- 基数爆炸的常见来源与控制手段

## 采集拓扑

```mermaid
%% title: 三条数据流汇到 Grafana
flowchart TD
  app["四个服务<br/>OTLP + /metrics"]:::backend
  pods["Pod 日志<br/>/var/log/pods"]:::cloud
  col["OTel Collector<br/>4317/4318"]:::messagebus
  ds["OTel Collector<br/>DaemonSet"]:::messagebus
  prom["Prometheus"]:::backend
  tempo["Tempo"]:::backend
  loki["Loki"]:::backend
  graf["Grafana"]:::frontend
  am["Alertmanager"]:::security
  bridge["feishu-bridge"]:::security
  feishu(["飞书群"]):::external

  app -->|"traces"| col
  app -.->|"scrape 15020"| prom
  col -->|"traces"| tempo
  pods --> ds
  ds --> loki
  prom --> graf
  tempo --> graf
  loki --> graf
  prom --> am
  am --> bridge
  bridge --> feishu
```

> 图：应用只负责导出，Collector 负责加 `k8s.*` 资源属性并分发；Prometheus 通过 sidecar 的合并端点抓应用指标，避免 mTLS 冲突。

## 安装后端

```bash
helm repo add grafana https://grafana.github.io/helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

helm upgrade --install loki grafana/loki --version 7.7.0 -n observability --create-namespace \
  -f labs/delivery/fullstack/observability/loki/values.yaml
helm upgrade --install tempo grafana-community/tempo --version 3.2.1 -n observability \
  -f labs/delivery/fullstack/observability/tempo/values.yaml
helm upgrade --install prometheus prometheus-community/kube-prometheus-stack --version 94.5.0 -n observability \
  -f labs/delivery/fullstack/observability/prometheus/values.yaml
```

```bash
kubectl -n observability get pods
kubectl -n observability get svc | grep -E 'loki|tempo|prometheus|grafana'
```

## Collector：网关与日志分离

**网关**（`otel/collector.yaml`）收 OTLP，分成两条 pipeline：

```yaml
service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, resource, batch]
      exporters: [otlp/tempo]
    metrics:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, resource, batch]
      exporters: [prometheus]
```

- `k8sattributes` 给 span/metric 补 `k8s.namespace.name`、`k8s.pod.name`、`k8s.deployment.name`，这是后面按服务聚合的前提。
- `memory_limiter` 必须在 `batch` 前面，否则队列会先吃满内存。
- `prometheus` exporter 在 `:8889/metrics` 暴露，Prometheus 用 `additionalScrapeConfigs` 抓它。

**日志**（`otel/daemonset-logs.yaml`）用 `filelog` 读 `/var/log/pods`，不要求应用输出 JSON：

```yaml
receivers:
  filelog:
    include:
      - /var/log/pods/shop_*/*/*.log
    operators:
      - type: container
        id: container-parser
exporters:
  loki:
    endpoint: http://loki.observability.svc.cluster.local:3100/loki/api/v1/push
    labels:
      attributes:
        k8s.namespace.name: namespace
        k8s.pod.name: pod
```

只采集 `shop` 与 `observability` 两个命名空间，避免一上来就被系统日志淹没。

## 指标：为什么是 15020

`shop` 开了 STRICT mTLS，Prometheus 没有 sidecar，直接抓 `:8080/metrics` 会被拒绝。三种解法：

| 方案 | 做法 | 代价 |
| --- | --- | --- |
| Prometheus 进网格 | 给 Prometheus 注入 sidecar | 抓取配置变复杂，sidecar 成为瓶颈 |
| 应用端口 PERMISSIVE | `portLevelMtls` 放开 8080 | 削弱 mTLS |
| 抓 15020 合并端点（本文） | Istio agent 合并应用指标 | 指标多一层 `reporter` 标签 |

`IstioOperator` 里的 `enablePrometheusMerge: true` 让 15020 `/stats/prometheus` 同时返回 Envoy 与应用指标。ServiceMonitor/PodMonitor 这样写：

```yaml [gitops/shop-deploy/apps/shop/base/30-autoscaling-monitor.yaml]
podMetricsEndpoints:
  - port: "15020"
    path: /stats/prometheus
    interval: 30s
```

验证：

```bash
kubectl -n shop port-forward deploy/web 15020:15020
curl -s localhost:15020/stats/prometheus | grep http_server_requests_seconds_count | head
```

如果应用指标缺失，检查：

- `enablePrometheusMerge` 是否为 true；
- 应用是否真的暴露了 `/metrics`（`kubectl exec` 进去 curl）；
- 15020 是否被 NetworkPolicy 挡住。

## 指标命名与 RED 查询

Java（Micrometer）默认：

```text
http_server_requests_seconds_count{application="order-service",status="200",uri="/api/orders"}
http_server_requests_seconds_bucket{...,le="0.5"}
```

Go（prometheus/client_golang）我们自定义：

```text
payment_charges_total{result="succeeded"}
payment_charge_duration_seconds_bucket
```

Rust（prometheus crate）同理：

```text
inventory_reserve_total{result="ok"}
inventory_reserve_duration_seconds_bucket
```

### 请求速率

```text
sum by (application) (
  rate(http_server_requests_seconds_count{namespace="shop"}[5m])
)
```

### 错误率

```text
sum(rate(http_server_requests_seconds_count{namespace="shop",status=~"5.."}[5m]))
/
clamp_min(sum(rate(http_server_requests_seconds_count{namespace="shop"}[5m])), 0.001)
```

`clamp_min` 防止流量为 0 时出现 `NaN`，否则告警表达式会静默失效。

### P95 延迟

```text
histogram_quantile(0.95,
  sum(rate(http_server_requests_seconds_bucket{namespace="shop"}[5m])) by (le, application)
)
```

### 依赖健康

```text
up{namespace="shop"} == 0
sum(increase(kube_pod_container_status_restarts_total{namespace="shop"}[15m])) by (pod)
```

## 日志：标签设计与 LogQL

Loki 的标签基数决定成本。本文只保留低基数标签：

```text
namespace, pod, container, job
```

**不要**把 `trace_id`、`user_id`、`order_id` 放进标签——那是日志内容，不是索引。正确做法是用 `| json` 在查询时解析：

```text
{namespace="shop", pod=~"order-service-.*"} | json | status >= 500
```

按 trace 找日志：

```text
{namespace="shop"} |= "9f2c1d0e4b7a"
```

统计每分钟错误日志：

```text
sum(count_over_time({namespace="shop"} | json | level="ERROR" [1m])) by (pod)
```

## 链路：Tempo

Collector 把 span 发到 `tempo:4317`，应用侧只需要设置：

```yaml
env:
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: http://otel-collector.observability.svc.cluster.local:4317
  - name: OTEL_SERVICE_NAME
    value: order-service
  - name: OTEL_TRACES_SAMPLER
    value: parentbased_always_on
```

Java 用 OpenTelemetry Java Agent 自动埋点（Dockerfile 里 `-javaagent`），Go 用 `otelhttp`，Rust 用 `tracing-opentelemetry`。三者的 trace context 都走 W3C `traceparent`，跨语言能串起来。

在 Grafana 的 Tempo 数据源里按 service 查：

```text
service.name = order-service
```

点进一个 trace，应该看到：

```text
web → POST /api/orders
  order-service → POST /api/orders
    inventory-service → POST /reserve
    payment-service → POST /charge
    mysql → INSERT orders
    kafka → publish order-events
```

如果 `payment` 那段缺失，先看它的 OTLP endpoint，再看 NetworkPolicy 是否放行 `observability:4317`。

完整的「浏览器 → web → order → payment/inventory → Kafka」验证见[全链路追踪](tracing)：包括 traceparent 生成、Rust 提取、Tempo API 查询与异步 outbox 的 Span Link 设计。

## 告警：从规则到飞书

### 规则

`observability/prometheus/rules.yaml` 定义五条：

| 告警 | 条件 | 级别 |
| --- | --- | --- |
| `ShopOrderHighErrorRate` | 5xx 比例 > 5% 持续 5 分钟 | critical |
| `ShopOrderLatencyHigh` | P95 > 800ms 持续 5 分钟 | warning |
| `ShopNoTraffic` | 10 分钟无请求 | warning |
| `ShopPodRestarting` | 15 分钟重启 > 3 次 | warning |
| `ShopOutboxBacklog` | outbox 积压 > 100 持续 10 分钟 | warning |
| `ShopDeploymentNotReady` | 可用副本 < 期望 10 分钟 | warning |

### 路由

```yaml [observability/prometheus/values.yaml（节选）]
route:
  receiver: feishu
  group_by: ["alertname", "namespace", "service"]
  group_wait: 30s
  group_interval: 5m
  repeat_interval: 4h
  routes:
    - matchers: ['severity="critical"']
      receiver: feishu-critical
      repeat_interval: 1h
inhibit_rules:
  - source_matchers: ['severity="critical"']
    target_matchers: ['severity="warning"']
    equal: ["alertname", "namespace", "service"]
```

- `group_wait` 给同批告警 30 秒聚合，避免一条故障刷 20 条消息。
- `repeat_interval` 控制「一直没恢复」时的提醒频率。
- 抑制规则避免 critical 和 warning 同时响。

### 飞书桥接

Alertmanager 的 webhook 格式飞书不认，需要一个转换服务：

```bash
kubectl apply -f labs/delivery/fullstack/observability/alertmanager/feishu-bridge/deployment.yaml
```

它做三件事：

1. 解析 Alertmanager 的 `alerts[]`；
2. 生成飞书 interactive card（firing 红色、resolved 绿色）；
3. 如果配置了 `FEISHU_SECRET`，按飞书规则加签。

手工演练：

```bash
kubectl -n observability port-forward svc/prometheus-kube-prometheus-alertmanager 9093:9093
curl -X POST localhost:9093/api/v2/alerts -H 'Content-Type: application/json' -d '[{
  "labels": {"alertname":"ShopTest","severity":"warning","namespace":"shop","service":"order-service"},
  "annotations": {"summary":"测试告警","description":"来自告警闭环演练"}
}]'
```

预期飞书群收到一张卡片，标题 `[FIRING] ShopTest`。

## Grafana 大盘

`observability/grafana/shop-overview.json` 包含六个面板：

1. 请求速率（按服务）
2. 5xx 比例（阈值 1% / 5%）
3. P95 延迟
4. P95 按服务
5. 应用日志（Loki）
6. 容器重启（近 1 小时）

```bash
kubectl apply -k labs/delivery/fullstack/observability/grafana/
```

Grafana 的 sidecar 会在 30 秒内加载，标签是 `grafana_dashboard: "1"`。

## 基数控制

指标基数爆炸通常来自：

| 来源 | 例子 | 处理 |
| --- | --- | --- |
| 用户 ID / 订单号做 label | `order_id="..."` | 改成日志字段 |
| URI 未归一化 | `/orders/123` | 用 `uri` 模板或 `http.route` |
| 错误信息做 label | `error="timeout after 3s"` | 只保留错误类型 |
| 每个 Pod 一个 label | `pod` 基数随副本增长 | 聚合时去掉，排查时再保留 |

Prometheus 的内存大致与 `series 数量 × 样本大小` 成正比。一个服务 1000 条 series 和 10 万条 series，查询延迟差一个数量级。

## 排错

**Grafana 里没有应用指标**

先确认 15020 有数据，再确认 PodMonitor 的 `release: prometheus` 标签与 Prometheus 的 `podMonitorSelector` 匹配（本文设了 `podMonitorSelectorNilUsesHelmValues: false`）。

**Tempo 查不到 trace**

`OTEL_EXPORTER_OTLP_ENDPOINT` 用了 4318（HTTP）但 Collector 只开了 4317，或应用没设 `OTEL_SERVICE_NAME`。看 Collector 日志：

```bash
kubectl -n observability logs deploy/otel-collector --tail=50
```

**Loki 查询超时**

时间范围太大或标签选择器太宽。先加 `namespace` 和 `pod` 限定，再用 `|=` 过滤。

**飞书没收到**

```bash
kubectl -n observability logs deploy/feishu-bridge --tail=50
```

常见原因：webhook 地址错、签名密钥不匹配、机器人被移出群、飞书限流（每个机器人 100 条/分钟）。

**告警一直 pending，不 firing**

`for` 指定的持续时间没到，或 Prometheus 的 `evaluationInterval` 比 `for` 还长。本文都是 30s，规则里的 `for` 是 5m/10m。

## 成本

| 项 | 实验值 | 控制手段 |
| --- | --- | --- |
| Prometheus 保留 | 15 天 | 降采样、remote write 到对象存储 |
| Loki 保留 | 7 天 | 只留 ERROR 长期、INFO 短期 |
| Tempo 保留 | 24 小时 | 采样率从 100% 降到 10% |
| 日志量 | 全量 | 采集时 drop 健康检查日志 |

生产最有效的降本手段是**采样**和**丢弃无用日志**，换后端排在后面。

## 进阶挑战

1. 给 payment 加一个 `payment_declined_total{reason}`，并在大盘上按原因拆分。
2. 用 Tempo 的 `tracesToLogsV2` 从慢 span 直接跳到对应 Pod 日志。
3. 把 Alertmanager 的告警也发到钉钉/企业微信，比较三种卡片的可读性。
4. 用 Prometheus 的 recording rules 预计算 SLO，降低大盘查询延迟。

## 小结

指标、日志、链路三条流都汇到 Grafana，告警能到人。下一章是最后一公里：按顺序把整套系统跑起来，逐项验收，再故意制造五类故障，确认它们都能被观测到、被定位、被恢复。
