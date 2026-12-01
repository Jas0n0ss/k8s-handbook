---
level: "L4 · 实战"
difficulty: "实战"
duration: "90 分钟"
prereq: "Deployment、Service、Ingress、Kustomize"
---

# 微服务商城实战

> 单体应用出错，看一个日志文件就够；微服务出错，你面对的是十几个服务、几种语言和一条跨服务的调用链。本章部署一套 11 个服务的商城 Online Boutique，接上 OpenTelemetry 和 Jaeger，把一次下单请求从前端一路追到支付和邮件，再故意弄坏一个服务，看故障怎么在链路上暴露出来。

## 你将学到

- 微服务之间靠什么互相找到：Service 名、端口、环境变量与跨 namespace 寻址
- 用 Kustomize 引用上游发布清单，再叠加自己的补丁（删 Service、加环境变量、加 Ingress）
- OpenTelemetry 的数据路径：应用 SDK → Collector → Jaeger，以及为什么中间要放 Collector
- 从 Trace 里定位故障服务、看延迟分布
- 扩缩容与故障注入对链路的影响

## 为什么需要它

这套案例的价值不在「装十一个服务」，而在于让你体会**服务发现**和**可观测性**。每个服务启动时只知道一组 `XXX_SERVICE_ADDR` 环境变量，任何一个地址写错，表现都是前端 500，日志里往往只有一句 `connection refused` 或 `context deadline exceeded`。没有链路追踪，你只能挨个服务翻日志。

Online Boutique 是 Google 维护的微服务演示项目，服务用 Go、C#、Node.js、Python、Java 五种语言写成，彼此用 gRPC 通信，只依赖一个 Redis，单个发布清单就能跑起来，很适合在实验集群里练手。

| 服务 | 语言 | 端口 | 作用 |
| --- | --- | --- | --- |
| frontend | Go | 8080 | Web 前端，调用所有后端 |
| cartservice | C# | 7070 | 购物车，数据存 Redis |
| productcatalogservice | Go | 3550 | 商品目录 |
| currencyservice | Node.js | 7000 | 汇率换算，调用最频繁 |
| paymentservice | Node.js | 50051 | 模拟扣款 |
| shippingservice | Go | 50051 | 运费与发货 |
| emailservice | Python | 8080 | 下单确认邮件（模拟） |
| checkoutservice | Go | 5050 | 下单编排：购物车 → 支付 → 发货 → 邮件 |
| recommendationservice | Python | 8080 | 推荐 |
| adservice | Java | 9555 | 广告 |
| loadgenerator | Python/Locust | — | 持续模拟用户访问 |
| redis-cart | — | 6379 | 购物车存储 |

```mermaid
%% title: Online Boutique 调用关系
flowchart TB
  u("用户 / loadgenerator"):::external --> fe("frontend"):::frontend
  fe --> cat("商品 · 汇率 · 推荐 · 广告"):::backend
  fe --> co("checkoutservice"):::security
  fe --> cart("cartservice"):::backend
  co --> cart
  co --> pay("payment · shipping · email"):::backend
  cart --> redis[("redis-cart")]:::database
  co -. OTLP .-> oc("OTel Collector"):::messagebus --> j[("Jaeger")]:::database
  fe -. OTLP .-> oc
```

> 图：请求从入口进入 frontend，再扇出到各后端；checkout 串起购物车、支付、发货、邮件；链路数据经 Collector 汇入 Jaeger。

::: tip Java 生态的同类案例
国内课程常用 mall 商城 + Nacos + SkyWalking 做这一章，组件更多（MySQL 主从、Nacos 集群、Redis Sentinel、RabbitMQ、MongoDB、Elasticsearch），完整跑起来至少要 3 台 4C8G。思路完全一样：先基础服务、后业务服务，注册中心与配置中心先于应用。本章选 Online Boutique 是因为它能在小集群里完整复现，链路追踪改用厂商中立的 OpenTelemetry。
:::

## 核心概念

### 服务之间怎么找到彼此

frontend 的 Deployment 里有这样一组环境变量：

```yaml
env:
  - name: PRODUCT_CATALOG_SERVICE_ADDR
    value: "productcatalogservice:3550"
  - name: CURRENCY_SERVICE_ADDR
    value: "currencyservice:7000"
  - name: CART_SERVICE_ADDR
    value: "cartservice:7070"
  - name: CHECKOUT_SERVICE_ADDR
    value: "checkoutservice:5050"
```

`productcatalogservice` 是同一 namespace 下的 Service 名，CoreDNS 会补全成 `productcatalogservice.shop.svc.cluster.local`。这里没有注册中心——Kubernetes 的 Service + DNS 本身就是服务发现。

