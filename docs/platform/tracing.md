---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Service 与 Ingress、Helm、Prometheus 监控"
---

# 链路追踪：原理、OpenTelemetry 与 Jaeger

> 指标告诉你「出问题了」，日志告诉你「某个服务说了什么」，链路追踪告诉你「这一次请求到底经过了谁、在哪里慢、在哪里错」。本章讲清 trace 和 span 的模型、上下文怎么在服务间传递、为什么要在中间放一个 Collector，然后动手搭一套 Collector 网关 + Jaeger，用三类模拟流量看尾部采样到底留下了什么。

## 你将学到

- trace、span、span context、属性、事件、状态这些概念分别是什么
- W3C `traceparent` 头的格式，以及上下文是怎么跨服务传递的
- OpenTelemetry 的组成：API、SDK、自动埋点、Collector、OTLP
- Collector 的 agent 与 gateway 两种部署形态
- 头部采样与尾部采样的区别，以及尾部采样的代价
- 部署 Collector 网关：k8s 元数据补全、敏感属性脱敏、尾部采样、转发 Jaeger

## 为什么需要它

一次「下单」请求在微服务架构里可能经过网关、订单、库存、支付、优惠券、通知六七个服务。用户说「下单很慢」，指标面板上每个服务的 P99 都在正常范围，日志里也没有报错。这时你需要的是把**这一次**请求在每个服务里花的时间按调用关系摆出来：

```text
POST /checkout                                  1.82s
├── GET  cart-service /items                    0.04s
├── POST payment-service /charge                1.65s   <- 慢在这里
│   ├── SELECT ... FROM accounts                0.02s
│   └── POST bank-gateway /authorize            1.60s   <- 真正的原因：外部依赖
└── POST notify-service /email                  0.08s
```

这就是一条 trace。它回答的问题是指标和日志都回答不了的：**因果关系**。

| 信号 | 回答的问题 | 典型工具 | 成本 |
| --- | --- | --- | --- |
| 指标 | 有没有问题、多严重、趋势如何 | Prometheus | 低，按时间序列计 |
| 日志 | 某个服务在某一刻说了什么 | Loki、Elasticsearch | 中，按字节计 |
| 链路 | 一次请求经过了谁、慢在哪、错在哪 | Jaeger、Tempo | 高，按 span 计，通常要采样 |

三者要能互相跳转才真正有用：从指标的异常点跳到当时的 trace，从 trace 的某个 span 跳到那个服务那一刻的日志。串起它们的就是 **trace_id**。

## 核心概念

### trace 与 span

- **trace**：一次端到端请求，由一个全局唯一的 `trace_id`（16 字节，32 个十六进制字符）标识。
- **span**：trace 里的一段工作，比如「处理 HTTP 请求」「调用数据库」「发一条消息」。每个 span 有自己的 `span_id`（8 字节）、开始与结束时间、名称，以及父 span 的 ID。
- **根 span**：没有父 span 的那个，通常是入口服务处理请求的 span。

span 上还挂着这些信息：

| 字段 | 作用 | 例子 |
| --- | --- | --- |
| kind | span 在调用中的角色 | `SERVER`、`CLIENT`、`PRODUCER`、`CONSUMER`、`INTERNAL` |
| attributes | 键值对，描述这段工作 | `http.request.method=POST`、`db.system=postgresql` |
| events | span 内某个时间点发生的事 | 抛出异常、重试 |
| status | 结果 | `UNSET`、`OK`、`ERROR` |
| resource | 产生 span 的实体 | `service.name=payment`、`k8s.pod.name=payment-7d9f...` |

一次 HTTP 调用会产生**两个** span：调用方的 `CLIENT` span 和被调方的 `SERVER` span，后者是前者的子 span。两者时间差就是网络与排队耗时。

属性名要遵循 OpenTelemetry **语义约定**（semantic conventions），比如 HTTP 状态码统一叫 `http.response.status_code`，这样不同语言、不同团队的 span 才能用同一个查询筛选。

