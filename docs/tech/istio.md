---
level: "L4 · 技术栈"
difficulty: "进阶到实战"
duration: "120 分钟"
prereq: "Kubernetes、Service、Gateway API、kubectl"
---

# Istio：流量、身份与可观测性

> Istio 不是「给 Pod 多加一个容器」这么简单。它把服务间的流量、身份、策略和遥测从应用代码里抽出来，交给控制面统一下发、数据面统一执行。这一章从 istiod、Envoy、xDS 讲到 Gateway、VirtualService、mTLS、AuthorizationPolicy，并用一套可复现的实验把「灰度、故障、超时、加密、鉴权、观测」串起来。

::: info 本文清单
所有 YAML 与脚本位于 [`labs/service-mesh/istio/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/service-mesh/istio)，文末「本文清单文件」一节列出完整文件。
:::

## 你将学到

- Istio 的控制面、数据面、xDS、sidecar 注入与流量拦截原理
- `Gateway`、`VirtualService`、`DestinationRule` 三者的职责边界
- 权重灰度、Header 匹配、故障注入、超时与重试的 YAML 写法
- SPIFFE 身份、STRICT mTLS、`PeerAuthentication`、`RequestAuthentication`、`AuthorizationPolicy`
- 用 `Telemetry`、Prometheus、Kiali、Jaeger 观察网格
- Ambient 模式与 sidecar 模式的差异
- 一套从安装到清理的完整动手实验

## 为什么需要 Istio

微服务拆开之后，超时、重试、熔断、灰度、mTLS、指标、链路追踪这些事，如果每个服务自己实现，会出现三个问题：

1. **语义不一致**：Go 的 SDK 和 Java 的 SDK 对「重试几次」「超时算不算重试」定义不同。
2. **无法证明**：安全团队要求「集群内所有东西向流量必须加密」，但应用代码无法统一证明。
3. **发布耦合**：改一次重试策略，要几十个服务重新发版。

Istio 的做法是：把这些能力放进每个 Pod 的 Envoy sidecar（或节点上的 ztunnel），由 istiod 统一下发配置和证书。应用仍然收到普通 HTTP/TCP 请求，但流量在进出 Pod 时被代理接管。

| 能力 | 应用自己做 | Istio 做 | 代价 |
| --- | --- | --- | --- |
| mTLS | 引库、管证书、轮换 | istiod 签发短期证书，代理间 TLS | 只保护代理到代理，进程内仍是明文 |
| 重试 / 超时 | SDK 各自实现 | `VirtualService` 声明 | 重试会放大故障，非幂等接口要关 |
| 灰度 | 发布系统改权重 | `DestinationRule` + `VirtualService` | 依赖版本标签，L4 连接会粘住 |
| 可观测性 | 埋点、上报 | Envoy 自动产出指标、日志、trace | 指标基数和采样成本要规划 |
| 授权 | 应用内 RBAC | `AuthorizationPolicy` 按身份放行 | 不替代应用鉴权，也不是多租户隔离 |

不是所有集群都需要 Istio。服务少、语言栈统一、已有成熟 SDK 时，收益可能抵不过运维成本；当「证明东西向流量全部加密」成为合规要求，或需要按版本精细切流时，Istio 才真正划算。

## 架构：控制面与数据面

```mermaid
%% title: Istio 控制面与数据面
flowchart TB
  istiod["istiod<br/>xDS · CA · 配置"]:::cloud

  subgraph data["数据面"]
    direction LR
    appA["app A"]:::frontend --> envoyA["Envoy A"]:::messagebus
    envoyA ==>|"mTLS"| envoyB["Envoy B"]:::messagebus
    envoyB --> appB["app B"]:::backend
  end

  istiod -.->|"xDS / 证书"| data
```

> 图：业务流量不经过 istiod。控制面只发配置和证书；istiod 挂掉时既有连接继续工作，但新配置不再生效。

### istiod 做了什么

istiod 把 Istio 早期几个组件合并成一个进程：

- **Pilot**：把 `Gateway`、`VirtualService`、`DestinationRule` 翻译成 xDS，推给 Envoy。
- **Citadel**：给每个工作负载签发 SPIFFE 证书，轮换周期默认 24 小时。
- **Galley**：配置校验与转换（现在多数逻辑已并入 Pilot）。

xDS 是一组发现协议：

| 协议 | 内容 | Envoy 里的对象 |
| --- | --- | --- |
| LDS | Listener | 监听地址、端口、过滤器链 |
| RDS | Route | 域名/路径匹配、权重、重试、超时 |
| CDS | Cluster | 上游服务、负载均衡、TLS |
| EDS | Endpoint | 具体的 Pod IP:port |
| SDS | Secret | 证书、私钥、根证书 |

### Sidecar 注入与流量拦截

开启命名空间注入后，Kubernetes 的 `MutatingWebhookConfiguration` 会在 Pod 创建时调用 `istio-sidecar-injector`，往 Pod 里加两个容器：

- `istio-init`：一个特权 init container，写 iptables 规则，把入站/出站流量重定向到 Envoy。
- `istio-proxy`：Envoy 本体，监听 15001（出站）、15006（入站）、15090（指标）等端口。

```bash
kubectl get mutatingwebhookconfiguration | grep istio
kubectl -n istio-lab get pod -o jsonpath='{.items[0].spec.initContainers[*].name}'
kubectl -n istio-lab get pod -o jsonpath='{.items[0].spec.containers[*].name}'
```

如果 Pod 只有 `1/1`，通常是命名空间标签在 Pod 创建之后才加；`kubectl rollout restart` 重建即可。Job/CronJob 要特别注意：sidecar 不会随主容器退出，短任务要么关闭注入，要么启用原生 sidecar。

### 一次请求经过哪些 Envoy

以 Pod A 调用 Pod B 为例：

<StepRows
  title="一次网格请求的六步"
  :steps="[
    'A 应用发起请求|frontend',
    'A 的 iptables<br/>重定向到 Envoy|messagebus',
    'A Envoy 出站<br/>选集群 / 重试|messagebus',
    'B Envoy 入站<br/>鉴权 / 路由|security',
    'B 应用处理|backend',
    '响应沿原路返回|cloud',
  ]"
  :per-row="3"
/>

- 出站方向：应用以为自己在连 `echo:80`，实际被 iptables 劫持到 `127.0.0.1:15001`，Envoy 根据 Listener/Route/Cluster 选上游。
- 入站方向：流量先到 `15006`，Envoy 做完 mTLS 终止、鉴权、路由后再转发给应用的端口。
- 因此「调用方的 sidecar」决定重试、超时、权重；「被调方的 sidecar」决定入站 mTLS 和授权。排障时不要只看服务端。

## 安装与注入

### 安装方式

实验用 `demo` profile，包含 istiod、ingressgateway、egressgateway；生产通常用 `default` 或 `minimal`，再用 revision 做控制面灰度升级。

```bash
istioctl x precheck
istioctl install --set profile=demo -y
kubectl -n istio-system rollout status deploy/istiod --timeout=5m
kubectl -n istio-system get pod
```

生产建议：

- 固定 `istioctl` 版本与集群的 Istio 版本一致，升级前跑 `istioctl x precheck`。
- 用 `IstioOperator` 或 Helm values 固化网关、资源、`meshConfig`，不要依赖命令行 `--set`。
- 多集群/多租户用 revision：`istioctl install --set revision=1-24-0`，再给命名空间打 `istio.io/rev=1-24-0`。

### 命名空间与注入

```bash
kubectl apply -f labs/service-mesh/istio/namespace.yaml
kubectl label namespace istio-lab istio-injection=enabled --overwrite
kubectl apply -f labs/service-mesh/istio/echo.yaml
kubectl -n istio-lab get pod -L version
```

期望每个 Pod 都是 `2/2`：

```console
NAME                       READY   STATUS    AGE   VERSION
echo-v1-6c9d7f8b5-2xj9p    2/2     Running   1m    v1
echo-v1-6c9d7f8b5-9k4tq    2/2     Running   1m    v1
echo-v2-5b8f6d9c4-h7m2s    2/2     Running   1m    v2
```

`echo` 用 `hashicorp/http-echo`，v1/v2 分别返回 `v1`、`v2`，方便观察权重和故障。

## 流量管理

### 三个对象的边界

```mermaid
%% title: 入口与路由
flowchart TB
  client["客户端"]:::external --> gw["Gateway<br/>监听 80/443"]:::frontend
  gw --> vs["VirtualService<br/>host · match · route"]:::security
  vs -->|"90%"| v1["v1 subset"]:::backend
  vs -->|"10%"| v2["v2 subset"]:::backend
```

> `DestinationRule` 负责把 `version=v1/v2` 标签定义成 subset，不参与这张路由图；它的 YAML 见下文。

- **Gateway**：只负责「在哪个入口、哪个端口、哪些 host 上监听」，相当于入口的 listener。
- **VirtualService**：负责「host 匹配后怎么路由」——按路径、Header、权重、故障、重试、超时。
- **DestinationRule**：负责「路由到的后端长什么样」——subset、负载均衡、连接池、TLS 发起、熔断。

一个常见错误是把权重写在 `DestinationRule` 里。权重属于路由，必须在 `VirtualService`；`DestinationRule` 只定义 subset 的标签选择器。

### 暴露入口

```yaml [gateway.yaml]
apiVersion: networking.istio.io/v1
kind: Gateway
metadata:
  name: lab-gateway
  namespace: istio-lab
spec:
  selector:
    istio: ingressgateway
  servers:
    - port:
        number: 80
        name: http
        protocol: HTTP
      hosts:
        - echo.example.com
---
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: echo
  namespace: istio-lab
spec:
  hosts:
    - echo.example.com
  gateways:
    - lab-gateway
  http:
    - route:
        - destination:
            host: echo
            port:
              number: 80
```

```bash
kubectl apply -f labs/service-mesh/istio/gateway.yaml
INGRESS_HOST=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
INGRESS_PORT=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.spec.ports[?(@.name=="http2")].port}')
curl -sS -H 'Host: echo.example.com' "http://${INGRESS_HOST}:${INGRESS_PORT}/"
```

如果没有 LoadBalancer IP，用 port-forward：

```bash
kubectl -n istio-system port-forward svc/istio-ingressgateway 8080:80
curl -sS -H 'Host: echo.example.com' http://127.0.0.1:8080/
```

### 90/10 权重灰度

```yaml [traffic-split.yaml]
apiVersion: networking.istio.io/v1
kind: DestinationRule
metadata:
  name: echo
  namespace: istio-lab