跨 namespace 时短名就不够了。本章的 Jaeger 放在 `tracing` namespace，Collector 在 `shop`，所以 Collector 的导出地址必须写成 `jaeger.tracing.svc.cluster.local:4317`（或至少 `jaeger.tracing`）。只写 `jaeger:4317` 会在 `shop` 里解析失败。

### 启动顺序与依赖

Kubernetes 不保证启动顺序，Online Boutique 的做法是：服务启动不依赖下游，调用失败时返回错误，等下游就绪后自然恢复。所以你会看到部署初期 frontend 偶尔报错、几十秒后全部正常。这比「用 initContainer 等待依赖」更健壮：下游重启时上游不需要跟着重启。

有状态依赖（数据库、注册中心）则不同。mall 那类架构里 Nacos 必须先于业务服务就绪，否则业务服务启动时拉不到配置会直接退出，这类场景才需要 initContainer 或 startupProbe 兜底。

### 为什么中间放一个 Collector

应用可以直接把 OTLP 发给 Jaeger，但中间放一个 OpenTelemetry Collector 有三个好处：

1. **解耦后端**：应用只认识 `opentelemetrycollector:4317`，后端从 Jaeger 换成 Tempo、SkyWalking 或云厂商，只改 Collector 配置，不重启应用。
2. **批量与限流**：`batch` 处理器攒批发送，`memory_limiter` 防止后端变慢时 Collector 自己 OOM。
3. **加工数据**：采样、加属性、脱敏都在 Collector 里做。

```mermaid
%% title: 链路数据：shop → Collector → Jaeger
flowchart TB
  subgraph shop["namespace shop"]
    fe("frontend"):::frontend
    co("checkoutservice"):::backend
    pay("paymentservice"):::backend
    oc("opentelemetrycollector<br/>:4317"):::messagebus
  end
  subgraph tracing["namespace tracing"]
    j[("jaeger :4317")]:::database --> ui("Jaeger UI :16686"):::frontend
  end
  fe --> oc
  co --> oc
  pay --> oc
  oc == "jaeger.tracing.svc:4317" ==> j
```

### Kustomize 叠加上游清单

上游发布的 `kubernetes-manifests.yaml` 是一份完整清单，但有两处不合本环境：它带一个 `type: LoadBalancer` 的 `frontend-external`，也没开 tracing。直接改上游文件，下次升级就要重新改一遍；用 Kustomize 引用固定 tag 的上游文件，再叠三个补丁，升级时只改 tag：

- `namespace: shop`：所有资源放进 `shop`
- `$patch: delete`：删掉 `frontend-external`
- 带 `target` 的补丁：用正则一次匹配五个 Deployment，追加 tracing 环境变量

### 资源规划

上游清单给每个服务都写了 requests（多数 100m CPU / 64–220Mi 内存），整套加起来约 1.5 核、2Gi 内存，三台 2C4G 的 worker 足够。adservice（Java）启动最慢、内存最大，loadgenerator 默认 10 个并发用户。

## 动手实验

### 实验：部署商城，接通链路追踪，再做故障注入

**目标**：商城能通过 `shop.home.arpa` 打开并下单；Jaeger 里能看到一次下单经过 frontend → checkout → payment/shipping/email 的完整链路；能从链路里定位被注入故障的服务。

**环境**：统一实验环境，需要 Traefik（入口 192.168.2.210）和 metrics-server；工作机能访问 GitHub（Kustomize 要拉上游清单）。

