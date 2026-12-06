---
level: "L4 · 实战"
difficulty: "实战"
duration: "75 分钟"
prereq: "Istio 基础、Nacos、Spring Cloud Alibaba"
---

# 服务网格与 Nacos：mTLS、灰度与双发现的边界

> 流量进了集群，问题才真正开始：谁能调谁、传输是否加密、失败会不会雪崩、新版本怎么只放 10% 的流量、配置改了要不要重启。这一章把 Istio 和 Nacos 放在同一条链路上，但各自只做擅长的事——Istio 管东西向的传输与路由，Nacos 管注册与配置。两者都碰「服务发现」，边界必须先划清。

## 你将学到

- Istio minimal profile 的安装，以及 sidecar 注入的两种方式
- STRICT mTLS 与「网关照进来的明文」怎么共存，代价是什么
- VirtualService / DestinationRule / Rollout 三者如何配合做金丝雀
- 超时、重试、熔断的具体参数与它们互相覆盖的顺序
- Nacos 3 副本 + MySQL 的部署、命名空间与配置初始化
- Java（Spring Cloud Alibaba）、Go、Rust 三种语言的注册/配置接入
- 为什么网关不能直接按 Nacos 实例路由

## 拓扑与边界

```mermaid
%% title: 控制面与数据面：Higress 与 Istio 各管一段
flowchart TB
  subgraph edge["边缘"]
    hg("Higress<br/>独立 Istiod"):::security
  end
  subgraph mesh["shop 命名空间（Istio）"]
    web("web<br/>PERMISSIVE"):::frontend
    ord("order<br/>STRICT"):::backend
    pay("payment<br/>STRICT"):::backend
    inv("inventory<br/>STRICT"):::backend
  end
  subgraph ctrl["控制面"]
    istiod("istiod<br/>下发配置"):::cloud
    nacos("Nacos 3 副本"):::cloud
    mysql[("MySQL")]:::database
  end
  hg -->|"明文"| web
  web -->|"mTLS"| ord
  ord -->|"mTLS"| pay
  ord -->|"mTLS"| inv
  istiod -.->|"xDS"| web & ord & pay & inv
  nacos --> mysql
  ord -.->|"注册/配置"| nacos
  pay -.->|"注册/配置"| nacos
  inv -.->|"注册/配置"| nacos
```

> 图：Higress 自带一个 Istiod，只服务网关；`shop` 的 sidecar 由另一个 istiod 管理。两个控制面互不干扰，这是刻意的隔离。

### 为什么不让 Higress 直连 Nacos 实例

Higress 支持 `McpBridge` 把 Nacos 注册的服务直接变成上游，看起来很美，但在这套架构里会出问题：

1. Nacos 返回的是 **Pod IP:端口**，网关直连会绕过 `order` 的 Service，也绕过 sidecar 的入站策略；
2. STRICT mTLS 下，网关不在网格内，握手失败；
3. 灰度权重在 Istio 的 VirtualService 里，网关绕过网格后规则不生效。

所以本文的分工是：

- **寻址**：Kubernetes Service DNS（`order-service:8080`），由 kube-proxy 与 sidecar 共同处理；
- **注册**：Nacos 记录实例与元数据，供控制台、灰度平台和 Spring Cloud 客户端使用；
- **配置**：Nacos 下发业务参数，启动时读取。

这样两边都保留，但没有「双写双读」的不一致。

## 安装 Istio

```bash
istioctl install -y -f labs/delivery/fullstack/platform/istio/istiooperator.yaml
kubectl -n istio-system rollout status deploy/istiod --timeout=5m
```

`IstioOperator` 的关键项：

```yaml [platform/istio/istiooperator.yaml]
profile: minimal
meshConfig:
  enablePrometheusMerge: true
  accessLogFile: /dev/stdout
  defaultConfig:
    holdApplicationUntilProxyStarts: true
```

