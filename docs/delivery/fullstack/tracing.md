---
level: "L4 · 实战"
difficulty: "实战"
duration: "70 分钟"
prereq: "OpenTelemetry、Tempo、Grafana 基础"
---

# 全链路追踪：从浏览器到 Kafka

> 仓库里已经有 Collector、Tempo、OTel Operator 和控制面追踪的原理文章，但 fullstack 这条链路一直有两个断点：`web` 没有埋点，`inventory` 没有从 HTTP header 提取 traceparent。结果就是 `order-service` 自己生成一条新 trace，`web` 和 `inventory` 在 Tempo 里各成一段孤岛。这一章先补上这两个断点，再用一笔真实订单验证「浏览器 → web → order → payment/inventory → Kafka」是不是同一条 trace。

## 你将学到

- W3C `traceparent` 在 Go、Java、Rust 三种服务里如何传递
- `otelhttp` 服务端/客户端埋点，以及 Java Agent 自动埋点的边界
- Rust `axum` 如何从请求头提取上下文并创建 server span
- Tempo 的查询 API、Grafana Explore 与 TraceQL 怎么定位一条订单
- 同步调用与 outbox/Kafka 异步边界为什么不能简单用 parent-child
- 一条 trace 缺失时，按「入口 → 传播 → 导出 → 采样」定位

## 为什么需要它

一次下单的调用链是：

```text
浏览器 fetch
  → Higress
    → web（Go 反向代理）
      → order-service（Java）
        → payment-service（Go）
        → inventory-service（Rust）
        → MySQL / outbox
          → Kafka order-events
```

只装 Tempo 和 Collector 不会自动得到这条链。每一跳都要做两件事：

1. **接收方**从 `traceparent` 提取上下文，创建 child span；
2. **发送方**把当前上下文注入到下一跳的请求头。

少任何一跳，trace 就会在那里断开。`order-service` 是 Java Agent 自动埋点，`payment-service` 手写了 `otelhttp`，而 `web` 和 `inventory` 原来都没有完整的这两步，所以之前的 trace 只能看到 order 自己。

## 核心概念

### trace、span 与 traceparent

```text
00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01
│  │                                │                │
│  │                                │                └─ flags：01 表示 sampled
│  │                                └─ parent span id（16 hex）
│  └─ trace id（32 hex）
└─ version
```

- **trace** 是一次请求的全局 ID；
- **span** 是一段有开始/结束/属性的工作；
- **parent span id** 决定 span 在树里的位置；
- `tracestate` 携带厂商扩展，不用来放业务字段。

### 同步与异步：什么时候用 span link

同步调用有明确的「谁等谁」，用 parent-child 合理：

```text
web.server
  └─ web.client POST /api/orders
       └─ order.server POST /api/orders
            ├─ order.client POST /payment/reserve
            └─ order.client POST /inventory/reserve
```

outbox 不一样：订单事务提交时写入 outbox，几秒后 relay 才发 Kafka。把「几秒后的发送」硬挂在原 HTTP span 下面，会得到一个持续时间极长、跨进程重启就断的假父子关系。正确做法是：

- 在订单确认时保存当时的 `SpanContext`；
- relay 发布时创建 `outbox.publish` span，用 **Span Link** 指向原上下文；
- 同时把 `traceparent` 注入 Kafka header，让下游消费者能继续。

Span Link 表达「相关但非父子」，这也是消息队列、批处理、定时任务的标准做法。

### 采样

fullstack 默认 `parentbased_always_on`，保证演示能看到全部 trace。生产不要全量：

- **头部采样**：在入口按比例决定，简单但可能丢长尾；
- **尾部采样**：Collector 看完整 trace 后再决定，适合「只保留错误/慢请求」，但需要 `loadbalancing` exporter 把同一 trace 送到同一 Collector。

### 数据流

```mermaid
%% title: fullstack 的 trace 数据流
flowchart LR
  browser("浏览器<br/>生成 traceparent"):::external
  hg("Higress"):::security
  web("web<br/>Go otelhttp"):::frontend
  order("order-service<br/>Java Agent"):::backend
  pay("payment-service<br/>Go otelhttp"):::backend
  inv("inventory-service<br/>Rust axum"):::backend
  col("OTel Collector<br/>gateway"):::cloud
  tempo[("Tempo")]:::database
  graf("Grafana<br/>Explore / TraceQL"):::frontend
  kafka[("Kafka<br/>producer span")]:::messagebus

  browser --> hg --> web --> order
  order --> pay
  order --> inv
  order --> kafka
  web -. OTLP .-> col
  order -. OTLP .-> col
  pay -. OTLP .-> col
  inv -. OTLP .-> col
  col --> tempo --> graf
```

