---
level: "L4 · 实战"
difficulty: "入门"
duration: "60 分钟"
prereq: "Deployment、Secret、Traefik IngressRoute"
---

# LunaTV

::: info 本文清单
所有 YAML 与脚本位于 [`labs/apps/lunatv/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/apps/lunatv)，文末「本文清单文件」一节有完整内容。
:::

在集群中部署 LunaTV（镜像 `ghcr.io/moontechlab/lunatv`），使用 Apache Kvrocks 作为存储，数据通过 NFS 持久化，经 Traefik 暴露为 `tv.home.arpa`。

先看访问与存储链路：

```mermaid
%% title: LunaTV 的访问与存储链路
flowchart TD
  user(["浏览器"]):::external
  traefik["Traefik<br/>tv.home.arpa"]:::frontend
  core["moontv-core<br/>:3000"]:::backend
  kv["moontv-kvrocks<br/>:6666"]:::backend
  auth[("Secret<br/>moontv-auth")]:::database
  pvc[("PVC<br/>kvrocks-pvc")]:::database
  pv[("PV<br/>nfs-client")]:::database
  nfs["NFS<br/>192.168.2.101"]:::cloud

  user -->|"HTTP"| traefik
  traefik -->|"IngressRoute"| core
  auth -.->|"注入凭据"| core
  core -->|"读写数据"| kv
  kv -->|"挂载"| pvc
  pvc -->|"绑定"| pv
  pv -->|"NFS 挂载"| nfs
```

## 前置条件

- NFS 服务端 `192.168.2.101:/nfs`（见 [storage/nfs-provisioner](/platform/nfs-provisioner)）
- Traefik 已安装（提供 `IngressRoute` CRD，见 [network/traefik](/platform/traefik)）

## 文件说明

| 文件 | 内容 |
| --- | --- |
| `moontv-core.yml` | 一体化清单：Kvrocks 的 PV/PVC（挂载 `/nfs`）+ Kvrocks 与 LunaTV 的 Deployment、Service + IngressRoute |
| `pv-pvc.yml` | 替代 PV/PVC，挂载子目录 `/nfs/kvrocks-data`（与 core 中的 PV/PVC 同名，二选一） |
| `IngressRoute.yml` | 单独的 IngressRoute（core 中已包含，便于单独修改域名） |

## 部署

```bash
kubectl create namespace apps
```

```bash
kubectl apply -f moontv-core.yml
```

```bash
kubectl get pod,svc,pvc -n apps
```

把 `tv.home.arpa` 指向 Traefik 的 LoadBalancer IP 后，浏览器访问 `http://tv.home.arpa`。

## 本文清单文件

以下文件位于仓库的 [`labs/apps/lunatv/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/apps/lunatv)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/apps/lunatv
```

::: details IngressRoute.yml

````yaml [IngressRoute.yml]
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: moontv-core
  namespace: apps
spec:
  entryPoints:
    - web
    - websecure
  routes:
    - match: Host(`tv.home.arpa`)
      kind: Rule
      services:
        - name: moontv-core
          port: 3000
````

:::

::: details moontv-core.yml

````yaml [moontv-core.yml]
# apiVersion: v1
# kind: Namespace
# metadata:
#   name: apps

---
# ============================================================
# PersistentVolume 直接挂载 NFS 根目录 /nfs
# ============================================================
apiVersion: v1
kind: PersistentVolume
metadata:
  name: kvrocks-pv
spec:
  capacity:
    storage: 2Gi
  accessModes:
    - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  storageClassName: nfs-client
  nfs:
    server: 192.168.2.101
    path: /nfs          # ← 直接使用根目录
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: kvrocks-pvc
  namespace: apps
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: nfs-client
  resources:
    requests:
      storage: 2Gi

---
# ============================================================
# KVROCKS Deployment
# 自动在 /nfs 里创建 kvrocks 目录 + kvrocks.conf
# ============================================================
apiVersion: apps/v1
kind: Deployment
metadata:
  name: moontv-kvrocks
  namespace: apps
spec:
  replicas: 1
  selector:
    matchLabels:
      app: moontv-kvrocks
  template:
    metadata:
      labels:
        app: moontv-kvrocks
    spec:
      # ---- InitContainer: 自动初始化 NFS ----
      initContainers:
        - name: init-kvrocks
          image: busybox:1.36
          command:
            - sh
            - -c
            - |
              echo "Initializing Kvrocks directory and config..."
              mkdir -p /data/kvrocks
              if [ ! -f /data/kvrocks.conf ]; then
                echo "port 6666" > /data/kvrocks.conf
                echo "dir /data/kvrocks" >> /data/kvrocks.conf
                echo "daemonize no" >> /data/kvrocks.conf
                echo "bind 0.0.0.0" >> /data/kvrocks.conf
                echo "protected-mode no" >> /data/kvrocks.conf
                echo "db-directory /data/kvrocks" >> /data/kvrocks.conf
                echo "Created default kvrocks.conf"
              fi
              chmod -R 755 /data
              ls -la /data  # Debug: show what's in the data directory
          volumeMounts:
            - name: kvrocks-data
              mountPath: /data
      # ---- 主容器 ----
      containers:
        - name: kvrocks
          image: apache/kvrocks:2.17.0
          ports:
            - containerPort: 6666
          args: ["-c", "/data/kvrocks.conf"]
          volumeMounts:
            - name: kvrocks-data
              mountPath: /data
      volumes:
        - name: kvrocks-data
          persistentVolumeClaim:
            claimName: kvrocks-pvc

---
# ============================================================
# KVROCKS Service
# ============================================================
apiVersion: v1
kind: Service
metadata:
  name: moontv-kvrocks
  namespace: apps
spec:
  selector:
    app: moontv-kvrocks
  ports:
    - port: 6666
      targetPort: 6666

---
# ============================================================
# MoonTV-Core Deployment
# ============================================================
apiVersion: apps/v1
kind: Deployment
metadata:
  name: moontv-core
  namespace: apps
spec:
  replicas: 1
  selector:
    matchLabels:
      app: moontv-core
  template:
    metadata:
      labels:
        app: moontv-core
    spec:
      containers:
        - name: moontv-core
          image: ghcr.io/moontechlab/lunatv:latest
          ports:
            - containerPort: 3000
          env:
            # 账号密码从 Secret 读取，避免明文写进 Git（见文件末尾的 Secret）
            - name: USERNAME
              valueFrom:
                secretKeyRef:
                  name: moontv-auth
                  key: username
            - name: PASSWORD
              valueFrom:
                secretKeyRef:
                  name: moontv-auth
                  key: password
            - name: NEXT_PUBLIC_STORAGE_TYPE
              value: "kvrocks"
            - name: KVROCKS_URL
              value: "redis://moontv-kvrocks:6666"

---
# ============================================================
# MoonTV-Core Service
# ============================================================
apiVersion: v1
kind: Service
metadata:
  name: moontv-core
  namespace: apps
spec:
  selector:
    app: moontv-core
  ports:
    - port: 3000
      targetPort: 3000
  type: ClusterIP   # 经 Traefik IngressRoute 访问，不需要单独占用 LoadBalancer IP

---
# ============================================================
# Traefik IngressRoute (访问 http://tv.home.arpa)
# ============================================================
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: moontv-core
  namespace: apps
spec:
  entryPoints:
    - web
  routes:
    - match: Host(`tv.home.arpa`)
      kind: Rule
      services:
        - name: moontv-core
          port: 3000
---
# ============================================================
# 登录凭据（部署前修改）
# ============================================================
apiVersion: v1
kind: Secret
metadata:
  name: moontv-auth
  namespace: apps
type: Opaque
stringData:
  username: admin
  password: ChangeMe-lunatv
````

:::

::: details pv-pvc.yml

````yaml [pv-pvc.yml]
apiVersion: v1
kind: PersistentVolume
metadata:
  name: kvrocks-pv   # PV 是集群级资源，没有 namespace
spec:
  capacity:
    storage: 2Gi
  accessModes:
    - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  storageClassName: nfs-client
  nfs:
    server: 192.168.2.101   # 你的 NFS 服务器
    path: /nfs/kvrocks-data

---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: kvrocks-pv   # PV 是集群级资源，没有 namespacec
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 1Gi
  storageClassName: nfs-client
````

:::