spec:
  host: echo
  subsets:
    - name: v1
      labels:
        version: v1
    - name: v2
      labels:
        version: v2
---
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: echo
  namespace: istio-lab
spec:
  hosts:
    - echo
    - echo.example.com
  gateways:
    - lab-gateway
    - mesh
  http:
    - route:
        - destination:
            host: echo
            subset: v1
          weight: 90
        - destination:
            host: echo
            subset: v2
          weight: 10
```

`mesh` 是 Istio 的保留 Gateway 名，表示「网格内部 sidecar」。`hosts` 同时写 `echo` 和 `echo.example.com`，这样从 `curl-client` 直接访问 `http://echo/` 也会走权重。

```bash
kubectl apply -f labs/service-mesh/istio/traffic-split.yaml
for i in $(seq 1 20); do
  kubectl -n istio-lab exec curl-client -- curl -s http://echo/
done | sort | uniq -c
```

理想结果接近 `18 v1`、`2 v2`。偏差大时先看调用方代理：

```bash
istioctl proxy-config route deploy/curl-client -n istio-lab
istioctl proxy-config cluster deploy/curl-client -n istio-lab
```

### 故障注入

```yaml [fault-injection.yaml]
apiVersion: networking.istio.io/v1
kind: VirtualService
metadata:
  name: echo
  namespace: istio-lab
spec:
  hosts:
    - echo
    - echo.example.com
  gateways:
    - lab-gateway
    - mesh
  http:
    - fault:
        abort:
          percentage:
            value: 50.0
          httpStatus: 503
      route:
        - destination:
            host: echo
            port:
              number: 80
```