## 三个服务的埋点方式

| 服务 | 方式 | 入站 | 出站 | 关键点 |
| --- | --- | --- | --- | --- |
| web | Go `otelhttp` | `otelhttp.NewHandler` | 反向代理 `otelhttp.NewTransport` | 浏览器 header 由页面生成 |
| order-service | Java Agent | Spring MVC 自动 | RestClient / Kafka 自动 | 不写业务代码，但要看 Agent 版本 |
| payment-service | Go `otelhttp` | `otelhttp.NewHandler` | 无下游 | 手动设置全局 propagator |
| inventory-service | Rust `tracing` + `axum` middleware | 提取 `traceparent` | 无下游 | `set_parent` + `Instrument` |
| outbox → Kafka | Java Agent / 手动 span | — | Kafka header | 异步边界建议 Span Link |

### web：入口和代理都要埋

```go
proxy.Transport = otelhttp.NewTransport(http.DefaultTransport)
srv := &http.Server{
    Handler: otelhttp.NewHandler(mux, "web"),
}
```

- `NewHandler` 为每个入站请求创建 server span；
- `NewTransport` 自动把当前上下文注入到 `/api/*` 的反向代理请求；
- `OTEL_EXPORTER_OTLP_ENDPOINT` 为空时只做传播，不导出，方便本地/E2E。

浏览器端不需要引入完整 OTel JS，只生成 header：

```js
function newTraceparent() {
  const b = new Uint8Array(24);
  crypto.getRandomValues(b);
  const hex = Array.from(b, x => x.toString(16).padStart(2, '0')).join('');
  return `00-${hex.slice(0, 32)}-${hex.slice(32, 48)}-01`;
}
fetch('/api/orders', {
  headers: { traceparent: newTraceparent() },
});
```

> 这不会产生「浏览器渲染 span」，只是让后端共享一个 trace ID。要把页面加载、资源请求也纳入，需要 OTel JS SDK + Collector 的 CORS 配置。

### inventory：Rust 的提取与 server span

```rust
let parent = global::get_text_map_propagator(|p| p.extract(&HeaderExtractor(req.headers())));
let span = tracing::info_span!(
    "http.server",
    http.method = %req.method(),
    http.target = %req.uri().path(),
    http.status_code = tracing::field::Empty,
    otel.kind = "server",
);
let _ = span.set_parent(parent);
let response = next.run(req).instrument(span.clone()).await;
span.record("http.status_code", response.status().as_u16());
```

没有 `set_parent`，Rust 侧会新建一条 trace；没有 `instrument`，handler 里的日志/业务 span 不会挂到 server span 下。

### 部署配置

`web` 需要注入 Collector 地址：

```yaml
env:
  - name: OTEL_EXPORTER_OTLP_ENDPOINT
    value: http://otel-collector.observability.svc.cluster.local:4318
  - name: OTEL_SERVICE_NAME
    value: web
  - name: OTEL_TRACES_SAMPLER
    value: parentbased_always_on
```

Collector 的 traces pipeline 至少要有 `memory_limiter → k8sattributes → batch → otlp/tempo`，完整配置见 [`observability/otel/collector.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/observability/otel/collector.yaml)：

```yaml
service:
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter, k8sattributes, resource, batch]
      exporters: [otlp/tempo]
```

Tempo 的 Helm values 在 [`observability/tempo/values.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/observability/tempo/values.yaml)。Grafana 数据源指向 `http://tempo.observability.svc.cluster.local:3200`。

## 动手实验

### 前提

完整平台已经部署：

```bash
cd labs/delivery/fullstack
./scripts/bootstrap.sh observability
./scripts/bootstrap.sh shop
```

确认 Collector 与 Tempo 正常：

```bash
kubectl -n observability get pods | grep -E 'otel-collector|tempo'
kubectl -n observability logs deploy/otel-collector --tail=20
kubectl -n observability port-forward svc/tempo 3200:3200
```

另开终端：

```bash
curl -s http://127.0.0.1:3200/ready
```

预期 `ready`。

### 步骤 1 · 发一笔可追踪的订单

脚本在 [`observability/tracing/trace-demo.sh`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/observability/tracing/trace-demo.sh)：