### 上下文传播：traceparent

服务 A 调服务 B 时，B 怎么知道自己属于哪条 trace？靠请求头。W3C Trace Context 标准定义了 `traceparent`：

```text
traceparent: 00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01
             │  │                                │                │
             │  trace_id (32 hex)                parent span_id   flags（01 = 已采样）
             version
```

流程是：

1. A 收到请求，没有 `traceparent`，于是生成新的 trace_id，创建根 span。
2. A 调 B 之前，SDK 创建一个 CLIENT span，把 trace_id 和这个 CLIENT span 的 ID 写进出站请求的 `traceparent`。
3. B 的 SDK 从入站请求读出 `traceparent`，用同一个 trace_id 创建 SERVER span，父 ID 设为 A 的 CLIENT span。

另一个头 `baggage` 用来携带业务上下文（如 `tenant=acme`），会一路传给所有下游。它和 span 属性不同：baggage 在网络上传输，不要放敏感数据。

**传播断了**是最常见的问题：某个服务用了没被自动埋点的 HTTP 客户端、消息队列没传 header、网关把未知 header 删了，trace 就在那里断成两截。

### OpenTelemetry 的组成

OpenTelemetry（OTel）是 CNCF 的可观测性标准，取代了早年的 OpenTracing 和 OpenCensus：

| 组件 | 作用 |
| --- | --- |
| API | 应用代码调用的接口：`tracer.start_span(...)` |
| SDK | API 的实现：采样、批量、导出 |
| 自动埋点 | 不改代码，给常见框架（Flask、Spring、Express、gRPC、JDBC...）自动创建 span |
| OTLP | 传输协议，gRPC（4317）或 HTTP（4318） |
| Collector | 独立进程，接收、处理、转发遥测数据 |

应用只依赖 OTel API 和 OTLP，后端用 Jaeger、Tempo、SkyWalking 还是云厂商，对应用透明。这是它相对于 Jaeger 客户端、Zipkin 客户端最大的价值。

### Collector：agent 与 gateway

Collector 内部是一条条 pipeline：**receivers → processors → exporters**。

```mermaid
%% title: Collector 的 agent 与 gateway 形态
flowchart LR
  subgraph L_node["节点"]
    a1("<b>应用 Pod</b>"):::frontend
    a2("<b>应用 Pod</b>"):::frontend
    ag("<b>Collector<br/>agent</b><br/>DaemonSet"):::backend
  end
  subgraph L_gw["网关"]
    a3("<b>应用 Pod</b><br/>直连网关"):::frontend
    g("<b>Collector<br/>gateway</b><br/>采样 / 脱敏 / 路由"):::security
  end
  subgraph L_be["后端"]
    t[("<b>Tempo</b><br/>全量")]:::database
    j[("<b>Jaeger</b><br/>采样后")]:::database
  end
  a1 -- "OTLP" --> ag
  a2 --> ag
  ag --> g
  a3 -- "OTLP" --> g
  g -- "全量" --> t
  g -- "采样后" --> j
```

| 形态 | 部署方式 | 适合做的事 |
| --- | --- | --- |
| agent | DaemonSet，每个节点一个 | 就近接收、补节点和 Pod 元数据、主机指标、日志采集 |
| gateway | Deployment，可多副本 | 集中做采样、脱敏、路由、多后端扇出、统一出口 |

小集群只用 gateway 即可。本章就是这种形态。

常用 processor：

| processor | 作用 |
| --- | --- |
| `memory_limiter` | 内存超阈值时拒收，防止 Collector 自己 OOM，**必须排第一个** |
| `k8s_attributes` | 根据来源 Pod IP 查 API Server，补上 `k8s.pod.name`、`k8s.namespace.name`、`k8s.deployment.name` |
| `attributes` | 增删改哈希属性，用于脱敏 |
| `tail_sampling` | 尾部采样 |
| `batch` | 攒批发送，**通常排最后** |