```bash
kubectl apply -f labs/service-mesh/istio/fault-injection.yaml
for i in $(seq 1 10); do
  kubectl -n istio-lab exec curl-client -- curl -s -o /dev/null -w '%{http_code}\n' http://echo/
done | sort | uniq -c
```

应看到约一半 `200`、一半 `503`。故障注入是在**调用方**的 Envoy 上执行的，删掉规则后立即恢复：

```bash
kubectl apply -f labs/service-mesh/istio/traffic-split.yaml
```

### 超时与重试

`httpbin` 的 `/delay/3` 会睡 3 秒，用 1 秒超时可以直接看到 504：

```bash
kubectl apply -f labs/service-mesh/istio/httpbin.yaml
kubectl apply -f labs/service-mesh/istio/retry-timeout.yaml
kubectl -n istio-lab exec curl-client -- curl -s -o /dev/null -w '%{http_code} %{time_total}\n' http://httpbin/delay/3
```

期望 `504 1.0xx`。几个原则：

- `timeout` 是整条路由的总预算；`perTryTimeout` 是每次尝试的预算，必须小于总 `timeout`。
- `retryOn` 只对幂等请求开启；POST 默认不重试，除非业务能接受重复。
- 重试会放大故障：下游已经过载时，`attempts: 3` 等于把流量乘 3。
- 熔断在 `DestinationRule` 的 `connectionPool` / `outlierDetection`，和重试不是一回事。

