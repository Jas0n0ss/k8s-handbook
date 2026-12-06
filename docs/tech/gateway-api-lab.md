---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Traefik、Gateway API 概念"
---

# Gateway API（Traefik 实现）

::: info 本文清单
所有 YAML 与脚本位于 [`labs/network/gateway-api/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/gateway-api)，文末「本文清单文件」一节有完整内容。
:::

Gateway API 是 Ingress 的继任者：角色分离（平台管 Gateway，应用管 Route），原生支持权重、Header 匹配、请求改写，不再依赖各家私有注解。本目录用 Traefik 作为实现，和 [network/traefik](/platform/traefik) 的 IngressRoute 并存。

| 文件 | 说明 |
| --- | --- |
| `traefik-gateway-values.yaml` | 叠加到 Traefik values，开启 Gateway provider |
| `whoami-demo.yaml` | 两个版本的 whoami + HTTPRoute（路径、Header、权重、改写） |

先看一次请求怎么走：

```mermaid
%% title: HTTPRoute 的路由规则
flowchart TD
  client["客户端<br/>gw.home.arpa"]:::external
  gw["Gateway<br/>traefik-gateway"]:::frontend
  route["HTTPRoute whoami<br/>域名 · 路径"]:::backend
  hdr{"X-Canary: true？"}:::security
  svc1[["Service<br/>whoami-v1"]]:::messagebus
  svc2[["Service<br/>whoami-v2"]]:::messagebus
  v1["whoami-v1<br/>2 副本"]:::backend
  v2["whoami-v2<br/>1 副本"]:::backend

  client -->|"HTTP"| gw
  gw -->|"listener web"| route
  route -->|"/v1"| svc1
  route -->|"/v2"| svc2
  route -->|"默认"| hdr
  hdr -->|"命中"| svc2
  hdr -->|"未命中"| svc1
  svc1 -->|"转发"| v1
  svc2 -->|"转发"| v2
```

## IngressRoute 与 Gateway API 对照

| 需求 | Traefik IngressRoute | Gateway API |
| --- | --- | --- |
| 按域名/路径路由 | `match: Host() && PathPrefix()` | `hostnames` + `matches.path` |
| 权重灰度 | `TraefikService` weighted | `backendRefs[].weight` |
| Header 匹配 | `Header()` 规则 | `matches.headers` |
| 改写请求头 | `Middleware` headers | `filters: RequestHeaderModifier` |
| 可移植性 | 仅 Traefik | Traefik、Envoy Gateway、Cilium、Istio 等通用 |

## 安装

1. 安装 Gateway API CRD（版本与 Traefik 支持的版本一致）：

```bash
kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.7.0/standard-install.yaml
```

2. 升级 Traefik，开启 Gateway provider：

```bash
helm upgrade --install traefik traefik/traefik --version 43.1.0 -n traefik-system -f ../traefik/values.yaml -f traefik-gateway-values.yaml
```

```bash
kubectl get gatewayclass,gateway -A
```

`traefik-gateway` 的 `PROGRAMMED` 为 `True` 即可。

3. 部署示例：

```bash
kubectl apply -f whoami-demo.yaml
```

```bash
kubectl -n gateway-demo get httproute whoami -o jsonpath='{.status.parents[0].conditions[*].type}'
```

## 验证

把 `gw.home.arpa` 指向 Traefik 的 LoadBalancer IP 后：

```bash
curl -s http://gw.home.arpa/v1 | grep Name
```

```bash
curl -s -H 'X-Canary: true' http://gw.home.arpa/ | grep Name
```

```bash
for i in $(seq 1 20); do curl -s http://gw.home.arpa/ | grep Name; done | sort | uniq -c
```

最后一条大约 18:2 的比例分布在 v1 和 v2 上。

## 注意

- `HTTPRoute` 的 `parentRefs.namespace` 要写 Traefik 实际所在的命名空间。
- HTTPS 需要在 Gateway 上增加 `websecure` 监听并引用 TLS Secret，可配合 cert-manager 的 Gateway 支持自动签发。
- ingress-nginx 已退役，迁移时推荐直接迁到 Gateway API，见 [network/ingress-nginx](/platform/ingress-nginx-migration)。

官方文档：https://gateway-api.sigs.k8s.io · https://doc.traefik.io/traefik/routing/providers/kubernetes-gateway/

## 本文清单文件

以下文件位于仓库的 [`labs/network/gateway-api/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/gateway-api)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/network/gateway-api
```

::: details traefik-gateway-values.yaml

````yaml [traefik-gateway-values.yaml]
# 在 network/traefik/values.yaml 基础上叠加，开启 Gateway API：
#   helm upgrade --install traefik traefik/traefik --version 43.1.0 -n traefik-system \
#     -f ../traefik/values.yaml -f traefik-gateway-values.yaml
#
# Traefik v3.8 支持 Gateway API Standard v1.7.0，需先安装对应 CRD（见 README）。

providers:
  kubernetesGateway:
    enabled: true

# chart 会创建 GatewayClass "traefik" 和 Gateway "traefik-gateway"
gateway:
  enabled: true
  listeners:
    web:
      # 必须与 ports.web.port 一致（本仓库 Traefik values 中为 80）
      port: 80
      protocol: HTTP
      # 允许任意命名空间的 HTTPRoute 挂到这个 Gateway
      namespacePolicy:
        from: All

gatewayClass:
  enabled: true
````

:::

::: details whoami-demo.yaml

````yaml [whoami-demo.yaml]
# Gateway API 路由示例：路径路由、Header 路由、权重灰度、请求头改写。
# 访问域名 gw.home.arpa，挂载到 Traefik chart 创建的 Gateway "traefik-gateway"。
apiVersion: v1
kind: Namespace
metadata:
  name: gateway-demo
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: whoami-v1
  namespace: gateway-demo
spec:
  replicas: 2
  selector:
    matchLabels: {app: whoami, version: v1}
  template:
    metadata:
      labels: {app: whoami, version: v1}
    spec:
      containers:
        - name: whoami
          image: traefik/whoami:v1.11.0
          args: ["--name=whoami-v1"]
          ports:
            - containerPort: 80
          resources:
            requests: {cpu: 10m, memory: 16Mi}
            limits: {memory: 32Mi}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: whoami-v2
  namespace: gateway-demo
spec:
  replicas: 1
  selector:
    matchLabels: {app: whoami, version: v2}
  template:
    metadata:
      labels: {app: whoami, version: v2}
    spec:
      containers:
        - name: whoami
          image: traefik/whoami:v1.11.0
          args: ["--name=whoami-v2"]
          ports:
            - containerPort: 80
          resources:
            requests: {cpu: 10m, memory: 16Mi}
            limits: {memory: 32Mi}
---
apiVersion: v1
kind: Service
metadata:
  name: whoami-v1
  namespace: gateway-demo
spec:
  selector: {app: whoami, version: v1}
  ports:
    - port: 80
---
apiVersion: v1
kind: Service
metadata:
  name: whoami-v2
  namespace: gateway-demo
spec:
  selector: {app: whoami, version: v2}
  ports:
    - port: 80
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: whoami
  namespace: gateway-demo
spec:
  parentRefs:
    - name: traefik-gateway
      namespace: traefik-system   # Traefik 安装所在的命名空间
      sectionName: web
  hostnames:
    - gw.home.arpa
  rules:
    # 1. 固定路径到指定版本
    - matches:
        - path: {type: PathPrefix, value: /v1}
      backendRefs:
        - name: whoami-v1
          port: 80
    - matches:
        - path: {type: PathPrefix, value: /v2}
      backendRefs:
        - name: whoami-v2
          port: 80

    # 2. 带 X-Canary: true 的请求全部进 v2（内部测试用）
    - matches:
        - headers:
            - name: X-Canary
              value: "true"
      backendRefs:
        - name: whoami-v2
          port: 80

    # 3. 其余流量 90/10 灰度，并给请求加一个头方便后端识别
    - matches:
        - path: {type: PathPrefix, value: /}
      filters:
        - type: RequestHeaderModifier
          requestHeaderModifier:
            add:
              - name: X-Routed-By
                value: gateway-api
      backendRefs:
        - name: whoami-v1
          port: 80
          weight: 90
        - name: whoami-v2
          port: 80
          weight: 10
````

:::
