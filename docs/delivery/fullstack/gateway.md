---
level: "L4 · 实战"
difficulty: "实战"
duration: "55 分钟"
prereq: "Ingress、TLS、MetalLB、Higress 基础"
---

# 入口网关：MetalLB + Higress 的南北向

> 集群里的 Service 是 ClusterIP，外部流量进不来。MetalLB 解决「谁给我一个外部 IP」，Higress 解决「进来以后怎么路由、怎么加密、怎么鉴权、怎么限流」。这一层做错，后面的 mTLS 和灰度全部失效——所以先要把「网关只按 Service 路由、不绕过网格」这条边界钉死。

## 你将学到

- MetalLB 的地址池、L2 广播与静态 IP 分配
- Higress 的最小安装、LoadBalancer 暴露与 Ingress 路由
- cert-manager 签发内网通配证书，以及 TLS Secret 的命名空间约束
- 限流、边缘灰度、后端 HTTPS 三类注解
- Key Auth 插件的配置字段与「为什么它不在 Ingress 里」
- 网关指标如何进 Prometheus，以及 4 个常见故障的定位命令

## 流量路径

```mermaid
%% title: 南北向：从 VIP 到 Pod
flowchart TB
  subgraph row1[" "]
    direction LR
    c(["客户端"]):::external --> vip["MetalLB VIP<br/>192.168.2.220"]:::frontend --> hg["Higress Gateway<br/>Envoy ×2"]:::security --> ing["Ingress<br/>shop.home.arpa"]:::backend
  end
  subgraph row2[" "]
    direction LR
    web["web Service<br/>ClusterIP"]:::backend --> side["order sidecar"]:::security --> ord["order Pod"]:::backend
  end
  row1 --> row2
```

> 图：MetalLB 只负责把 VIP 绑到某个节点；Higress 的 Envoy 才是真正的七层入口；进入 `shop` 之后由 Istio sidecar 接管。

## 安装 MetalLB

```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml
kubectl -n metallb-system wait --for=condition=Ready pod --all --timeout=180s
```