### 镜像与 Header 匹配

除了权重，`VirtualService` 还能按 Header、Cookie、Query 匹配：

```yaml
http:
  - match:
      - headers:
          x-canary:
            exact: "true"
    route:
      - destination:
          host: echo
          subset: v2
  - route:
      - destination:
          host: echo
          subset: v1
```

这样测试同学带 `x-canary: true` 就能固定打到 v2，普通用户仍然走 v1。规则是**顺序匹配**，第一条命中后就不再往下走。

## 身份与安全

### SPIFFE、SDS 与 mTLS

Istio 的身份是 SPIFFE 格式：

```text
spiffe://cluster.local/ns/<namespace>/sa/<service-account>
```

istiod 给每个 ServiceAccount 签发证书，sidecar 通过 SDS 取用并自动轮换。两个代理之间的 TLS 是双向的：双方都校验对方的 SPIFFE 身份，而不是只看 IP。

### PeerAuthentication

`PeerAuthentication` 只回答一个问题：**连接是否必须用 mTLS**。

```yaml [peer-authn.yaml]
apiVersion: security.istio.io/v1
kind: PeerAuthentication
metadata:
  name: default
  namespace: istio-lab
spec:
  mtls:
    mode: STRICT
```

模式：

| 模式 | 行为 | 用途 |
| --- | --- | --- |
| `PERMISSIVE` | 同时接受明文和 mTLS | 迁移期 |
| `STRICT` | 只接受 mTLS | 生产目标 |
| `DISABLE` | 只接受明文 | 调试/特殊端口 |

迁移时先 `PERMISSIVE`，用 `istioctl analyze` 和 `proxy-config` 确认所有调用方都有 sidecar，再切 `STRICT`。切之前要确认入口网关：网关不在网格内，STRICT 会让「网关 → 服务」的明文连接失败，需要网关侧 TLS 发起或端口级例外。

### RequestAuthentication 与 AuthorizationPolicy

`PeerAuthentication` 解决「链路加密」，`RequestAuthentication` 解决「JWT 是否有效」，`AuthorizationPolicy` 解决「这个身份能做什么」。

```yaml
apiVersion: security.istio.io/v1
kind: RequestAuthentication
metadata:
  name: jwt
  namespace: istio-lab
spec:
  jwtRules:
    - issuer: "https://example.com"
      jwksUri: "https://example.com/.well-known/jwks.json"
---
apiVersion: security.istio.io/v1
kind: AuthorizationPolicy
metadata:
  name: allow-curl-client
  namespace: istio-lab
spec:
  selector:
    matchLabels:
      app: echo
  action: ALLOW
  rules:
    - from:
        - source:
            principals:
              - cluster.local/ns/istio-lab/sa/curl-client
      to:
        - operation:
            methods: ["GET"]
```