- `minimal` 不装 ingress/egress gateway。南北向已经由 Higress 负责，再装一个 Istio Gateway 只会多一跳。
- `enablePrometheusMerge` 让应用指标出现在 sidecar 的 `15020/stats/prometheus`，Prometheus 不需要为了 mTLS 加入网格。
- `holdApplicationUntilProxyStarts` 避免应用比 sidecar 先启动，导致启动阶段的外呼失败。

注入 sidecar：

```bash
kubectl label namespace shop istio-injection=enabled --overwrite
kubectl -n shop rollout restart deploy web payment-service inventory-service
kubectl -n shop rollout restart rollout order-service
```

验证：

```bash
kubectl -n shop get pod -l app=order-service
```

```text
NAME                             READY   STATUS
order-service-7d9c8f6b5-2xk4p    2/2     Running
```

`2/2` 表示业务容器 + `istio-proxy` 都起来了。

## mTLS：STRICT 与一个例外

```yaml [gitops/shop-deploy/apps/shop/base/20-istio.yaml（节选）]
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: default
  namespace: shop
spec:
  mtls:
    mode: STRICT
---
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: web-permissive
  namespace: shop
spec:
  selector:
    matchLabels:
      app: web
  mtls:
    mode: PERMISSIVE
```

为什么 `web` 例外：Higress 不在网格内，它到 `web` 的连接是明文。STRICT 会直接拒绝，表现为网关 503。

三条升级路径：

| 方案 | 全链路 STRICT | 代价 |
| --- | --- | --- |
| `web` 保持 PERMISSIVE | 否 | 网关到 web 这一跳明文，但在集群网络内 |
| Higress 后加 Istio ingress gateway | 是 | 多一跳、多一个网关要维护 |
| 给 Higress 配 Istio CA 签发的证书 | 是 | 证书轮换、SPIFFE 身份对齐，复杂度高 |

本文选第一条，因为它是唯一不会把演示搞崩的方案；生产按合规要求选后两条。

验证 STRICT 生效：

```bash
kubectl -n shop exec deploy/web -- \
  curl -s -o /dev/null -w '%{http_code}\n' http://order-service:8080/healthz
```

```text
200
```

从一个没有 sidecar 的 Pod 访问：

```bash
kubectl -n default run no-mesh --rm -it --image=curlimages/curl --restart=Never -- \
  curl -s -o /dev/null -w '%{http_code}\n' http://order-service.shop.svc.cluster.local:8080/healthz
```

预期连接被重置或返回 503。这是 STRICT 的正常表现。

## 金丝雀：Rollout + VirtualService + 分析

### 资源关系

- **Rollout** 管理两套 ReplicaSet（stable / canary）和两个 Service；
- **DestinationRule** 定义 `stable` / `canary` 两个 subset，label 由 Rollout 控制器打；
- **VirtualService** 定义 `primary` 路由，权重由 Rollout 控制器改；
- **AnalysisTemplate** 查询 Prometheus，决定继续还是中止。

```yaml [gitops/shop-deploy/apps/shop/base/13-order-rollout.yaml（节选）]
steps:
  - setWeight: 10
  - pause: {duration: 30s}
  - analysis:
      templates:
        - templateName: order-success-rate
  - setWeight: 50
  - pause: {duration: 30s}
  - setWeight: 100
```

发布：

```bash
kubectl argo rollouts -n shop set image order-service \
  order-service=harbor.home.arpa/shop/order-service:<sha>
kubectl argo rollouts -n shop get rollout order-service --watch
```

观察权重变化：

```bash
watch -n2 'kubectl -n shop get virtualservice order-service -o jsonpath="{.spec.http[0].route[*].weight}"'
```

### 分析失败会怎样

把 `SUCCESS_CONDITION` 故意调到不可能达到的值，或让 payment 失败率升高，Rollout 会在 analysis 阶段：

1. 标记 `Degraded`；
2. 权重回到 100/0；
3. 保留 canary ReplicaSet 供排查；
4. 在 `kubectl argo rollouts get rollout` 里显示失败原因。

手工中止：

```bash
kubectl argo rollouts -n shop abort order-service
```

## 超时、重试、熔断