```bash
cd labs/delivery/fullstack/observability/tracing
SHOP_URL=http://shop.home.arpa ./trace-demo.sh
```

它会：

1. 生成固定 `traceparent`；
2. 下单；
3. 从 Tempo 查询该 trace；
4. 打印服务和 span，并断言 `web / order-service / payment-service / inventory-service` 都存在。

预期输出类似：

```text
trace_id=4bf92f3577b34da6a3ce929d0e0e4736
{"id":"...","status":"CONFIRMED"}
--- services ---
inventory-service
order-service
payment-service
web
--- spans ---
web             POST /api/orders
order-service   POST /api/orders
payment-service POST /payment/reserve
inventory-service POST /reserve
trace 完整：inventory-service,order-service,payment-service,web
```

### 步骤 2 · 手工验证 traceparent

不依赖脚本，手工构造：

```bash
TRACE_ID=$(openssl rand -hex 16)
SPAN_ID=$(openssl rand -hex 8)
curl -s -X POST http://shop.home.arpa/api/orders \
  -H 'Content-Type: application/json' \
  -H "Idempotency-Key: manual-${TRACE_ID}" \
  -H "traceparent: 00-${TRACE_ID}-${SPAN_ID}-01" \
  -d '{"sku":"SKU-001","qty":1,"amount":299}' | jq
```

查询：

```bash
curl -s "http://127.0.0.1:3200/api/traces/${TRACE_ID}" | jq '.batches | length'
```

返回的 `batches` 数量取决于批处理，不需要等于服务数；关键看 `resource.attributes` 里的 `service.name`。

### 步骤 3 · Grafana 里看瀑布图

1. Grafana → Explore → 数据源选 **Tempo**。
2. TraceQL 输入：

```text
{ resource.service.name = "order-service" && name = "POST /api/orders" }
```

3. 点进任意 trace，查看 span 瀑布、服务名、耗时。
4. 从 span 的 **Logs** 跳 Loki，从 **Metrics** 跳 Prometheus；跳转配置见[可观测与告警](observability)。

常用 TraceQL：

```text
{ duration > 500ms }
{ status = error }
{ resource.service.name = "inventory-service" && name = "POST /reserve" }
{ span.http.status_code >= 500 }
```

### 步骤 4 · 验证异步边界

下单后查 Kafka 事件：

```bash
kubectl -n data run kafka-cli --rm -it --restart=Never \
  --image=quay.io/strimzi/kafka:latest-kafka-4.0.0 -- \
  /opt/kafka/bin/kafka-console-consumer.sh \
  --bootstrap-server shop-kafka-kafka-bootstrap:9092 \
  --topic order-events --from-beginning --max-messages 1
```

如果 Java Agent 的 Kafka instrumentation 生效，Tempo 里会看到一个 `order-service` 的 producer span，名称通常包含 `order-events publish` 或 `send`。它**不一定是**原 HTTP trace 的 child：outbox relay 是定时任务，正确建模是 Span Link。

当前 demo 已经把订单 span 的 `traceparent` 落到 `outbox_events.trace_parent`，relay 会生成 `outbox.publish` 并 link 回原 trace，同时把上下文注入 Kafka header。demo 没有 Kafka 消费者，所以 trace 到生产端为止；消费者侧按下一节的方式 `extract` 即可续接。

## 异步 outbox 的 Span Link

### 为什么不能直接 parent-child

订单请求在 `OrderCommitService` 提交事务时就结束了；relay 2 秒后才执行。把 relay 的 span 作为原 server span 的 child，会出现：

- trace 持续时间被拉长到分钟级；
- 服务重启后 parent 已结束，仍然能创建 child，语义错误；
- 一个 outbox 批次包含多条订单，无法对应单一 parent。

### 推荐模型

```text
trace A: POST /api/orders
  └─ order.commit
       └─ outbox.enqueue (记录 SpanContext)

trace B: outbox.publish
  └─ kafka.produce (link → trace A 的 outbox.enqueue)
       └─ consumer.process (link → trace A)
```

实现要点：

1. `outbox_events` 增加 `trace_parent` 列，写入时保存 `00-<trace>-<span>-01`；
2. relay 读取后解析成 `SpanContext`；
3. `tracer.spanBuilder("outbox.publish").addLink(spanContext).startSpan()`；
4. 把新上下文注入 Kafka header，消费者用 `extract` 继续。

Java 关键代码：