- `ALLOW` 策略一旦出现，未被任何规则匹配的请求默认拒绝。
- `DENY` 的优先级高于 `ALLOW`；排查 403 时先看有没有遗留 `DENY`。
- `RequestAuthentication` 只校验 JWT 的签名和 issuer；要「没有 JWT 就拒绝」还得配 `AuthorizationPolicy` 的 `requestPrincipals`。
- mTLS 不等于授权：有合法证书的工作负载仍然能调用你，除非策略明确放行。

## 可观测性

Envoy 默认就产出：

- **指标**：`istio_requests_total`、`istio_request_duration_milliseconds`、`istio_tcp_connections_opened_total` 等，带 `source_workload`、`destination_workload`、`response_code` 等标签。
- **访问日志**：默认关闭或输出到 stdout；可以用 `Telemetry` 打开。
- **trace**：需要应用传播 `traceparent`/`b3` Header，Envoy 才能把 span 串起来。

```yaml [telemetry.yaml]
apiVersion: telemetry.istio.io/v1
kind: Telemetry
metadata:
  name: lab-default
  namespace: istio-lab
spec:
  metrics:
    - providers:
        - name: prometheus
  accessLogging:
    - providers:
        - name: envoy
```

```bash
kubectl apply -f labs/service-mesh/istio/telemetry.yaml
kubectl -n istio-lab logs deploy/echo-v1 -c istio-proxy --tail=5
istioctl dashboard kiali
istioctl dashboard prometheus
istioctl dashboard jaeger
```

`demo` profile 不自带 Kiali/Prometheus/Jaeger 的完整 addon；需要先安装对应 addon（见 Istio release 的 `samples/addons`）。生产更推荐自己用 kube-prometheus-stack、Loki、Tempo/Jaeger 接管，而不是把 addon 当生产组件。

## Ambient 模式

Sidecar 模式每个 Pod 都有 Envoy；Ambient 把 L4 收到节点级的 ztunnel，需要 L7 时再给命名空间/服务挂 waypoint。

- ztunnel 负责 mTLS、L4 授权、HBONE 隧道，不注入 Pod、不重启工作负载。
- waypoint 是按命名空间/服务部署的 Envoy，负责 L7 路由、重试、JWT、授权。
- 适合大集群、只想先拿 mTLS 的场景；L7 能力需要显式部署 waypoint，排障路径更长。

```bash
# 具体命令随 Istio 版本略有差异，先确认 istioctl 版本
istioctl install --set profile=ambient -y
kubectl label namespace istio-lab istio.io/dataplane-mode=ambient --overwrite
kubectl get pods -n istio-system
istioctl ztunnel-config workload
```

## 动手实验

完整文件在 [`labs/service-mesh/istio/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/service-mesh/istio)。

### 前置条件

- Kubernetes 1.27+，有 `LoadBalancer` 或允许 `port-forward`
- `istioctl` 与集群版本匹配
- 能拉取 `hashicorp/http-echo`、`mccutchen/go-httpbin`、`curlimages/curl`

### 步骤 1 · 安装并启用注入

```bash
cd k8s-handbook/labs/service-mesh/istio
./install.sh
kubectl -n istio-lab get pod -L version
istioctl proxy-status
```

`install.sh` 会安装 `demo` profile、创建 `istio-lab`、部署 echo v1/v2 和 Gateway。看到 `2/2` 和 `SYNCED` 再继续。

### 步骤 2 · 从入口访问

```bash
INGRESS_HOST=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.status.loadBalancer.ingress[0].ip}')
INGRESS_PORT=$(kubectl -n istio-system get svc istio-ingressgateway -o jsonpath='{.spec.ports[?(@.name=="http2")].port}')
curl -sS -H 'Host: echo.example.com' "http://${INGRESS_HOST}:${INGRESS_PORT}/"
```

返回 `v1` 或 `v2`。没有 ExternalIP 时用 `kubectl port-forward`，命令见 `verify.sh`。

### 步骤 3 · 90/10 灰度

```bash
kubectl apply -f traffic-split.yaml
for i in $(seq 1 20); do
  kubectl -n istio-lab exec curl-client -- curl -s http://echo/
done | sort | uniq -c
```

期望约 `18 v1`、`2 v2`。再试 Header 固定：

```bash
kubectl -n istio-lab exec curl-client -- curl -s -H 'x-canary: true' http://echo/
```

### 步骤 4 · 故障注入

```bash
kubectl apply -f fault-injection.yaml
for i in $(seq 1 10); do
  kubectl -n istio-lab exec curl-client -- curl -s -o /dev/null -w '%{http_code}\n' http://echo/