地址池在 [`platform/metallb/pool.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/platform/metallb/pool.yaml)：

```yaml
spec:
  addresses:
    - 192.168.2.220-192.168.2.230
  autoAssign: false
```

`autoAssign: false` 很关键：这个池只给显式申请的服务，避免别的 `type=LoadBalancer` 抢走 `.220`。

```bash
kubectl apply -f labs/delivery/fullstack/platform/metallb/pool.yaml
kubectl -n metallb-system get ipaddresspool,l2advertisement
```

## 安装 Higress

```bash
helm repo add higress.io https://higress.cn/helm-charts
helm repo update
```

```bash
helm upgrade --install higress higress.io/higress \
  -n higress-system --create-namespace \
  -f labs/delivery/fullstack/platform/higress/values.yaml \
  --wait --timeout 10m
```

关键 values：

```yaml [platform/higress/values.yaml]
higress-core:
  gateway:
    replicas: 2
    service:
      type: LoadBalancer
      loadBalancerIP: 192.168.2.220
      annotations:
        metallb.universe.tf/address-pool: shop-pool
        metallb.universe.tf/loadBalancerIPs: 192.168.2.220
```

验证：

```bash
kubectl -n higress-system get svc higress-gateway
```

```text
NAME              TYPE           CLUSTER-IP      EXTERNAL-IP      PORT(S)
higress-gateway   LoadBalancer   10.96.211.34    192.168.2.220    80:31234/TCP,443:31235/TCP
```

如果 `EXTERNAL-IP` 一直是 `<pending>`：

1. `kubectl -n metallb-system logs deploy/controller | tail`，看池是否被耗尽或地址冲突；
2. `kubectl get svc -A | grep LoadBalancer`，确认没有别的服务占了 `.220`；
3. 二层模式要求 VIP 与节点在同一网段，且交换机没有做 ARP 隔离。

## TLS：一张通配证书，每个命名空间一份

Ingress 的 `tls.secretName` **必须与 Ingress 同命名空间**。因此不能只在一个 namespace 里放证书。

```bash
kubectl apply -f labs/delivery/fullstack/platform/higress/tls.yaml
kubectl -n argocd get certificate
```

```text
NAME                 READY   SECRET           AGE
home-arpa-wildcard   True    home-arpa-tls    2m
```

`shop` 的证书在应用清单里单独创建（`base/41-certificate.yaml`），因为 `shop` 命名空间由 Argo CD 创建，平台阶段的 Certificate 会早于它。

自签证书浏览器会告警，这是预期的。生产用内部 CA 或 ACME DNS-01，把 `ClusterIssuer` 换掉即可。

## 路由：一个 host，一个后端

```yaml [gitops/shop-deploy/apps/shop/base/40-ingress.yaml]
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop
  namespace: shop
  annotations:
    higress.io/route-limit-rps: "50"
    higress.io/route-limit-burst-multiplier: "2"
    higress.io/force-ssl-redirect: "true"
spec:
  ingressClassName: higress
  tls:
    - hosts: ["shop.home.arpa"]
      secretName: home-arpa-tls
  rules:
    - host: shop.home.arpa
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: web
                port:
                  number: 8080
```

```bash
curl -I http://shop.home.arpa
```

预期 308 跳 HTTPS（`force-ssl-redirect`），跟随跳转后返回页面：

```bash
curl -kL https://shop.home.arpa/ | head -20
```

`/api` 不需要单独路由：`web` 是 Go 反向代理，浏览器访问同源 `/api`，再由 `web` 在网格内转发到 `order-service`。这保证了「灰度、重试、mTLS 都发生在网格内」，也避免 CORS。

## 限流

Higress 的 Ingress 注解直接支持单机限流：

| 注解 | 含义 |
| --- | --- |
| `higress.io/route-limit-rps` | 每秒请求数 |
| `higress.io/route-limit-burst-multiplier` | 突发倍率，默认 1 |
| `higress.io/route-limit-rpm` | 每分钟请求数（与 rps 二选一） |

压一下：

```bash
seq 1 200 | xargs -P 40 -I{} curl -s -o /dev/null -w '%{http_code}\n' \
  https://shop.home.arpa/api/orders?limit=1 -k | sort | uniq -c
```

预期出现 429：

```text
     37 200
    163 429
```

单机限流按每个 Envoy 副本计数，两个副本就是两倍阈值。要全局限流，用 Higress 控制台的「基于 Key 的集群限流」插件，后端接 Redis（集群里已有 `rfs-shop-redis`）。

## 鉴权：Key Auth 放在插件里

Higress 的认证插件不是 Ingress 注解，而是控制台里的插件配置。原因很实际：它需要维护消费者列表、密钥轮换和路由级授权，这些不适合塞进 Ingress 的 annotation。

启用步骤：

1. 打开 Higress 控制台：

```bash
kubectl -n higress-system port-forward svc/higress-console 8081:8080
```

2. 首次访问初始化管理员，然后进入「插件市场 → Key 认证 → 启用」。
3. 在插件配置里填入：

```yaml
global_auth: false
consumers:
  - credential: 2bda943c-ba2b-11ec-ba07-00163e1250b5
    name: web-client
keys:
  - apikey
  - x-api-key
```

4. 在 `shop` 路由的插件规则里只允许 `web-client`：

```yaml
allow:
  - web-client
```

验证：

```bash
# 不带 key：401
curl -k -s -o /dev/null -w '%{http_code}\n' https://shop.home.arpa/api/orders

# 带 key：200
curl -k -s -o /dev/null -w '%{http_code}\n' \
  'https://shop.home.arpa/api/orders?apikey=2bda943c-ba2b-11ec-ba07-00163e1250b5'
```

也可以在插件市场里换成 OIDC / JWT / HMAC。选型看调用方：浏览器用 OIDC，服务间用 JWT 或 HMAC，脚本/内部工具用 Key。

> 插件配置可以通过控制台导出成 `WasmPlugin` CR 纳入 GitOps，但字段随版本变化，本文不把导出的 YAML 当成稳定 API。生产做法：控制台配置一次 → 导出 → 提交到部署仓库 → 之后只走 Git。

## 边缘灰度

Higress 原生支持按权重/Header/Cookie 灰度，不需要 Istio：

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop-canary
  annotations:
    higress.io/canary: "true"
    higress.io/canary-weight: "10"
spec:
  ingressClassName: higress
  rules:
    - host: shop.home.arpa
      http:
        backend:
          service:
            name: web-canary
            port:
              number: 8080
```

完整示例在 [`platform/higress/edge-canary.example.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/platform/higress/edge-canary.example.yaml)。它和 [GitOps 章节](gitops) 的 Argo Rollouts 是两套机制：

| 位置 | 机制 | 控制粒度 |
| --- | --- | --- |
| 边缘（Higress） | `higress.io/canary-*` | 按请求比例/Header/Cookie |
| 网格内（Istio） | VirtualService 权重 + Rollout 分析 | 按服务间调用，带指标门禁 |

两套都保留是合理的：边缘灰度适合「新前端页面」，网格灰度适合「新订单逻辑」。不要试图用一套规则同时管两边。

## 网关可观测

Higress 的 Gateway Pod 默认带 Prometheus 注解：

```yaml
podAnnotations:
  prometheus.io/scrape: "true"
  prometheus.io/port: "15020"
  prometheus.io/path: "/stats/prometheus"
```

但 `prometheus.io/*` 注解只在旧版抓取配置里生效，kube-prometheus-stack 默认不读。加一个 PodMonitor：

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: higress-gateway
  namespace: higress-system
  labels:
    release: prometheus
spec:
  selector:
    matchLabels:
      app: higress-gateway
  podMetricsEndpoints:
    - port: "15020"
      path: /stats/prometheus
      interval: 30s
```

常用指标：

| 指标 | 用途 |
| --- | --- |
| `istio_requests_total{reporter="source"}` | 请求量、状态码、上游 |
| `istio_request_duration_milliseconds_bucket` | P50/P95/P99 |
| `envoy_cluster_upstream_rq_pending` | 后端排队 |
| `envoy_http_downstream_rq_xx` | 下游状态码分布 |

## 安全清单

- TLS 最低版本 1.2，生产禁用弱套件（Higress 参数里有 `sslProtocols`）。
- 管理面（Higress Console、Argo CD、Grafana、Harbor）不要暴露到公网；至少加 IP allowlist 或 OIDC。
- `force-ssl-redirect` 打开，HSTS 按需。
- 请求体大小：Harbor 推镜像需要放开，其他路由限制在 10MB 左右。
- 限流放在网关是「防雪崩」，不是「防攻击」；真正的 DDoS 清洗在云厂商或边界设备。

## 排错

**404，但 Service 有 Endpoints**

`ingressClassName` 不是 `higress`，或 host 大小写/结尾点不一致。看 Higress 的配置：

```bash
kubectl -n higress-system exec deploy/higress-gateway -- \
  curl -s localhost:15000/config_dump | grep -A5 shop.home.arpa | head -30
```

**502 / 503**

网关连不上后端。按顺序查 Service、Endpoints、Pod readiness、NetworkPolicy：

```bash
kubectl -n shop get svc web,endpoints web
kubectl -n shop get pod -l app=web
kubectl -n shop logs deploy/web --tail=50
```

如果 `web` 开了 sidecar 且是 STRICT mTLS，网关的明文会被拒绝。本文把 `web` 设为 PERMISSIVE 就是为了这个。

**413 Request Entity Too Large**

Harbor 推送被网关限制。给 Harbor 的 Ingress 放开 body size，或直接在 Harbor 的 `externalURL` 上走独立入口。

**429 太早出现**

`route-limit-rps` 是每副本计数，且 `burst-multiplier` 会把突发放大。先确认想要的语义是「每副本」还是「全局」。

## 进阶挑战

1. 用 `higress.io/canary-by-header` 做「内部员工先看新版」。
2. 把 Key Auth 换成 OIDC，接 Keycloak 或企业微信。
3. 给 Harbor 单独一个 VIP，避免镜像推送和业务流量互相影响。
4. 用 Higress 的 WAF 插件挡掉常见注入，观察误杀率。

## 小结

现在流量能从 VIP 进来，经过 TLS、限流、鉴权，落到 `web`。但 `web` 到 `order` 这一段还是明文，也没有重试和熔断。下一章把这部分交给 Istio，并把 Nacos 的注册与配置接进来。
