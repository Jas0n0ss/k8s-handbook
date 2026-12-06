---
level: "L3 · 平台"
difficulty: "进阶"
duration: "120 分钟"
prereq: "MetalLB、Service 与 Ingress、cert-manager"
---

# Traefik

::: info 本文清单
所有 YAML 与脚本位于 [`labs/network/traefik/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/traefik)，文末「本文清单文件」一节有完整内容。
:::

本仓库的默认入口网关。两套 values：

| 文件 | 场景 |
| --- | --- |
| `values.yaml` | 内网 HTTP：只开 CRD provider（IngressRoute），Dashboard 走 `traefik.home.arpa` + BasicAuth |
| `tls-values.yml` | HTTPS：开启 Ingress provider，cert-manager 自动签发证书，HTTP-01 质询 |
| `setup-traefik.sh` | 一键安装 `values.yaml` 版本并写入 hosts |
| `apps-path.yml` | 按路径路由到 v1/v2/v3（标准 Ingress，需要 Ingress provider） |
| `apps-weighted.yml` | 50/30/20 权重灰度（TraefikService + IngressRoute） |
| `whoami.yml` | 最小 Ingress 测试（values 已启用 Ingress provider 与默认 IngressClass `traefik`） |
| `issuer.yaml` | Let's Encrypt ClusterIssuer |
| `pv.yml` | 可选：给 Traefik 持久化 ACME 数据的静态 PV/PVC |

两份 values 均适配 Traefik chart v41 及以上（`service.spec.type`、`log`、`accessLog` 的新写法）。

先看入口与路由链路：

```mermaid
%% title: Traefik 入口的路由链路
flowchart TD
  client["浏览器"]:::external
  vip["MetalLB VIP<br/>192.168.2.210"]:::messagebus
  traefik["Traefik<br/>入口控制器"]:::frontend
  ingress["IngressRoute<br/>路由规则"]:::security
  auth["BasicAuth<br/>Dashboard 鉴权"]:::security
  svc["whoami Service"]:::backend
  pods["后端 Pod<br/>v1 / v2 / v3"]:::backend
  cm["cert-manager<br/>签发证书"]:::cloud

  client -->|"HTTP/HTTPS"| vip
  vip -->|"转发"| traefik
  traefik -->|"匹配"| ingress
  ingress -->|"附加"| auth
  ingress -->|"权重转发"| svc
  svc -->|"分发"| pods
  cm -->|"签发"| traefik
```

## 安装（HTTP，内网）

```bash
helm repo add traefik https://traefik.github.io/charts && helm repo update
```

```bash
helm upgrade --install traefik traefik/traefik --version 43.1.0 -n traefik-system --create-namespace -f values.yaml
```

```bash
kubectl -n traefik-system get pods,svc
```

把 `EXTERNAL-IP`（MetalLB 分配，例如 `192.168.2.210`）写进 hosts 后验证：

```bash
echo "192.168.2.210 traefik.home.arpa" | sudo tee -a /etc/hosts
```

```bash
curl -u admin -I http://traefik.home.arpa/dashboard/
```

未带账号密码时应返回 `401`，说明 BasicAuth 已生效。

## 路由示例

```bash
kubectl create namespace demo
```

```bash
kubectl apply -f apps-weighted.yml
```

```bash
for i in $(seq 1 20); do curl -s http://192.168.2.210/; done | sort | uniq -c
```

按 50/30/20 的比例看到 v1/v2/v3。`apps-path.yml` 和 `whoami.yml` 使用标准 Ingress，需要先切换到 `tls-values.yml` 或在 `values.yaml` 中开启 `providers.kubernetesIngress`。

更标准的写法见 [Gateway API](/tech/gateway-api-lab)。

## 安装（HTTPS + cert-manager）

1. 安装 cert-manager：

```bash
helm repo add jetstack https://charts.jetstack.io && helm repo update
```

```bash
helm upgrade --install cert-manager jetstack/cert-manager --version v1.21.3 -n cert-manager --create-namespace --set crds.enabled=true
```

```bash
kubectl -n cert-manager get pods
```

2. 修改 `issuer.yaml` 里的邮箱后创建 ClusterIssuer：

```bash
kubectl apply -f issuer.yaml
```

3. 安装 Traefik（注意命名空间为 `kube-system`，与 `tls-values.yml` 中 extraObjects 的命名空间一致）：

```bash
helm upgrade --install traefik traefik/traefik --version 43.1.0 -n kube-system -f tls-values.yml
```

```bash
kubectl -n kube-system get certificate traefik-dashboard
```

`READY` 为 `True` 后访问 `https://traefik.home.arpa/dashboard/`。

**关于域名**：Let's Encrypt 只给你能证明拥有的公网域名签发证书，HTTP-01 还要求公网能访问到 80 端口。`home.arpa` 是保留给内网的后缀，`traefik.home.arpa` 无法从 Let's Encrypt 签发。内网环境请改用自己的域名 + DNS-01，或用 [rancher](/platform/rancher) 里的私有 CA ClusterIssuer。

## 常见问题

| 现象 | 原因 |
| --- | --- |
| Ingress 资源不生效 | `values.yaml` 关闭了 Ingress provider，只认 IngressRoute |
| Dashboard 404 | 路径要带结尾斜杠：`/dashboard/` |
| `helm install` 报 schema 错误 | 旧写法 `service.type`、`logs.general` 在 chart v41+ 被移除，使用本目录的 values |
| 绑定 80/443 失败 | 容器以非 root 运行；较老的容器运行时需允许非特权端口，或改回 chart 默认的 8000/8443 并设置 `exposedPort` |

官方文档：https://doc.traefik.io/traefik/setup/kubernetes/

## 本文清单文件

以下文件位于仓库的 [`labs/network/traefik/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/traefik)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/network/traefik
```

::: details apps-path.yml

````yaml [apps-path.yml]
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp-v1
  namespace: demo
spec:
  replicas: 2
  selector:
    matchLabels:
      app: myapp
      version: v1
  template:
    metadata:
      labels:
        app: myapp
        version: v1
    spec:
      containers:
      - name: myapp
        image: traefik/whoami:v1.11.0
        env:
        - name: VERSION
          value: "v1"
        ports:
        - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: myapp-v1
  namespace: demo
spec:
  selector:
    app: myapp
    version: v1
  ports:
    - port: 80
      targetPort: 80
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp-v2
  namespace: demo
spec:
  replicas: 2
  selector:
    matchLabels:
      app: myapp
      version: v2
  template:
    metadata:
      labels:
        app: myapp
        version: v2
    spec:
      containers:
      - name: myapp
        image: traefik/whoami:v1.11.0
        env:
        - name: VERSION
          value: "v2"
        ports:
        - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: myapp-v2
  namespace: demo
spec:
  selector:
    app: myapp
    version: v2
  ports:
    - port: 80
      targetPort: 80
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp-v3
  namespace: demo
spec:
  replicas: 2
  selector:
    matchLabels:
      app: myapp
      version: v3
  template:
    metadata:
      labels:
        app: myapp
        version: v3
    spec:
      containers:
      - name: myapp
        image: traefik/whoami:v1.11.0
        env:
        - name: VERSION
          value: "v3"
        ports:
        - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: myapp-v3
  namespace: demo
spec:
  selector:
    app: myapp
    version: v3
  ports:
    - port: 80
      targetPort: 80
---
# 需要 Traefik 开启 Ingress provider（见 tls-values.yml 的 providers.kubernetesIngress）
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: myapp-ingress
  namespace: demo
  annotations:
spec:
  ingressClassName: traefik
  rules:
  - host: myapp.local
    http:
      paths:
      - path: /v1
        pathType: Prefix
        backend:
          service:
            name: myapp-v1
            port:
              number: 80
      - path: /v2
        pathType: Prefix
        backend:
          service:
            name: myapp-v2
            port:
              number: 80
      - path: /v3
        pathType: Prefix
        backend:
          service:
            name: myapp-v3
            port:
              number: 80
````

:::

::: details apps-weighted.yml

````yaml [apps-weighted.yml]
# apps-weighted.yml
---
# Deployment v1
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp-v1
  namespace: demo
spec:
  replicas: 1
  selector:
    matchLabels:
      app: myapp
      version: v1
  template:
    metadata:
      labels:
        app: myapp
        version: v1
    spec:
      containers:
        - name: myapp
          image: nginx:alpine
          env:
            - name: VERSION
              value: v1
          volumeMounts:
            - name: index
              mountPath: /usr/share/nginx/html/index.html
              subPath: index.html
      volumes:
        - name: index
          configMap:
            name: myapp-v1-index
---
# ConfigMap for v1
apiVersion: v1
kind: ConfigMap
metadata:
  name: myapp-v1-index
  namespace: demo
data:
  index.html: |
    <!DOCTYPE html>
    <html>
    <body>
    <h1>Version: v1</h1>
    </body>
    </html>
---
# Service v1
apiVersion: v1
kind: Service
metadata:
  name: myapp-v1
  namespace: demo
spec:
  selector:
    app: myapp
    version: v1
  ports:
    - port: 80
      targetPort: 80
---
# Deployment v2
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp-v2
  namespace: demo
spec:
  replicas: 1
  selector:
    matchLabels:
      app: myapp
      version: v2
  template:
    metadata:
      labels:
        app: myapp
        version: v2
    spec:
      containers:
        - name: myapp
          image: nginx:alpine
          env:
            - name: VERSION
              value: v2
          volumeMounts:
            - name: index
              mountPath: /usr/share/nginx/html/index.html
              subPath: index.html
      volumes:
        - name: index
          configMap:
            name: myapp-v2-index
---
# ConfigMap for v2
apiVersion: v1
kind: ConfigMap
metadata:
  name: myapp-v2-index
  namespace: demo
data:
  index.html: |
    <!DOCTYPE html>
    <html>
    <body>
    <h1>Version: v2</h1>
    </body>
    </html>
---
# Service v2
apiVersion: v1
kind: Service
metadata:
  name: myapp-v2
  namespace: demo
spec:
  selector:
    app: myapp
    version: v2
  ports:
    - port: 80
      targetPort: 80
---
# Deployment v3
apiVersion: apps/v1
kind: Deployment
metadata:
  name: myapp-v3
  namespace: demo
spec:
  replicas: 1
  selector:
    matchLabels:
      app: myapp
      version: v3
  template:
    metadata:
      labels:
        app: myapp
        version: v3
    spec:
      containers:
        - name: myapp
          image: nginx:alpine
          env:
            - name: VERSION
              value: v3
          volumeMounts:
            - name: index
              mountPath: /usr/share/nginx/html/index.html
              subPath: index.html
      volumes:
        - name: index
          configMap:
            name: myapp-v3-index
---
# ConfigMap for v3
apiVersion: v1
kind: ConfigMap
metadata:
  name: myapp-v3-index
  namespace: demo
data:
  index.html: |
    <!DOCTYPE html>
    <html>
    <body>
    <h1>Version: v3</h1>
    </body>
    </html>
---
# Service v3
apiVersion: v1
kind: Service
metadata:
  name: myapp-v3
  namespace: demo
spec:
  selector:
    app: myapp
    version: v3
  ports:
    - port: 80
      targetPort: 80
---
# Traefik Weighted Service
apiVersion: traefik.io/v1alpha1
kind: TraefikService
metadata:
  name: myapp
  namespace: demo
spec:
  weighted:
    services:
      - name: myapp-v1
        port: 80
        weight: 50
      - name: myapp-v2
        port: 80
        weight: 30
      - name: myapp-v3
        port: 80
        weight: 20
---
# IngressRoute pointing to TraefikService
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: myapp
  namespace: demo
spec:
  entryPoints:
    - web
  routes:
    - match: PathPrefix(`/`)
      kind: Rule
      services:
        - name: myapp
          kind: TraefikService
````

:::

::: details issuer.yaml

````yaml [issuer.yaml]
# issuer.yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    # Let's Encrypt 生产环境 endpoint（正式证书）
    server: https://acme-v02.api.letsencrypt.org/directory
    email: admin@msfts.org # 替换为你的邮箱
    privateKeySecretRef:
      name: letsencrypt-prod-key
    solvers:
      - http01:
          ingress:
            # cert-manager 会创建临时 Ingress 响应 HTTP-01 质询，
            # 因此 Traefik 必须开启 Ingress provider（tls-values.yml 已开启）。
            # 只有公网可解析、且 80 端口能从公网访问的域名才能通过 HTTP-01。
            ingressClassName: traefik
````

:::

::: details pv.yml

````yaml [pv.yml]
apiVersion: v1
kind: PersistentVolume
metadata:
  name: traefik-pv   # PV 是集群级资源，没有 namespace
spec:
  capacity:
    storage: 164Mi  # 设置持久化存储的大小
  volumeMode: Filesystem
  accessModes:
    - ReadWriteOnce  # 设置访问模式，可以是 ReadOnlyMany, ReadWriteMany 等
  persistentVolumeReclaimPolicy: Retain  # 数据删除后保留 PV
  storageClassName: local-storage  # 如果你有自定义 StorageClass，设置这个
  hostPath:
    path: "/mnt/disks/traefik"  # 使用主机的路径作为持久存储
    type: DirectoryOrCreate  # 如果路径不存在会创建
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: traefik-pvc
  namespace: traefik-system
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 128Mi  # PVC 请求存储大小
  volumeMode: Filesystem
  storageClassName: local-storage  # 应该与 PV 中的 StorageClass 一致
````

:::

::: details setup-traefik.sh

````bash [setup-traefik.sh]
#!/bin/bash
# setup-traefik.sh —— 部署 Traefik 到 traefik-system，域名 traefik.home.arpa
# 用法：cd labs/network/traefik && ./setup-traefik.sh

set -euo pipefail

NS="traefik-system"
DOMAIN="traefik.home.arpa"
CERT_SECRET="local-selfsigned-tls"
DASHBOARD_USER="admin"
# 密码在 values.yaml 的 dashboard-auth-secret 中设置

echo "Preparing namespace: $NS"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

echo "Generating TLS certificate for $DOMAIN (and *.home.arpa)"
openssl req -x509 -nodes -days 365 \
  -newkey rsa:2048 \
  -keyout /tmp/tls.key -out /tmp/tls.crt \
  -subj "/CN=$DOMAIN" \
  -addext "subjectAltName = DNS:$DOMAIN,DNS:*.home.arpa" >/dev/null 2>&1

echo "Creating TLS secret: $CERT_SECRET in namespace $NS"
kubectl create secret tls "$CERT_SECRET" \
  --namespace "$NS" \
  --cert=/tmp/tls.crt \
  --key=/tmp/tls.key \
  --dry-run=client -o yaml | kubectl apply -f -


echo "Adding Helm repo"
helm repo add traefik https://traefik.github.io/charts >/dev/null
helm repo update >/dev/null
echo "Helm repo added: traefik"

echo "Installing Traefik Helm chart into namespace $NS"
helm upgrade --install traefik traefik/traefik --version 43.1.0 \
  --namespace "$NS" \
  --values values.yaml
# 注意：不要用 --version "^3.0"，chart 版本号（如 43.x）与 Traefik 版本号（v3.x）不是一回事

echo
echo "Waiting for the LoadBalancer IP..."
for _ in $(seq 1 30); do
  LB_IP=$(kubectl -n "$NS" get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
  [ -n "$LB_IP" ] && break
  sleep 2
done

if [ -n "${LB_IP:-}" ] && ! grep -q "$DOMAIN" /etc/hosts 2>/dev/null; then
  echo "$LB_IP $DOMAIN" | sudo tee -a /etc/hosts
fi

echo
echo "Done."
echo "Dashboard: http://$DOMAIN/dashboard/  (user: $DASHBOARD_USER)"
echo "Verify:    kubectl -n $NS get pods,svc"
echo "           curl -u $DASHBOARD_USER -I http://$DOMAIN/dashboard/"
````

:::

::: details tls-values.yml

````yaml [tls-values.yml]
# ===================================================================
# Traefik v3 Helm Values — LoadBalancer + Auto TLS (cert-manager)
# Namespace: kube-system
# Domain: traefik.home.arpa
# ===================================================================

# -------------------------------
# Ports
# -------------------------------
ports:
  # HTTP entryPoint (redirects to HTTPS)
  web:
    port: 80
    # nodePort not needed for LoadBalancer — omitted
    expose:
      default: true

  # HTTPS entryPoint
  websecure:
    port: 443
    # nodePort not needed — omitted
    expose:
      default: true

  # MUST ADD: Traefik internal API port (required by Helm templates)
  # - Used by Dashboard, API, and cert-manager HTTP-01 challenge
  # - expose: false → only listens inside Pod, NOT exposed via Service
  traefik:
    port: 8000
    protocol: TCP
    expose:
      default: false  # Critical: no external port, secure!

# -------------------------------
# API & Dashboard
# -------------------------------
api:
  dashboard: true
  insecure: false  # enforce HTTPS

# -------------------------------
# Providers (Gateway API + Ingress for cert-manager)
# -------------------------------
providers:
  # Enabled for cert-manager HTTP-01 challenge
  kubernetesIngress:
    enabled: true

  # Disable Gateway API as we're using Ingress + cert-manager
  kubernetesGateway:
    enabled: false

# -------------------------------
# 🌉 Gateway (disabled)
# -------------------------------
gateway:
  enabled: false

# -------------------------------
# Service: LoadBalancer
# -------------------------------
# chart v41+ 写法：service.spec.type
service:
  spec:
    type: LoadBalancer
  # Optional: cloud annotations (uncomment as needed)
  # annotations:
  #   # AWS NLB
  #   service.beta.kubernetes.io/aws-load-balancer-type: "nlb"
  #   # GCP Internal LB
  #   networking.gke.io/load-balancer-type: "Internal"

# -------------------------------
# Security: Dashboard Auth
# -------------------------------
extraObjects:
  # 1. BasicAuth Secret
  - apiVersion: v1
    kind: Secret
    metadata:
      name: dashboard-auth-secret
      namespace: kube-system
    type: kubernetes.io/basic-auth
    stringData:
      username: admin
      password: "ChangeMe-dashboard"  # 部署前修改

  # 2. Traefik Middleware
  - apiVersion: traefik.io/v1alpha1
    kind: Middleware
    metadata:
      name: dashboard-auth
      namespace: kube-system
    spec:
      basicAuth:
        secret: dashboard-auth-secret

  # 3. Dashboard 证书（由 cert-manager 签发，secret 供下方 ingressRoute.dashboard 使用）
  #    traefik.home.arpa 不是你拥有的公网域名时 Let's Encrypt 无法签发，
  #    请换成自己的域名，或把 issuerRef 改成私有 CA（见 rancher/private-ca-issuer.yaml）。
  - apiVersion: cert-manager.io/v1
    kind: Certificate
    metadata:
      name: traefik-dashboard
      namespace: kube-system
    spec:
      secretName: traefik-dashboard-tls
      dnsNames:
        - traefik.home.arpa
      issuerRef:
        name: letsencrypt-prod
        kind: ClusterIssuer

# Dashboard 使用 chart 自带的 IngressRoute（指向内部服务 api@internal），
# 原先自建 Service + Ingress 指向 9000 端口的写法无法访问到 Dashboard。
ingressRoute:
  dashboard:
    enabled: true
    matchRule: Host(`traefik.home.arpa`)
    entryPoints: ["websecure"]
    middlewares:
      - name: dashboard-auth
    tls:
      secretName: traefik-dashboard-tls

# -------------------------------
# Observability
# -------------------------------
# chart v41+ 写法：log / accessLog
log:
  level: INFO
accessLog:
  enabled: true

metrics:
  prometheus:
    enabled: true
    entryPoint: metrics  # optional: expose on port 9000/metrics

# -------------------------------
# Resources (optional tuning)
# -------------------------------
resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 512Mi
````

:::

::: details values.yaml

````yaml [values.yaml]
# values-lb-notls.yaml — Helm values for Traefik v3 with LoadBalancer (No TLS)
# Namespace: traefik-system

# -------------------------------
# Ports
# -------------------------------
ports:
  web:
    port: 80
    # LoadBalancer 会自动分配外部 IP 和端口

api:
  dashboard: true
  insecure: false # 仍然禁用非安全 API，但 Dashboard 将通过 HTTP 暴露

ingressRoute:
  dashboard:
    enabled: true
    # 使用 Host 匹配规则
    matchRule: 'Host(`traefik.home.arpa`)'
    entryPoints:
      - web # 改为使用 HTTP 入口点
    # 挂上下方定义的 BasicAuth 中间件，否则 Dashboard 无需登录即可访问
    middlewares:
      - name: dashboard-auth

# 添加 BasicAuth 中间件保护 Dashboard
# extraObjects: 添加命名空间
extraObjects:
  # Secret for BasicAuth
  - apiVersion: v1
    kind: Secret
    metadata:
      name: dashboard-auth-secret
      namespace: traefik-system # 必须指定命名空间
    type: kubernetes.io/basic-auth
    stringData:
      username: admin
      password: "ChangeMe-dashboard"  # 部署前修改

  # Middleware CR
  - apiVersion: traefik.io/v1alpha1
    kind: Middleware
    metadata:
      name: dashboard-auth
      namespace: traefik-system # 必须指定命名空间
    spec:
      basicAuth:
        secret: dashboard-auth-secret

# 禁用旧版 Ingress 和 Gateway
ingressClass:
  enabled: false

providers:
  kubernetesIngress:
    enabled: false
  kubernetesGateway:
    enabled: false # 禁用 Gateway API
  kubernetesCRD:
    enabled: true # 确保启用
    # 关键：允许跨命名空间读取 CRD (IngressRoute, Middleware 等)
    allowCrossNamespace: true

gateway:
  enabled: false # 禁用 Gateway

# -------------------------------
# Service: LoadBalancer
# -------------------------------
# chart v41+ 把 service.type 移到了 service.spec.type
service:
  spec:
    type: LoadBalancer
  # 可选：添加云服务商特定的注解
  # annotations:
  #   service.beta.kubernetes.io/aws-load-balancer-type: "nlb"

# chart v41+ 把 logs.general / logs.access 拆成了 log / accessLog
log:
  level: INFO
accessLog:
  enabled: true

metrics:
  prometheus:
    enabled: true

resources:
  requests:
    cpu: 100m
    memory: 128Mi
  limits:
    cpu: 500m
    memory: 512Mi
````

:::

::: details whoami.yml

````yaml [whoami.yml]
# 需要 Traefik 开启 Ingress provider（tls-values.yml 已开启；values.yaml 只开了 CRD，请改用 IngressRoute）
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: whoami
  labels:
    app: whoami
spec:
  replicas: 3
  selector:
    matchLabels:
      app: whoami
  template:
    metadata:
      labels:
        app: whoami
    spec:
      containers:
      - name: whoami
        image: traefik/whoami:v1.11.0
        ports:
        - containerPort: 80
---
apiVersion: v1
kind: Service
metadata:
  name: whoami
spec:
  selector:
    app: whoami
  ports:
    - protocol: TCP
      port: 80
      targetPort: 80
  type: ClusterIP   # 经 Traefik 入口访问，不需要单独占用一个 LoadBalancer IP
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: whoami-ingress
  annotations:
    traefik.ingress.kubernetes.io/router.entrypoints: web
spec:
  ingressClassName: traefik
  rules:
  - host: whoami.home.arpa  # 你可以设置为本地域名或实际的域名
    http:
      paths:
      - path: /
        pathType: Prefix
        backend:
          service:
            name: whoami
            port:
              number: 80
````

:::