::: tip 组件改名
Collector 0.16x 起统一了组件命名：`otlp` 导出器改名 `otlp_grpc`，`otlphttp` 改名 `otlp_http`，`k8sattributes` 改名 `k8s_attributes`。旧名还能用但会打弃用警告，本手册统一用新名。
:::

### 采样：头部与尾部

一个日均千万请求的系统，每个请求 20 个 span，全量存储每天就是两亿个 span。必须采样。

| | 头部采样 | 尾部采样 |
| --- | --- | --- |
| 在哪决定 | 根 span 创建时，在 SDK 里 | trace 结束后，在 Collector 里 |
| 依据 | 只能按比例或规则（看不到结果） | 能看到整条 trace：是否出错、耗时多少 |
| 典型配置 | `parentbased_traceidratio`，比如 10% | 错误全留 + 慢请求全留 + 其余 10% |
| 代价 | 几乎没有 | Collector 要在内存里缓存 trace，等待 `decision_wait` |
| 风险 | 错误请求可能被丢掉 | 同一条 trace 的 span 必须到达同一个 Collector 实例 |

`parentbased_*` 采样器的意思是：有父 span 就跟随父 span 的决定（`traceparent` 最后的 flags 位），保证一条 trace 要么全留要么全丢。

尾部采样有一个部署约束：多副本 gateway 时，同一 trace_id 的 span 必须路由到同一个副本，否则每个副本只看到半条 trace。生产上用两层 Collector，第一层用 `loadbalancing` 导出器按 trace_id 一致性哈希分发给第二层。

### Jaeger 与 Tempo

| | Jaeger v2 | Grafana Tempo |
| --- | --- | --- |
| 架构 | 基于 OTel Collector 重写，原生 OTLP | 原生 OTLP，与 Grafana 深度集成 |
| 存储 | 内存、Badger、Elasticsearch/OpenSearch、Cassandra | 对象存储（S3/GCS/本地），成本低 |
| 索引 | 按服务、操作、标签建索引，搜索快 | 不建索引，靠 TraceQL 扫描 + bloom filter |
| 擅长 | 开箱即用的 UI、按条件找 trace | 海量存储、与指标和日志联动、从 trace 生成指标 |

本章用 Jaeger，下一篇 [Tempo](tempo) 讲 Grafana 那一套。

## 动手实验

### 实验：Collector 网关 + Jaeger，验证尾部采样

**目标**：部署 Jaeger 和 Collector 网关；用 telemetrygen 发出正常、慢、出错三类 trace；在 Jaeger 里确认错误和慢请求全部保留、正常请求只留约 20%，且每个 span 带上了 k8s 元数据。