清单在仓库 [`labs/delivery/microservices/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/microservices)：

```text
microservices/
├── tracing/
│   ├── kustomization.yaml
│   ├── namespace.yaml
│   └── jaeger.yaml
└── shop/
    ├── kustomization.yaml
    ├── namespace.yaml
    ├── otel-collector.yaml
    └── ingress.yaml
```

**步骤 1 · 前置检查**

```bash
kubectl get ingressclass
kubectl top nodes
kubectl get nodes -o custom-columns=NAME:.metadata.name,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory
```

确认有 `traefik` IngressClass，worker 合计空闲至少 2 核、3Gi。

**步骤 2 · 部署 Jaeger**

```yaml [labs/delivery/microservices/tracing/jaeger.yaml（节选）]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: jaeger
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

Jaeger v2 基于 OpenTelemetry Collector 重写，原生接收 OTLP，all-in-one 模式默认内存存储，Pod 重启数据就没了，生产要接 Elasticsearch / OpenSearch / Cassandra。

```bash
cd labs/delivery/microservices
kubectl apply -k tracing/
kubectl -n tracing rollout status deploy/jaeger
kubectl -n tracing get svc,ingress
```

```console
NAME             TYPE        CLUSTER-IP     PORT(S)
service/jaeger   ClusterIP   10.96.31.205   4317/TCP,4318/TCP,16686/TCP

NAME                               CLASS     HOSTS              ADDRESS
ingress.networking.k8s.io/jaeger   traefik   jaeger.home.arpa   192.168.2.210
```

**步骤 3 · 看懂 Collector 配置**

```yaml [labs/delivery/microservices/shop/otel-collector.yaml（ConfigMap 部分）]
receivers:
  otlp:
    protocols:
      grpc:
        endpoint: 0.0.0.0:4317
      http:
        endpoint: 0.0.0.0:4318
processors:
  batch: {}
  memory_limiter:
    check_interval: 1s
    limit_mib: 200
exporters:
  otlp_grpc:
    endpoint: jaeger.tracing.svc.cluster.local:4317
    tls:
      insecure: true
  debug:
    verbosity: basic
extensions:
  health_check:
    endpoint: 0.0.0.0:13133
service:
  extensions: [health_check]
  pipelines:
    traces:
      receivers: [otlp]
      processors: [memory_limiter, batch]
      exporters: [otlp_grpc, debug]
```

一条 pipeline 由 receivers → processors → exporters 组成。Collector 0.16x 起 OTLP gRPC 导出器的名字是 `otlp_grpc`（旧名 `otlp` 仍能用但已弃用），HTTP 版是 `otlp_http`。`debug` exporter 把收到的 span 数量打到 Collector 日志里，排查「应用到底有没有发数据」时很有用。

**步骤 4 · 看懂 Kustomize 叠加**

```yaml [labs/delivery/microservices/shop/kustomization.yaml]
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
namespace: shop
resources:
  - namespace.yaml
  - https://raw.githubusercontent.com/GoogleCloudPlatform/microservices-demo/v0.10.7/release/kubernetes-manifests.yaml
  - otel-collector.yaml
  - ingress.yaml
patches:
  - patch: |-
      $patch: delete
      apiVersion: v1
      kind: Service
      metadata:
        name: frontend-external
  - target:
      kind: Deployment
      name: "checkoutservice|currencyservice|emailservice|frontend|paymentservice"
    patch: |-
      apiVersion: apps/v1
      kind: Deployment
      metadata:
        name: tracing
      spec:
        template:
          spec:
            containers:
              - name: server
                env:
                  - name: ENABLE_TRACING
                    value: "1"
                  - name: COLLECTOR_SERVICE_ADDR
                    value: "opentelemetrycollector:4317"
                  - name: OTEL_SERVICE_NAME
                    valueFrom:
                      fieldRef:
                        fieldPath: metadata.labels['app']
```

第二个补丁里 `metadata.name: tracing` 只是占位，真正生效的是 `target.name` 的正则。`OTEL_SERVICE_NAME` 用 Downward API 取 Pod 的 `app` 标签，五个服务共用一份补丁也能各自报出正确的服务名。

先渲染看看结果，再应用：

```bash
kubectl kustomize shop/ | grep -c "^kind:"
kubectl kustomize shop/ | grep -A8 "name: ENABLE_TRACING" | head -12
kubectl kustomize shop/ | grep frontend-external || echo "frontend-external removed"
```

```console
39
            - name: ENABLE_TRACING
              value: "1"
            - name: COLLECTOR_SERVICE_ADDR
              value: opentelemetrycollector:4317
            - name: OTEL_SERVICE_NAME
              valueFrom:
                fieldRef:
                  fieldPath: metadata.labels['app']
frontend-external removed
```

**步骤 5 · 部署商城**

```bash
kubectl apply -k shop/
kubectl -n shop get pods -w
```

镜像来自 `us-central1-docker.pkg.dev`，第一次拉取要几分钟。等全部就绪：

```bash
kubectl -n shop wait --for=condition=available deploy --all --timeout=10m
kubectl -n shop get pods -o wide
```

```console
NAME                                     READY   STATUS    RESTARTS   NODE
adservice-6b7c9d8f4-2x9kp                1/1     Running   0          worker-1
cartservice-5c8f7d6b9-7qz4m              1/1     Running   0          worker-2
checkoutservice-7d9f8c6b5-k2p8n          1/1     Running   0          worker-3
currencyservice-6f8b9c7d4-m4x7q          1/1     Running   0          worker-1
emailservice-5b9c8d7f6-p8k2m             1/1     Running   0          worker-2
frontend-7c8d9f6b5-q2m4x                 1/1     Running   0          worker-3
loadgenerator-6d9f8b7c5-x7k2p            1/1     Running   0          worker-1
opentelemetrycollector-5f7d8c9b6-r4n2k   1/1     Running   0          worker-2
paymentservice-8c7d6f9b5-z2x4m           1/1     Running   0          worker-3
productcatalogservice-6b8c9d7f5-n4k7p    1/1     Running   0          worker-1
recommendationservice-7f9b8c6d5-w2m8q    1/1     Running   0          worker-2
redis-cart-5d8f9c7b6-t4p2k               1/1     Running   0          worker-3
shippingservice-9c8b7d6f5-y7n2m          1/1     Running   0          worker-1
```

部署初期 loadgenerator 或 frontend 出现一两次重启是正常的（下游还没就绪），之后应该稳定。

**步骤 6 · 验证服务发现**

在 frontend 所在的 namespace 里起一个调试 Pod，看 DNS 怎么解析短名和全名：

```bash
kubectl -n shop run dns --rm -it --restart=Never --image=busybox:1.38 -- sh -c '
  nslookup productcatalogservice
  nslookup jaeger 2>&1 | tail -2
  nslookup jaeger.tracing'
```

```console
Name:      productcatalogservice.shop.svc.cluster.local
Address:   10.96.120.33
** server can't find jaeger.shop.svc.cluster.local: NXDOMAIN
Name:      jaeger.tracing.svc.cluster.local
Address:   10.96.31.205
```

短名 `jaeger` 在 `shop` 里查不到，这正是跨 namespace 必须写全的原因。

**步骤 7 · 打开商城并下单**

```bash
echo "192.168.2.210 shop.home.arpa jaeger.home.arpa" | sudo tee -a /etc/hosts
curl -s -o /dev/null -w '%{http_code}\n' http://shop.home.arpa/
```

```console
200
```

浏览器打开 `http://shop.home.arpa`，随便挑一件商品 Add to Cart，再点 Place Order。页面显示订单号即为成功。

**步骤 8 · 在 Jaeger 里看链路**

先确认 Collector 收到了数据：

```bash
kubectl -n shop logs deploy/opentelemetrycollector --tail=5
```

```console
info  Traces  {"resource spans": 3, "spans": 27}
info  Traces  {"resource spans": 5, "spans": 64}
```

打开 `http://jaeger.home.arpa`：

1. Service 下拉框里应该有 `frontend`、`checkoutservice`、`currencyservice`、`paymentservice`、`emailservice` 五个服务。
2. Service 选 `frontend`，Operation 选 `/cart/checkout`（或 `POST /cart/checkout`），点 Find Traces。
3. 打开一条 Trace，展开后能看到 frontend → checkoutservice → `PlaceOrder` 下的 currency、payment、email 等子调用，每个 span 都有耗时。
4. 右上角切到 Trace Graph / System Architecture，看服务之间的依赖拓扑。

没开 tracing 的服务（cartservice、productcatalog、shipping 等）不会出现为独立的 Service，但调用它们的 client span 会出现在调用方下面。

**步骤 9 · 扩缩容**

loadgenerator 默认 10 个用户，加大压力再看 HPA 前后的变化：

```bash
kubectl -n shop set env deploy/loadgenerator USERS=50
kubectl -n shop top pods --sort-by=cpu | head -6
kubectl -n shop autoscale deploy frontend --cpu-percent=60 --min=1 --max=4
kubectl -n shop get hpa frontend -w
```

```console
NAME       REFERENCE             TARGETS        MINPODS   MAXPODS   REPLICAS
frontend   Deployment/frontend   cpu: 142%/60%  1         4         1
frontend   Deployment/frontend   cpu: 142%/60%  1         4         3
frontend   Deployment/frontend   cpu: 51%/60%   1         4         3
```

frontend 扩到多副本后，Service 自动把流量分给所有就绪的 Pod，Jaeger 里每个 span 的 `hostname` tag 会出现不同的 Pod 名。

**步骤 10 · 故障注入：让 currencyservice 消失**

```bash
kubectl -n shop scale deploy currencyservice --replicas=0
curl -s -o /dev/null -w '%{http_code}\n' http://shop.home.arpa/
kubectl -n shop logs deploy/frontend --tail=3
```

```console
500
{"error":"could not retrieve currencies: rpc error: code = Unavailable desc = connection error: ..."}
```

回到 Jaeger，Service 选 `frontend`，勾选 Tags 输入 `error=true`，找到最新的 Trace：出错的 span 被标红，展开能看到调用 `CurrencyService/GetSupportedCurrencies` 失败。这就是链路追踪的价值——不用挨个服务翻日志，一眼看出故障点。

恢复：

```bash
kubectl -n shop scale deploy currencyservice --replicas=1
kubectl -n shop rollout status deploy/currencyservice
```

**步骤 11 · 故障注入：地址写错**

模拟一次「配置错误」：把 checkoutservice 的支付地址改成不存在的 Service。

```bash
kubectl -n shop set env deploy/checkoutservice PAYMENT_SERVICE_ADDR=paymentsvc:50051
kubectl -n shop rollout status deploy/checkoutservice
```

页面上浏览商品正常，但下单失败。Jaeger 里看 `checkoutservice` 的 `PlaceOrder`，失败的子 span 指向 `paymentsvc`，错误信息里有 `name resolver error` 或 `produced zero addresses`。改回来：

```bash
kubectl -n shop set env deploy/checkoutservice PAYMENT_SERVICE_ADDR=paymentservice:50051
```

**步骤 12 · 清理**

```bash
kubectl delete -k shop/
kubectl delete -k tracing/
```

### 验证清单

- [ ] `kubectl -n shop get pods` 13 个 Pod 全部 `1/1 Running`，且无持续重启
- [ ] `http://shop.home.arpa` 返回 200，能完成一次下单
- [ ] Collector 日志里持续出现 `Traces` 统计
- [ ] Jaeger 中能看到 5 个服务，下单 Trace 包含 checkout → payment / email 子调用
- [ ] 缩容 currencyservice 后能在 Jaeger 里找到 `error=true` 的 span
- [ ] HPA 能在加压后把 frontend 扩容

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| `kubectl apply -k shop/` 报无法获取 URL | 工作机访问不了 GitHub | 先下载 `kubernetes-manifests.yaml` 到 `shop/`，把 resources 改成本地文件名 |
| Pod `ImagePullBackOff` | 节点访问不了 `us-central1-docker.pkg.dev` | 配镜像代理，或推到 Harbor 后用 Kustomize `images:` 改地址 |
| frontend 持续 500 | 某个后端未就绪或地址写错 | `kubectl -n shop logs deploy/frontend`，看错误里的服务名 |
| Jaeger 没有任何服务 | Collector 导出地址错；应用没开 tracing | 看 Collector 日志里的 `Exporting failed`；确认 Pod 里有 `ENABLE_TRACING=1` |
| Collector 日志 `connection refused` 指向 `jaeger:4317` | 跨 namespace 用了短名 | 改成 `jaeger.tracing.svc.cluster.local:4317` |
| Jaeger 重启后链路全没了 | all-in-one 默认内存存储 | 实验正常现象；生产接持久化存储 |
| adservice 反复重启 | Java 启动慢、内存不足 | 看 `describe pod` 是否 OOMKilled，适当调大 limit |

## 进阶挑战

1. 启用上游的 `network-policies` 组件（在 `components:` 里引用 `https://github.com/GoogleCloudPlatform/microservices-demo//kustomize/components/network-policies?ref=v0.10.7`），验证只有 frontend 能访问 cartservice。
2. 把 Collector 的 exporter 换成 Grafana Tempo，在 Grafana 里用 TraceQL 查询 `{ status = error }`，体会「后端换了，应用不动」。
3. 在 Collector 加一个 `tail_sampling` 处理器（需要 contrib 发行版 `otel/opentelemetry-collector-contrib`），只保留出错或耗时超过 500ms 的链路。
4. 用 Kustomize `images:` 把所有镜像改到自建 Harbor（`harbor.home.arpa/library/...`），模拟离线环境部署。

## 小结

- Kubernetes 的 Service + DNS 就是最基础的服务发现：同 namespace 用短名，跨 namespace 写 `<svc>.<ns>.svc.cluster.local`。
- 引用上游固定 tag 的清单，再用 Kustomize 补丁做本地定制，升级时只改 tag。
- 链路追踪的路径是 SDK → Collector → 后端；Collector 让应用和后端解耦。
- 故障排查先看 Trace 定位服务，再看那个服务的日志和指标。

## 延伸阅读

- [Online Boutique](https://github.com/GoogleCloudPlatform/microservices-demo)
- [OpenTelemetry Collector 配置](https://opentelemetry.io/docs/collector/configuration/)
- [Jaeger v2 文档](https://www.jaegertracing.io/docs/latest/)
- 相关章节：[Kustomize](kustomize)、[私有云环境综合案例](private-cloud)