done | sort | uniq -c
kubectl apply -f traffic-split.yaml
```

应看到约一半 `503`；恢复规则后回到 200。

### 步骤 5 · 超时

```bash
kubectl apply -f httpbin.yaml
kubectl apply -f retry-timeout.yaml
kubectl -n istio-lab exec curl-client -- curl -s -o /dev/null -w '%{http_code} %{time_total}\n' http://httpbin/delay/3
```

期望 `504`，耗时约 1 秒。把 `timeout` 改成 `5s` 再试，应返回 200，但耗时约 3 秒。

### 步骤 6 · 观测

```bash
kubectl apply -f telemetry.yaml
kubectl -n istio-lab logs deploy/echo-v1 -c istio-proxy --tail=10

# 可选：安装与 Istio 版本一致的 addon（release-1.24 换成你的 minor）
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.24/samples/addons
istioctl dashboard kiali
```

Kiali 里看 `istio-lab` 的拓扑、请求量、错误率和 mTLS 状态；Prometheus 查 `istio_requests_total`。先确认指标和日志正常，再上 STRICT，否则后续很难判断是策略问题还是遥测问题。

### 步骤 7 · STRICT mTLS

```bash
kubectl apply -f peer-authn.yaml
kubectl run plain --image=curlimages/curl:8.10.1 --restart=Never --command -- sleep 3600
kubectl wait --for=condition=Ready pod/plain --timeout=60s
kubectl exec plain -- curl -sS -m 3 http://echo.istio-lab.svc.cluster.local/
kubectl -n istio-lab exec curl-client -- curl -sS http://echo/
```

第一条应失败（`Connection reset by peer`），第二条成功。再检查证书：

```bash
istioctl proxy-config secret deploy/echo-v1 -n istio-lab
istioctl proxy-status
```

### 步骤 8 · AuthorizationPolicy

```bash
kubectl apply -f authz.yaml
kubectl -n istio-lab exec curl-client -- curl -s -o /dev/null -w '%{http_code}\n' http://echo/
kubectl -n istio-lab exec intruder -- curl -s -o /dev/null -w '%{http_code}\n' http://echo/
```

`curl-client` 应为 200，`intruder` 应为 403。`intruder` 和 `curl-client` 都有 sidecar，但 ServiceAccount 不同，授权按 SPIFFE 身份判断。

::: warning 网关与 STRICT
开启 STRICT 或只允许 `curl-client` 后，从 `istio-ingressgateway` 进来的请求不再被允许。生产上要么让网关做 TLS 发起并加入信任域，要么为入口端口配置端口级 mTLS/单独的策略；实验里先用 `curl-client` 验证东西向。
:::

### 步骤 9 · 清理

```bash
./cleanup.sh          # 只删实验命名空间
./cleanup.sh --all    # 连 Istio 一起卸载
```

## 验证清单

- [ ] `kubectl -n istio-lab get pod` 全部 `2/2`
- [ ] `istioctl proxy-status` 全部 `SYNCED`
- [ ] 入口 `curl` 返回 `v1` / `v2`
- [ ] 20 次请求约 18/2 分流
- [ ] 故障注入约一半 503，删除后恢复
- [ ] `/delay/3` 在 1s 超时下返回 504
- [ ] Kiali/Prometheus 能看到 `istio_requests_total`
- [ ] STRICT 后非注入 Pod 访问失败，`curl-client` 成功
- [ ] `AuthorizationPolicy` 下 `curl-client` 200、`intruder` 403

## 常见问题与排错

| 现象 | 可能原因 | 处理 |
| --- | --- | --- |
| Pod 只有 `1/1` | 命名空间没打注入标签，或标签在 Pod 创建后才加 | 检查 `kubectl get ns istio-lab --show-labels`，重建 Pod |
| 入口 503 `no healthy upstream` | 端口没命名，或 targetPort 不匹配 | 端口名用 `http`，查 EndpointSlice |
| STRICT 后探针失败 | kubelet 探针不走 sidecar，或授权拦截 | 用 `rewriteAppHTTPProbe`，把探针路径加入策略 |
| 权重不生效 | 改的是服务端规则；调用方没收到；L4 连接复用 | 查调用方 `proxy-config route`；gRPC 改 Header/短连接 |
| 403 但不知道谁拒的 | `DENY` 优先，或 `ALLOW` 未匹配 | `istioctl x describe pod`，看 AuthorizationPolicy 命中 |
| 证书 `VALID` 为 false | 时钟偏差、CA 不匹配、SDS 未同步 | 查 `proxy-config secret`、istiod 日志、节点时间 |
| `istioctl dashboard` 打不开 | demo profile 没装对应 addon | 安装 `samples/addons` 或用自己的 Prometheus/Grafana |
| 网关访问在 STRICT 后失败 | 网关不在网格内，明文被拒 | 网关 TLS 发起、端口级例外或独立策略 |

## 进阶挑战

1. 用 `VirtualService` 的 `mirror` 把 10% 流量镜像到 v2，观察 v2 的日志但不影响响应。
2. 用 `RequestAuthentication` + `AuthorizationPolicy` 实现「JWT 中 `groups` 含 `ops` 才允许 DELETE」。
3. 把 90/10 灰度改成按 Header + 权重组合，并验证规则顺序。
4. 用 `ServiceEntry` + `DestinationRule` 为外部 `httpbin.org` 做 TLS 发起。
5. 用 `istioctl analyze` 对一个真实命名空间做迁移前检查，列出所有没有 sidecar 的调用方。
6. 在 Ambient 模式重做实验 1–3，比较 ztunnel/waypoint 与 sidecar 的差异。

## 小结

- Istio 的控制面只做三件事：下发 xDS、签发身份、推送配置；业务流量不经过 istiod。
- sidecar 注入靠 mutating webhook + init container + iptables，出站/入站分别劫持到 Envoy。
- `Gateway` 管入口，`VirtualService` 管路由/权重/故障/超时，`DestinationRule` 管 subset/连接池/TLS。
- mTLS 由 `PeerAuthentication` 强制，JWT 由 `RequestAuthentication` 校验，授权由 `AuthorizationPolicy` 表达。
- 重试、超时、熔断都在调用方代理执行；排障顺序是状态 → 配置 → 证书 → 路由。
- Ambient 用节点级 ztunnel + 按需 waypoint，换掉每 Pod sidecar 的开销，但 L7 覆盖要显式部署。

## 延伸阅读

- [Service Mesh：Istio、Linkerd 与 Cilium Mesh](service-mesh)：选型与三种数据面形态。
- [服务网格与 Nacos](../delivery/fullstack/mesh)：Istio 与注册中心/配置中心的边界。
- [Gateway API](gateway-api)：Ingress 之后的标准入口。
- [可观测性](observability)：Prometheus、Loki、Tempo/Jaeger 的落地。

## 本文清单文件

以下文件位于仓库的 [`labs/service-mesh/istio/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/service-mesh/istio)，克隆后可直接使用：

```bash
cd k8s-handbook/labs/service-mesh/istio
```

| 文件 | 说明 |
| --- | --- |
| `namespace.yaml` | 创建 `istio-lab` 并开启注入 |
| `echo.yaml` | echo v1/v2 + Service |
| `gateway.yaml` | Gateway + 初始 VirtualService |
| `traffic-split.yaml` | DestinationRule subset + 90/10 权重 |
| `fault-injection.yaml` | 50% 503 故障注入 |
| `httpbin.yaml` | 超时实验用 httpbin |
| `retry-timeout.yaml` | 1s 超时 + 重试 |
| `peer-authn.yaml` | 命名空间 STRICT mTLS |
| `clients.yaml` | curl-client / intruder 两个身份 |
| `authz.yaml` | 只允许 curl-client |
| `telemetry.yaml` | 指标 + 访问日志 |
| `service-entry.yaml` | 外部域名 ServiceEntry 示例 |
| `install.sh` | 安装 + 部署实验 |
| `verify.sh` | 检查 Pod/proxy/入口 |
| `cleanup.sh` | 清理实验（可选卸载 Istio） |