**环境**：统一实验环境，Traefik（入口 192.168.2.210）。清单在 [`labs/observability/tracing/basics/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/tracing/basics)。

**步骤 1 · 部署 Jaeger**

```yaml [labs/observability/tracing/basics/jaeger.yaml（节选）]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: jaeger
  namespace: observability
spec:
  replicas: 1
  selector:
    matchLabels:
      app: jaeger
  template:
    metadata:
      labels:
        app: jaeger
    spec:
      containers:
        - name: jaeger
          image: jaegertracing/jaeger:2.23.0
          ports:
            - name: otlp-grpc
              containerPort: 4317
            - name: otlp-http
              containerPort: 4318
            - name: ui
              containerPort: 16686
```

不带参数启动就是 all-in-one 模式：接收 OTLP、内存存储、提供 UI。

```bash
cd labs/observability/tracing/basics
kubectl apply -f jaeger.yaml
kubectl -n observability rollout status deploy/jaeger
echo "192.168.2.210 jaeger.home.arpa" | sudo tee -a /etc/hosts
curl -s -o /dev/null -w '%{http_code}\n' http://jaeger.home.arpa/
```

```console
200
```

**步骤 2 · 读懂 Collector 配置**

```yaml [labs/observability/tracing/basics/collector-values.yaml（alternateConfig 部分）]
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
      http:
        endpoint: 0.0.0.0:4318
processors:
  memory_limiter:
    check_interval: 1s
    limit_percentage: 80
    spike_limit_percentage: 25
  attributes/scrub:
    actions:
      - key: http.request.header.authorization
        action: delete
      - key: user.email
        action: hash
  tail_sampling:
    decision_wait: 10s
    num_traces: 50000
    policies:
      - name: keep-errors
        type: status_code
        status_code:
          status_codes: [ERROR]
      - name: keep-slow
        type: latency
        latency:
          threshold_ms: 500
      - name: sample-rest
        type: probabilistic
        probabilistic:
          sampling_percentage: 20
  batch:
    send_batch_size: 1024
    timeout: 5s
exporters:
  otlp_grpc/jaeger:
    endpoint: jaeger.observability.svc.cluster.local:4317
    tls:
      insecure: true
  debug:
    verbosity: basic
service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter, attributes/scrub, tail_sampling, batch]
      exporters: [otlp_grpc/jaeger, debug]
```

要点：

- `tail_sampling` 的多条策略是 **OR** 关系：满足任意一条就保留。
- `decision_wait: 10s`：收到一条 trace 的第一个 span 后等 10 秒再决定，期间所有 span 缓存在内存里。`num_traces` 是缓存上限，超了会提前丢弃。
- values 里还有 `presets.kubernetesAttributes.enabled: true`，chart 会自动加 `k8s_attributes` 处理器和读取 Pod 信息所需的 ClusterRole。
- 用的是 contrib 镜像 `otel/opentelemetry-collector-contrib`，`tail_sampling` 和 `k8s_attributes` 不在核心发行版里。

**步骤 3 · 安装 Collector**

```bash
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo update
helm install otel-collector open-telemetry/opentelemetry-collector --version 0.184.1 \
  -n observability -f collector-values.yaml
kubectl -n observability rollout status deploy/otel-collector
kubectl -n observability get svc otel-collector
kubectl get clusterrole | grep otel-collector
```

```console
NAME             TYPE        CLUSTER-IP     PORT(S)
otel-collector   ClusterIP   10.96.88.201   4317/TCP,4318/TCP
otel-collector   2026-12-01T11:02:13Z
```

查看最终生效的配置（chart 会把 preset 合并进去）：

```bash
kubectl -n observability get cm otel-collector -o jsonpath='{.data.relay}' | grep -A3 "processors:" | head
```

**步骤 4 · 制造三类流量**

```yaml [labs/observability/tracing/basics/telemetrygen.yaml（节选）]
containers:
  - name: telemetrygen
    image: ghcr.io/open-telemetry/opentelemetry-collector-contrib/telemetrygen:v0.162.0
    args:
      - traces
      - --otlp-endpoint=otel-collector.observability.svc.cluster.local:4317
      - --otlp-insecure
      - --service=checkout
      - --duration=60s
      - --rate=20
      - --child-spans=3
      - --span-duration=50ms