```java
SpanContext origin = SpanContext.createFromRemoteParent(
    traceId, spanId, TraceFlags.getSampled(), TraceState.getDefault());
Span publish = tracer.spanBuilder("outbox.publish")
    .addLink(origin)
    .startSpan();
try (Scope scope = publish.makeCurrent()) {
    kafka.send(new ProducerRecord<>(topic, key, payload, headers));
}
```

Kafka header 注入：

```java
W3CTraceContextPropagator.getInstance().inject(
    Context.current(), record.headers(),
    (carrier, key, value) -> carrier.add(key, value.getBytes(StandardCharsets.UTF_8)));
```

当前 demo 已用 Flyway `V4__outbox_trace_parent.sql` 落库 `trace_parent`，并在 [`OutboxService.java`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/services/order-service/src/main/java/io/home/shop/order/service/OutboxService.java) 里创建 `outbox.publish` span、注入 Kafka header。消费者侧只需要：

```java
SpanContext remote = W3CTraceContextPropagator.getInstance()
    .extract(Context.current(), record.headers(), new TextMapGetter<Headers>() {
        @Override
        public Iterable<String> keys(Headers carrier) {
            return () -> java.util.stream.StreamSupport
                .stream(carrier.spliterator(), false)
                .map(Header::key).iterator();
        }

        @Override
        public String get(Headers carrier, String key) {
            Header header = carrier.lastHeader(key);
            return header == null ? null : new String(header.value(), StandardCharsets.UTF_8);
        }
    });
Span child = tracer.spanBuilder("consumer.process")
    .setParent(Context.current().with(Span.wrap(remote)))
    .startSpan();
```

`Header` 来自 `org.apache.kafka.common.header.Header`；`TextMapGetter` 来自 `io.opentelemetry.context.propagation.TextMapGetter`。

Tempo 里会看到两条 trace：原 HTTP trace，以及以 Span Link 关联的 `outbox.publish` trace。

## 常见问题与排错

**Tempo 查不到 trace**

- Collector 日志有没有 `traces` pipeline 的导出错误；
- `OTEL_EXPORTER_OTLP_ENDPOINT` 的协议是否匹配：HTTP 用 `:4318`，gRPC 用 `:4317`；
- 采样是不是 `always_off` 或尾部采样丢弃；
- Tempo 默认保留 24h，查的是不是旧 trace。

**有 trace 但少了 inventory**

- 看 inventory 是否设置了全局 propagator；
- 看是否调用了 `set_parent`；
- 看 RUST_LOG 是否把 `tracing` 过滤掉（span 仍会导出，但日志缺失）。

**web 的 trace id 和 order 不一致**

- 浏览器 header 是否被 Higress 改写/丢弃；
- web 的反向代理是否用了默认 `http.Transport` 而不是 `otelhttp.NewTransport`；
- order 的 Java Agent 是否注入成功（启动日志里的 `opentelemetry-javaagent`）。

**span 数量爆炸**

- 不要给每个 SQL/Redis 命令都建 span；
- 用 `OTEL_TRACES_SAMPLER_ARG` 控制比例；
- Collector 开 `memory_limiter` 和 `batch`，避免打爆 Tempo。

## 生产落地要点

- 入口采样率按流量定，错误/慢请求用尾部采样兜底；
- trace 属性不要放手机号、身份证、完整 URL query；用 `http.route` 而不是原始路径；
- Collector 用 gateway + agent 两层：agent 做批处理/资源补全，gateway 做采样/路由；
- Tempo 用对象存储 + 保留策略，Grafana 配 `tracesToLogs` / `tracesToMetrics`；
- 为 trace 查询建 SLO：`trace 查询 P95 < 2s`，避免排障时先等存储。

## 小结

一条完整 trace 的验收标准不是「Tempo 里有数据」，而是：

- 同一个 trace ID 能从 web 查到 inventory；
- 每个服务的 span 有正确的 parent；
- 异步 outbox 用 link 而不是假父子；
- Collector/Tempo/Grafana 的查询链路可复现。

相关原理与单组件实验：

- [链路追踪：原理、OpenTelemetry 与 Jaeger](../../platform/tracing)
- [OpenTelemetry Operator：零代码自动埋点](../../platform/otel-operator)
- [Tempo 与 Grafana：trace、指标、日志三者联动](../../platform/tempo)
- [Kubernetes 组件链路追踪](../../platform/k8s-tracing)
- [链路追踪与 SLO](../../tech/tracing)