三个参数容易互相覆盖，顺序是：**VirtualService 的 timeout/retries > DestinationRule 的连接池/异常剔除 > 应用自己的超时**。

```yaml [gitops/shop-deploy/apps/shop/base/20-istio.yaml（节选）]
http:
  - name: primary
    route: [...]
    retries:
      attempts: 2
      perTryTimeout: 1s
      retryOn: 5xx,reset,connect-failure
    timeout: 5s
```

```yaml
trafficPolicy:
  connectionPool:
    tcp: {maxConnections: 100}
    http: {http2MaxRequests: 1000, maxRequestsPerConnection: 20}
  outlierDetection:
    consecutive5xxErrors: 5
    interval: 10s
    baseEjectionTime: 30s
    maxEjectionPercent: 50
```

原则：

- 应用侧的超时必须比网格侧短，否则网格重试时上游还在处理，放大重复写入；
- 下单带 `Idempotency-Key` 时是幂等的，但不要因此默认对 `POST /api/orders` 自动重试：调用方必须复用同一个 key。本文的 retry 只放在 `order → payment` 这种带幂等键的调用上；`web ↔ order` 不重试。
- `outlierDetection` 是「被动熔断」：连续 5 次 5xx 就把实例摘掉 30 秒。它不能替代限流和超时。

## 授权：默认拒绝

```yaml [gitops/shop-deploy/apps/shop/base/20-istio.yaml（节选）]
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: order-service
  namespace: shop
spec:
  selector:
    matchLabels:
      app: order-service
  action: ALLOW
  rules:
    - to:
        - operation:
            paths: ["/healthz", "/readyz", "/actuator/health/*"]
    - from:
        - source:
            principals: ["cluster.local/ns/shop/sa/web"]
```

要点：

- 一旦有了 ALLOW 规则，未匹配的请求默认拒绝；
- 健康检查单独放行，否则 kubelet 探针被拦；
- 每个服务用自己的 ServiceAccount（`web`、`order`、`payment`、`inventory`），不要共用一个 `default`；
- 指标抓取走 15020，不经过应用的 AuthorizationPolicy；如果直接抓 8080，需要额外放行 `observability` 命名空间。

## Nacos：集群、配置与注册

### 部署