```

三个 Job：`checkout` 每秒 20 条正常 trace，`report` 每秒 2 条 800ms 的慢 trace，`payment` 每秒 2 条状态为 Error 的 trace，都跑 60 秒。

```bash
kubectl apply -f telemetrygen.yaml
kubectl -n observability wait --for=condition=complete job --all --timeout=180s
kubectl -n observability logs job/gen-normal | tail -2
```

```console
traces generated   {"worker": 0, "traces": 1200}
stop the batch span processor
```

**步骤 5 · 看 Collector 的统计**

```bash
kubectl -n observability logs deploy/otel-collector --since=3m | grep -c "Traces"
kubectl -n observability port-forward deploy/otel-collector 8888:8888 &
sleep 2
curl -s localhost:8888/metrics | grep -E "^otelcol_(receiver_accepted_spans|exporter_sent_spans|processor_tail_sampling_count_traces_sampled)" | head
kill %1
```

```console
otelcol_receiver_accepted_spans_total{receiver="otlp",transport="grpc"} 6720
otelcol_exporter_sent_spans_total{exporter="otlp_grpc/jaeger"} 2412
otelcol_processor_tail_sampling_count_traces_sampled_total{policy="keep-errors",sampled="true"} 120
otelcol_processor_tail_sampling_count_traces_sampled_total{policy="keep-slow",sampled="true"} 120
otelcol_processor_tail_sampling_count_traces_sampled_total{policy="sample-rest",sampled="true"} 263
```

收到 6720 个 span，只转发了 2412 个。按策略看：错误 trace 120 条全留（2 条/秒 × 60 秒），慢 trace 120 条全留，正常 trace 1200 条里留了约 20%。数字每次略有不同，`sample-rest` 是按 trace_id 哈希的概率采样。

这几个 Collector 自身指标建议用 ServiceMonitor 抓进 Prometheus，长期监控采样率和丢弃量。

**步骤 6 · 在 Jaeger 里核对**

打开 `http://jaeger.home.arpa`：

1. Service 下拉应有 `checkout`、`report`、`payment` 三个服务。
2. 选 `payment`，Find Traces：每条都是红色（error）。
3. 选 `report`，按 Duration 排序：都在 800ms 以上。
4. 选 `checkout`，Limit 设成 1500：数量约为生成量的 20%。
5. 打开任意 span，展开 Process：能看到 `k8s.namespace.name=observability`、`k8s.pod.name=gen-normal-xxxxx`、`k8s.job.name=gen-normal`，这些是 `k8s_attributes` 补上的，telemetrygen 本身并不知道。

也可以直接调 Jaeger 的 API：

```bash
kubectl -n observability port-forward svc/jaeger 16686:16686 &
sleep 2
curl -s "localhost:16686/api/services" | jq -r '.data[]'
curl -s "localhost:16686/api/traces?service=payment&limit=5" | jq -r '.data[].traceID'
kill %1
```

**步骤 7 · 观察 traceparent 的格式**

telemetrygen 也可以模拟「上游已经采样过」的情况。在临时 Pod 里构造一个 `traceparent` 并解析各段：

```bash
kubectl -n observability run tp --rm -i --restart=Never --image=busybox:1.38 -- sh -c '
  TID=$(head -c16 /dev/urandom | od -An -tx1 | tr -d " \n")
  SID=$(head -c8 /dev/urandom | od -An -tx1 | tr -d " \n")
  TP="00-${TID}-${SID}-01"
  echo "traceparent: $TP"
  echo "$TP" | awk -F- "{print \"version=\"\$1\"  trace_id=\"\$2\"  parent_id=\"\$3\"  sampled=\"\$4}"'
```

```console
traceparent: 00-8f3c0d6e1a2b4c5d9e0f1a2b3c4d5e6f-1a2b3c4d5e6f7a8b-01
version=00  trace_id=8f3c0d6e1a2b4c5d9e0f1a2b3c4d5e6f  parent_id=1a2b3c4d5e6f7a8b  sampled=01
```

下一篇的自动埋点实验里，你会看到真实服务之间传递的就是这样一个头。

**步骤 8 · 故障演练：后端不可用**

```bash
kubectl -n observability scale deploy jaeger --replicas=0
kubectl -n observability delete job --all
kubectl apply -f telemetrygen.yaml
kubectl -n observability logs deploy/otel-collector --since=1m | grep -i "export" | head -3
```

```console
error  Exporting failed. Will retry the request after interval.  {"exporter": "otlp_grpc/jaeger", "error": "rpc error: code = Unavailable ..."}
```

Collector 的导出器自带重试队列（`sending_queue` + `retry_on_failure`，默认开启），后端短暂不可用时数据先缓存在内存里。恢复 Jaeger 后，队列里的数据会补发：

