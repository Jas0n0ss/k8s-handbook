---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Traefik、cert-manager、StorageClass"
---

# Harbor

::: info 本文清单
所有 YAML 与脚本位于 [`labs/platform/harbor/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/harbor)，文末「本文清单文件」一节有完整内容。
:::

私有镜像仓库。Harbor 自带的 nginx 以 ClusterIP 暴露，Traefik 负责 TLS 和域名 `harbor.home.arpa`。

| 文件 | 说明 |
| --- | --- |
| `values.yml` | Helm values：`expose.type: clusterIP`、NFS 持久化、关闭内置 Trivy |
| `ingressroute-core.yaml` | HTTPS IngressRoute + HTTP 跳转 HTTPS |

先看请求如何写入镜像存储：

```mermaid
%% title: Harbor 的请求与镜像存储路径
flowchart TD
  cli["docker / containerd"]:::external
  tr["Traefik<br/>TLS 终结"]:::security
  ng["Harbor nginx<br/>ClusterIP"]:::frontend
  core["core<br/>API 与鉴权"]:::backend
  reg["registry<br/>镜像层读写"]:::backend
  pg[("PostgreSQL<br/>NFS PVC")]:::database
  redis[("Redis<br/>NFS PVC")]:::database
  nfs[("NFS<br/>registry 20Gi")]:::database

  cli -->|"push/pull"| tr
  tr -->|"转发"| ng
  ng -->|"/api/"| core
  ng -->|"/v2/"| reg
  core -->|"元数据"| pg
  core -->|"会话"| redis
  reg -->|"镜像层"| nfs
```

## 安装

1. 生成自签证书（带 SAN，新版 Docker/containerd 不再接受只有 CN 的证书）：

```bash
openssl req -x509 -nodes -days 3650 -newkey rsa:4096 -keyout harbor.key -out harbor.crt -subj "/CN=harbor.home.arpa" -addext "subjectAltName=DNS:harbor.home.arpa"
```

```bash
kubectl create namespace harbor
```

```bash
kubectl -n harbor create secret tls harbor-tls --cert=harbor.crt --key=harbor.key
```

2. 修改 `values.yml` 中的 `harborAdminPassword`，然后安装：

```bash
helm repo add harbor https://helm.goharbor.io && helm repo update
```

```bash
helm upgrade --install harbor harbor/harbor --version 1.19.4 -n harbor -f values.yml
```

```bash
kubectl apply -f ingressroute-core.yaml
```

```bash
kubectl -n harbor get pods,svc
```

## 推送镜像

客户端需要信任自签证书。Docker：

```bash
sudo mkdir -p /etc/docker/certs.d/harbor.home.arpa && sudo cp harbor.crt /etc/docker/certs.d/harbor.home.arpa/ca.crt
```

```bash
docker login harbor.home.arpa -u admin
```

```bash
docker tag busybox:1.36 harbor.home.arpa/library/busybox:1.36 && docker push harbor.home.arpa/library/busybox:1.36
```

集群节点（containerd）拉取时同样要信任该证书，把 `harbor.crt` 放到 `/etc/containerd/certs.d/harbor.home.arpa/ca.crt`。

## 说明

- **上传大镜像**：Traefik 默认不限制请求体大小，不需要额外中间件。之前的 buffering 中间件会把整个镜像层先缓存在内存或磁盘里，反而拖慢上传，已移除。
- **数据库放在 NFS 上**：内置 PostgreSQL 在 NFS 上可能遇到锁和权限问题（`values.yml` 中的 initContainer 和延长的探针就是在绕这个问题）。条件允许时把 `database` 和 `redis` 的 `storageClass` 改成 `local-path` 或 `longhorn`。
- **漏洞扫描**：内置 Trivy 已关闭，运行时扫描用 [Trivy Operator](/tech/trivy-operator)。

官方文档：https://goharbor.io/docs/

## 本文清单文件

以下文件位于仓库的 [`labs/platform/harbor/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/harbor)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/platform/harbor
```

::: details ingressroute-core.yaml

````yaml [ingressroute-core.yaml]
# Harbor 入口：TLS 在 Traefik 终结，后端是 Harbor 自带的 nginx（Service: harbor），
# 由它把 /、/api/、/service/、/v2/、/c/ 分发给 portal 和 core。
# 证书使用 README 中创建的自签 Secret harbor-tls。
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: harbor
  namespace: harbor
spec:
  entryPoints:
    - websecure
  routes:
    - match: Host(`harbor.home.arpa`)
      kind: Rule
      services:
        - name: harbor
          port: 80
  tls:
    secretName: harbor-tls
---
# HTTP 自动跳转 HTTPS
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: redirect-https
  namespace: harbor
spec:
  redirectScheme:
    scheme: https
    permanent: true
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: harbor-http
  namespace: harbor
spec:
  entryPoints:
    - web
  routes:
    - match: Host(`harbor.home.arpa`)
      kind: Rule
      middlewares:
        - name: redirect-https
      services:
        - name: harbor
          port: 80
````

:::

::: details values.yml

````yaml [values.yml]
# values.yaml
# 命名空间
namespace: harbor

# 暴露服务配置 - 使用 Traefik Ingress
expose:
  # 用 clusterIP 暴露 Harbor 自带的 nginx（统一代理 portal/core/registry），
  # 再由 Traefik IngressRoute 终结 TLS（见 ingressroute-core.yaml）。
  # 原先的 type: ingress 依赖 Traefik 的 Ingress provider，而 network/traefik/values.yaml 只开启了 CRD。
  type: clusterIP
  tls:
    enabled: false
  clusterIP:
    name: harbor
    ports:
      httpPort: 80

# 外部访问 URL
externalURL: https://harbor.home.arpa  

# 管理员密码 (必须修改!)
harborAdminPassword: "ChangeMe-harbor"  # 部署前修改；也可用 existingSecretAdminPassword 引用 Secret

# 禁用非必要组件
trivy:  # 关闭内置扫描以节省资源；运行时扫描见 security/trivy-operator
  enabled: false

# 持久化存储配置 - NFS
persistence:
  enabled: true
  resourcePolicy: "keep"
  storageClass: "nfs-client"  # 与上面创建的 storageclass 一致
  
  persistentVolumeClaim:
    registry:
      storageClass: nfs-client
      accessMode: ReadWriteMany
      size: 20Gi
      subPath: "registry"
    
    database:
      storageClass: nfs-client
      accessMode: ReadWriteMany
      size: 5Gi
      subPath: "database"
    
    redis:
      storageClass: nfs-client
      accessMode: ReadWriteMany
      size: 5Gi
      subPath: "redis"
    
    jobservice:
      storageClass: nfs-client
      accessMode: ReadWriteMany
      size: 5Gi
      subPath: "jobservice"
      # 修复 jobservice 日志权限问题
      annotations:
        volume.beta.kubernetes.io/mount-options: "noresvport,nfsvers=4.1"
    
    # 完全移除 Trivy 的 PVC 配置 - 不要注释，直接删除这部分
    # Trivy 被禁用后，不需要为其创建 PVC

# 安全上下文 - 解决 NFS 权限问题
podSecurityContext:
  runAsUser: 10000
  fsGroup: 10000
  supplementalGroups: [999]  # 包含 postgres 组

# 数据库特定权限配置
database:
  internal:
    # PostgreSQL 需要特定的权限
    initContainer:
      permissions:
        enabled: true
        image:
          repository: busybox
          tag: "1.36"
        command: ["sh", "-c", "chown -R 999:999 /var/lib/postgresql/data"]
    # 增加启动延迟
    livenessProbe:
      initialDelaySeconds: 300
    readinessProbe:
      initialDelaySeconds: 60

# 核心服务配置
core:
  startupProbe:
    initialDelaySeconds: 120
    periodSeconds: 10
    failureThreshold: 30
  
  # 修复与数据库连接问题
  existingSecret: ""  # 不使用现有 secret
  secret: ""  # 让 helm 自动生成

# Jobservice 配置
jobservice:
  startupProbe:
    initialDelaySeconds: 180
    periodSeconds: 10
    failureThreshold: 30

# 注册表配置
registry:
  relativeurls: true  # 修复 behind proxy 问题
  upload_purging:
    enabled: true
    age: 168h
    interval: 24h

# 代理配置 (如果需要) - 移除 trivy
proxy:
  httpProxy: ""
  httpsProxy: ""
  noProxy: "127.0.0.1,localhost,.local,.internal,harbor.home.arpa"
  components:
    - core
    - jobservice
    # - trivy  # 已禁用，移除此行

# 资源限制 (可选)
# resources:
#   limits:
#     cpu: "2"
#     memory: 4Gi
````

:::