清单在 [`platform/nacos/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/platform/nacos)：

```bash
kubectl apply -f labs/delivery/fullstack/platform/nacos/nacos.yaml
kubectl -n nacos rollout status statefulset/nacos --timeout=10m
```

三个副本通过 `NACOS_SERVERS` 组集群，gRPC 端口 9848/9849 必须互通。存储用 MySQL（不是 Derby），表结构由数据底座的 Job 导入。

```bash
kubectl apply -f labs/delivery/fullstack/platform/nacos/configmap.yaml
kubectl apply -f labs/delivery/fullstack/platform/nacos/bootstrap-job.yaml
kubectl -n nacos logs job/nacos-bootstrap
```

Job 做四件事：等就绪、登录、改默认密码、创建 `shop` 命名空间并发布三个配置。

### 配置内容

```yaml
# order-service.yaml
shop:
  max-amount: 100000
  max-item-amount: 50000
  max-qty: 3
  currency: CNY
```

```properties
# payment-service.properties
payment.max_amount=100000
payment.currency=CNY
payment.chaos_fail_rate=0
```

```properties
# inventory-service.properties
inventory.low_stock_threshold=10
inventory.chaos_fail_rate=0
```

Java 用 YAML，Go/Rust 用 properties：这是实现成本，不是偏好。Spring Cloud Alibaba 原生支持 YAML；Go/Rust 的极简客户端用 `key=value` 解析最稳。

### 三种语言的接入

**Java（Spring Cloud Alibaba）**

```yaml [services/order-service/src/main/resources/application.yml]
spring:
  config:
    import: optional:nacos:order-service.yaml?group=DEFAULT_GROUP&refreshEnabled=true
  cloud:
    nacos:
      server-addr: ${NACOS_ADDR:nacos.nacos.svc.cluster.local:8848}
      username: ${NACOS_USERNAME:nacos}
      password: ${NACOS_PASSWORD:ChangeMe-Nacos}
      discovery:
        namespace: ${NACOS_NAMESPACE:shop}
        group: DEFAULT_GROUP
      config:
        namespace: ${NACOS_NAMESPACE:shop}
        group: DEFAULT_GROUP
        file-extension: yaml
```

`optional:` 让 Nacos 不可用时仍能启动，便于本地调试；生产应去掉 `optional`，让配置缺失直接失败。

**Go（极简 REST 客户端）**

```go
// 注册
POST /nacos/v1/ns/instance
  serviceName=payment-service&ip=<POD_IP>&port=8080
  &namespaceId=shop&groupName=DEFAULT_GROUP&ephemeral=true

// 心跳，每 5 秒
PUT /nacos/v1/ns/instance/beat?serviceName=...&beat={"ip":"...","port":8080}

// 配置
GET /nacos/v1/cs/configs?dataId=payment-service.properties&group=DEFAULT_GROUP&tenant=shop
```

**Rust（reqwest）**

与 Go 相同的 OpenAPI，代码在 [`services/inventory-service/src/nacos.rs`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/services/inventory-service/src/nacos.rs)。注册与心跳在 `main` 里启动，配置在启动时读取，Nacos 不可用则退回环境变量。

### 验证注册

```bash
kubectl -n shop port-forward deploy/order-service 8080:8080
curl -s localhost:8080/api/debug/peers | jq
```

预期：

```json
{
  "discovery": "Nacos Discovery Client",
  "services": {
    "payment-service": [{"host": "10.244.1.37", "port": 8080}],
    "inventory-service": [{"host": "10.244.2.19", "port": 8080}]
  }
}
```

Nacos 控制台 `http://nacos.home.arpa/nacos` → 服务管理 → 服务列表，也能看到三个实例。

## 排错

**Pod 只有 1/1，没有 sidecar**

命名空间没有 `istio-injection=enabled`，或 Pod 在打标签之前就创建了。打标签后必须 `rollout restart`，注入不会作用于已存在的 Pod。

**`upstream connect error or disconnect/reset before headers`**

通常是 mTLS 不匹配：目标开了 STRICT，来源没有 sidecar。用 `istioctl x describe pod` 看认证状态。

**Rollout 改了权重但实际流量没变**

调用方没有经过 sidecar（例如从节点上直接 curl Pod IP），或 VirtualService 的 host 与调用地址不一致（`order-service` vs `order-service.shop.svc.cluster.local`）。

**Nacos 配置不生效**

Java 的 `spring.config.import` 少了 `nacos:` 前缀；Go/Rust 只读启动配置，改完必须重启 Pod。本文的 `/api/config` 可以直接看当前生效值。

**Nacos 一直 `waiting for mysql`**

`shop-mysql` Service 没就绪，或 NetworkPolicy 挡了 `nacos` → `data`。先 `kubectl -n data get svc shop-mysql`，再 `kubectl -n nacos exec nacos-0 -- nc -z shop-mysql.data.svc 3306`。

## 进阶挑战

1. 用 `RequestAuthentication` + `AuthorizationPolicy` 在网格内做 JWT 校验，边缘只做 TLS。
2. 把 Nacos 配置改成监听长轮询，实现不重启刷新（Java 的 `@RefreshScope`，Go/Rust 需要自己实现 watcher）。
3. 用 Istio 的 `DestinationRule` 给 payment 配 `connectionPool.http.idleTimeout`，观察连接复用对 P99 的影响。
4. 把 `web` 的 PERMISSIVE 改成「Higress → Istio Gateway」链路，验证全链路 STRICT。

## 小结

到这里，东西向的传输、授权、灰度和熔断都由 Istio 接管，Nacos 负责注册与配置，边界清晰。下一章处理它们依赖的数据：MySQL 怎么高可用、Redis 怎么选主、Kafka 怎么做 KRaft、Longhorn 怎么保证 Pod 重建后数据还在。