```bash
kubectl -n observability scale deploy jaeger --replicas=1
```

注意 all-in-one 是内存存储，重启前的数据已经没了，补发的只是队列里的那部分。队列也有上限（默认 1000 个批次），长时间故障会丢数据，生产环境要监控 `otelcol_exporter_send_failed_spans_total`。

**步骤 9 · 清理**

保留 Jaeger 和 Collector 给下一篇用；只清理 Job：

```bash
kubectl -n observability delete job --all
```

全部清理：

```bash
helm -n observability uninstall otel-collector
kubectl delete -f jaeger.yaml
```

### 验证清单

- [ ] `jaeger.home.arpa` 可访问，Collector `1/1 Running`
- [ ] Jaeger 中有 `checkout`、`report`、`payment` 三个服务
- [ ] `payment` 和 `report` 的 trace 数量与生成量一致，`checkout` 约为 20%
- [ ] span 的 Process 里有 `k8s.pod.name`、`k8s.namespace.name`
- [ ] Jaeger 停掉时 Collector 日志出现重试，恢复后新数据正常进入

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| Collector 起不来，日志 `unknown type: "tail_sampling"` | 用了核心镜像 | 换 `otel/opentelemetry-collector-contrib`，`command.name` 设为 `otelcol-contrib` |
| 日志 `'otlp' exporter is deprecated` | 旧组件名 | 改成 `otlp_grpc` / `otlp_http` |
| span 没有 k8s 属性 | `k8s_attributes` 缺 RBAC；流量经过了 NAT 看不到 Pod IP | 用 preset 自动建 RBAC；应用侧设置 `OTEL_RESOURCE_ATTRIBUTES=k8s.pod.ip=...` |
| Jaeger 里 trace 不完整，缺子 span | 多副本 gateway 做尾部采样，span 被分到不同副本 | 单副本，或前面加 `loadbalancing` 导出器按 trace_id 分发 |
| 采样率和预期差很多 | `decision_wait` 太短，慢 span 还没到就做了决定 | 调大 `decision_wait`，代价是更多内存 |
| Collector OOMKilled | `num_traces` 太大或没配 `memory_limiter` | 加 `memory_limiter` 并放第一个；按流量估算 `num_traces` |

## 进阶挑战

1. 把 Collector 扩到 2 副本，前面再加一层 Collector 用 `loadbalancing` 导出器（`routing_key: traceID`）分发，验证尾部采样结果依然完整。
2. 给 `tail_sampling` 加一条 `string_attribute` 策略，凡是 `tenant=vip` 的 trace 全部保留，再用 telemetrygen 的 `--telemetry-attributes tenant=\"vip\"` 验证。
3. 给 Collector 写 ServiceMonitor（端口 8888），在 Grafana 里做一个面板：接收 span 速率、导出 span 速率、各采样策略命中数。

## 小结

- trace 是一次请求，span 是其中一段工作；`traceparent` 头把它们跨服务串起来。
- OpenTelemetry 让应用只依赖 API 和 OTLP，后端可替换；Collector 负责处理和路由。
- 头部采样便宜但盲目，尾部采样能保留错误和慢请求，代价是内存和路由约束。
- `memory_limiter` 放第一个、`batch` 放最后，Collector 自身的指标要监控。

## 延伸阅读

- [W3C Trace Context](https://www.w3.org/TR/trace-context/)
- [OpenTelemetry Collector 配置](https://opentelemetry.io/docs/collector/configuration/)
- [tail_sampling processor](https://github.com/open-telemetry/opentelemetry-collector-contrib/tree/main/processor/tailsamplingprocessor)
- [Jaeger v2](https://www.jaegertracing.io/docs/latest/)
- 下一篇：[OpenTelemetry Operator 自动埋点](otel-operator)；后端对比：[Tempo 与 Grafana](tempo)
