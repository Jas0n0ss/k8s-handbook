---
level: "L3 · 平台"
difficulty: "进阶"
duration: "50 分钟"
prereq: "PV/PVC、StorageClass 与 CSI"
---

# Longhorn：分布式块存储

::: info 本文清单
所有 YAML 与脚本位于 [`labs/storage/longhorn/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/storage/longhorn)，文末「本文清单文件」一节有完整内容。
:::

Longhorn 把每个节点的本地磁盘组成分布式块存储，卷在多个节点上保留副本，节点挂了数据还在。相比 NFS 不存在单点，相比 local-path 支持 Pod 跨节点漂移，还自带快照、备份到 S3 和图形界面。

| 文件 | 说明 |
| --- | --- |
| `values.yaml` | 2 副本、不设为默认 StorageClass、数据目录 `/var/lib/longhorn` |
| `ingressroute.yaml` | BasicAuth + IngressRoute 暴露 `longhorn.home.arpa` |
| `test-pvc.yaml` | 测试 PVC 和 Pod |

先看卷的副本与备份路径：

```mermaid
%% title: Longhorn 卷的副本与备份路径
flowchart TD
  pod["应用 Pod"]:::frontend
  pvc["PVC<br/>longhorn StorageClass"]:::backend
  vol["Longhorn volume<br/>2 副本"]:::backend
  r1[("副本<br/>节点 A 磁盘")]:::database
  r2[("副本<br/>节点 B 磁盘")]:::database
  snap["快照"]:::cloud
  s3[("S3 桶<br/>seaweedfs")]:::database
  tr["Traefik<br/>BasicAuth"]:::security
  ui["Longhorn UI<br/>卷管理"]:::frontend

  pod -->|"挂载"| pvc
  pvc -->|"供给"| vol
  vol -->|"复制"| r1
  vol -->|"复制"| r2
  vol -->|"创建"| snap
  snap -->|"备份"| s3
  tr -->|"转发"| ui
  ui -->|"管理卷"| vol
```

## 与本仓库其他存储方案对比

| 方案 | 访问模式 | 高可用 | 快照 | 适用 |
| --- | --- | --- | --- | --- |
| local-path | RWO | 否，数据跟节点走 | 否 | 单节点、性能敏感、可丢数据 |
| NFS provisioner | RWX | 取决于 NFS 服务器 | 否 | 多 Pod 共享文件 |
| Longhorn | RWO（RWX 需额外的 share-manager） | 是，多副本 | 是 | 数据库、有状态应用 |

## 前置条件

每个节点都需要：

```bash
sudo yum install -y iscsi-initiator-utils nfs-utils cryptsetup device-mapper
```

```bash
sudo systemctl enable --now iscsid
```

Debian/Ubuntu 对应 `open-iscsi nfs-common`。安装前可用官方 CLI 做一次环境检查：

```bash
curl -sSfL -o longhornctl https://github.com/longhorn/cli/releases/latest/download/longhornctl-linux-amd64 && chmod +x longhornctl
```

```bash
./longhornctl check preflight
```

## 安装

```bash
helm repo add longhorn https://charts.longhorn.io && helm repo update
```

```bash
helm upgrade --install longhorn longhorn/longhorn --version 1.13.0 -n longhorn-system --create-namespace -f values.yaml
```

```bash
kubectl -n longhorn-system get pods
```

修改 `ingressroute.yaml` 里的密码后：

```bash
kubectl apply -f ingressroute.yaml
```

浏览器打开 `http://longhorn.home.arpa`。

## 验证

```bash
kubectl apply -f test-pvc.yaml
```

```bash
kubectl -n lab get pvc longhorn-test-pvc
```

```bash
kubectl -n longhorn-system get volumes.longhorn.io
```

## 备份到 S3

Longhorn 可以把卷快照直接备份到 S3。复用 [backup/velero](/platform/velero) 里的 SeaweedFS：在 UI 的 Settings → Backup Target 填 `s3://longhorn@us-east-1/`，并创建包含 `AWS_ACCESS_KEY_ID`、`AWS_SECRET_ACCESS_KEY`、`AWS_ENDPOINTS=http://seaweedfs.seaweedfs.svc.cluster.local:8333` 的 Secret 作为凭据（需先建好 `longhorn` 桶）。

官方文档：https://longhorn.io/docs/

## 本文清单文件

以下文件位于仓库的 [`labs/storage/longhorn/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/storage/longhorn)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/storage/longhorn
```

::: details ingressroute.yaml

````yaml [ingressroute.yaml]
# Longhorn UI 没有内置登录，必须加 BasicAuth。
# 生成凭据：openssl passwd -apr1 'your-password'，结果填到 users 里（格式 用户名:哈希）
# 下面的 users 示例为 admin / ChangeMe，部署前请替换。
apiVersion: v1
kind: Secret
metadata:
  name: longhorn-ui-auth
  namespace: longhorn-system
type: Opaque
stringData:
  users: |
    admin:$apr1$uoh2KfTz$2sK2BF11u/pVixhCtCqH20
---
apiVersion: traefik.io/v1alpha1
kind: Middleware
metadata:
  name: longhorn-ui-auth
  namespace: longhorn-system
spec:
  basicAuth:
    secret: longhorn-ui-auth
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: longhorn-ui
  namespace: longhorn-system
spec:
  entryPoints:
    - web
  routes:
    - match: Host(`longhorn.home.arpa`)
      kind: Rule
      middlewares:
        - name: longhorn-ui-auth
      services:
        - name: longhorn-frontend
          port: 80
````

:::

::: details test-pvc.yaml

````yaml [test-pvc.yaml]
apiVersion: v1
kind: Namespace
metadata:
  name: lab
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: longhorn-test-pvc
  namespace: lab
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: longhorn
  resources:
    requests:
      storage: 1Gi
---
apiVersion: v1
kind: Pod
metadata:
  name: longhorn-test
  namespace: lab
spec:
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "date >> /data/hello.txt && cat /data/hello.txt && sleep 3600"]
      resources:
        requests:
          cpu: 10m
          memory: 16Mi
        limits:
          memory: 32Mi
      volumeMounts:
        - name: data
          mountPath: /data
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: longhorn-test-pvc
````

:::

::: details values.yaml

````yaml [values.yaml]
# Longhorn Helm values（chart: longhorn/longhorn 1.13）
# 安装：helm upgrade --install longhorn longhorn/longhorn --version 1.13.0 -n longhorn-system --create-namespace -f values.yaml

persistence:
  # 不抢默认 StorageClass，按需指定 storageClassName: longhorn
  defaultClass: false
  # 3 节点以下集群设为 2；单节点只能为 1
  defaultClassReplicaCount: 2
  reclaimPolicy: Delete

defaultSettings:
  # 数据目录，建议挂独立磁盘
  defaultDataPath: /var/lib/longhorn
  defaultReplicaCount: 2
  # 节点磁盘剩余低于 25% 时不再调度新副本
  storageMinimalAvailablePercentage: 25
  # 节点下线时允许把副本重建到其他节点
  replicaAutoBalance: best-effort

# UI 通过 Traefik IngressRoute 暴露（见 ingressroute.yaml）
ingress:
  enabled: false
````

:::
