---
level: "L3 · 平台"
difficulty: "进阶"
duration: "45 分钟"
prereq: "Ingress、MetalLB、Gateway API 概念"
---

# ingress-nginx

::: info 本文清单
所有 YAML 与脚本位于 [`labs/network/ingress-nginx/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/ingress-nginx)，文末「本文清单文件」一节有完整内容。
:::

> **项目已退役**：Kubernetes SIG Network 于 2025 年 11 月宣布 ingress-nginx 退役，2026 年 3 月起不再发布版本和安全补丁，GitHub 仓库已归档。新集群请直接使用 [Traefik](/platform/traefik) 或 [Gateway API](/tech/gateway-api-lab)。本目录保留给仍在运行 ingress-nginx 的存量集群，以及迁移演练。

注意区分：这里说的是 Kubernetes 社区的 `kubernetes/ingress-nginx`，不是 F5 维护的 NGINX Ingress Controller（`nginx/kubernetes-ingress`），后者仍在维护。

| 文件 | 说明 |
| --- | --- |
| `values.yaml` | 最后版本的 Helm values，与 Traefik 并存（不抢默认 IngressClass，独立 LB IP） |
| `demo-ingress.yaml` | 带 rewrite 注解的经典 Ingress 示例 |

先看新旧入口的迁移路径：

```mermaid
%% title: ingress-nginx 迁移到 Gateway API
flowchart TD
  dns["DNS 记录<br/>nginx.home.arpa"]:::external
  old["ingress-nginx<br/>192.168.2.211"]:::frontend
  new["Traefik<br/>Gateway API"]:::frontend
  ing["Ingress<br/>rewrite 注解"]:::security
  conv["ingress2gateway<br/>转换资源"]:::backend
  gw["Gateway<br/>监听 80/443"]:::messagebus
  route["HTTPRoute<br/>路径与权重"]:::security
  svc["whoami Service"]:::backend

  dns -->|"切换前"| old
  dns -.->|"验证后"| new
  old -->|"承载"| ing
  ing -->|"导出"| conv
  conv -->|"生成"| gw
  new -->|"实现"| gw
  gw -->|"绑定"| route
  route -->|"转发"| svc
```

## 安装（仅限存量 / 演练）

```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx && helm repo update
```

```bash
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx --version 4.15.1 -n ingress-nginx --create-namespace -f values.yaml
```

```bash
kubectl apply -f demo-ingress.yaml
```

```bash
curl -s -H 'Host: nginx.home.arpa' http://192.168.2.211/api/hello | grep -E 'GET|Host'
```

后端收到的路径应为 `/hello`。

## 迁移到 Gateway API

1. 用官方工具把现有 Ingress 自动转换为 Gateway API 资源，再人工核对：

```bash
go install github.com/kubernetes-sigs/ingress2gateway@latest
```

```bash
ingress2gateway print --providers=ingress-nginx -A > gateway-resources.yaml
```

2. 常用注解对照：

| ingress-nginx 注解 | Gateway API 写法 |
| --- | --- |
| `rewrite-target` | `filters: URLRewrite`（`ReplacePrefixMatch`） |
| `canary` / `canary-weight` | `backendRefs[].weight` |
| `canary-by-header` | `matches.headers` |
| `ssl-redirect` | 单独一条 HTTP 规则，`filters: RequestRedirect`（`scheme: https`） |
| `configuration-snippet` | 无等价物，改用实现方自己的扩展（如 Traefik Middleware） |
| `proxy-body-size` | 实现方的全局配置或扩展策略 |

3. 新旧入口并行：两者各用一个 LoadBalancer IP，先把测试域名切到新入口，验证无误后逐个切换 DNS，最后卸载：

```bash
helm uninstall ingress-nginx -n ingress-nginx
```

## 参考

- 退役公告：https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/
- 历史文档：https://kubernetes.github.io/ingress-nginx/deploy/
- 实践文章：https://www.msfts.org/post/k8s-ingress-nginx-tutorial/
- ingress2gateway：https://github.com/kubernetes-sigs/ingress2gateway

## 本文清单文件

以下文件位于仓库的 [`labs/network/ingress-nginx/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/ingress-nginx)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/network/ingress-nginx
```

::: details demo-ingress.yaml

````yaml [demo-ingress.yaml]
# 经典 Ingress 示例：域名 + 路径 + 常用 nginx 注解。
# 迁移到 Gateway API 后的等价写法见 network/gateway-api/whoami-demo.yaml。
apiVersion: v1
kind: Namespace
metadata:
  name: nginx-demo
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: whoami
  namespace: nginx-demo
spec:
  replicas: 2
  selector:
    matchLabels: {app: whoami}
  template:
    metadata:
      labels: {app: whoami}
    spec:
      containers:
        - name: whoami
          image: traefik/whoami:v1.11.0
          ports:
            - containerPort: 80
          resources:
            requests: {cpu: 10m, memory: 16Mi}
            limits: {memory: 32Mi}
---
apiVersion: v1
kind: Service
metadata:
  name: whoami
  namespace: nginx-demo
spec:
  selector: {app: whoami}
  ports:
    - port: 80
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: whoami
  namespace: nginx-demo
  annotations:
    # /api/foo -> 后端收到 /foo
    nginx.ingress.kubernetes.io/rewrite-target: /$2
    nginx.ingress.kubernetes.io/use-regex: "true"
spec:
  ingressClassName: nginx
  rules:
    - host: nginx.home.arpa
      http:
        paths:
          - path: /api(/|$)(.*)
            pathType: ImplementationSpecific
            backend:
              service:
                name: whoami
                port:
                  number: 80
````

:::

::: details values.yaml

````yaml [values.yaml]
# ingress-nginx Helm values（chart: ingress-nginx/ingress-nginx 4.15.x，最后一个系列）
# 注意：项目已退役、GitHub 仓库已归档，不再有安全更新。仅用于维护存量集群或迁移演练。
# 安装：helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx --version 4.15.1 -n ingress-nginx --create-namespace -f values.yaml

controller:
  replicaCount: 1

  ingressClassResource:
    name: nginx
    enabled: true
    # 本仓库默认入口是 Traefik，nginx 不抢默认 IngressClass
    default: false

  service:
    type: LoadBalancer
    annotations:
      # 从 MetalLB 地址池（192.168.2.210-250）固定一个 IP，避免与 Traefik 冲突
      metallb.io/loadBalancerIPs: 192.168.2.211

  config:
    # 上传大文件（如 Harbor 推镜像）时需要放开
    proxy-body-size: "0"
    use-forwarded-headers: "true"

  # 关闭 snippet 注解：ingress-nginx 多个高危 CVE 都与注解注入配置有关
  allowSnippetAnnotations: false

  metrics:
    enabled: true

  resources:
    requests:
      cpu: 100m
      memory: 128Mi
    limits:
      memory: 512Mi
````

:::
