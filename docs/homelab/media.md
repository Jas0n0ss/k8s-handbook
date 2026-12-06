---
level: "L4 · 实战"
difficulty: "进阶"
duration: "120 分钟"
prereq: "PVC/NFS、Ingress、Helm；Immich 需 PostgreSQL 基础"
---

# 影音、相册与个人文档：把数据搬回自己家

> 这一组应用的特点是「数据比应用重要」：相册、电影、扫描件、电子书、音乐，一旦跑起来就会持续增长。装它们之前先想清楚三件事：数据放哪、怎么备份、坏了怎么恢复。

| 应用 | 解决什么 | 存储 | 资源 | 备注 |
| --- | --- | --- | --- | --- |
| Immich | 自托管相册，移动端自动备份、人脸与语义搜索 | 媒体 100 GB+，数据库 20 GB | 4 核 / 6 GB | 数据库必须带 VectorChord |
| Jellyfin | 家庭影音中心，多端播放与硬件转码 | 媒体按库大小 | 1 核 / 1 GB，转码另算 | NFS 只读挂载最省事 |
| Paperless-ngx | 扫描件/PDF 归档、OCR、全文检索 | 50 GB+ | 2 核 / 2 GB | 中文 OCR 要装语言包 |
| Calibre-Web Automated | 电子书库、格式转换、推送 Kindle | 50 GB+ | 1 核 / 1 GB | 监听 `cwa-book-ingest` 自动导入 |
| Navidrome | 个人音乐流媒体，Subsonic 兼容 | 音乐库大小 | 512 MB / 1 核 | 可直接复用现有音乐 PVC |

## 你将学到

- 用官方 chart 和自己写的数据库清单组合出 Immich，并理解为什么不能直接用 `postgres:16`
- 用 NFS 只读挂载媒体库，避免把电影复制进集群
- 给 Paperless 配好中文 OCR，并设计「扫描 → 消费目录 → 归档」的流程
- 用 Calibre-Web Automated 的 ingest 目录实现「丢文件自动入库」
- 为相册、文档、书库分别设计备份与恢复路径

## 核心概念

### 媒体放 NFS，数据库放块存储

| 数据类型 | 推荐存储 | 原因 |
| --- | --- | --- |
| 照片、电影、音乐、电子书 | NFS / NAS（RWX 或只读） | 容量大、可被多个应用共享、备份在 NAS 侧 |
| 数据库、索引、缩略图 | local-path / 云盘（RWO） | 随机读写多，NFS 上跑数据库容易出锁问题 |
| 扫描件原图 | NFS + Paperless media | 需要长期保留，且要能单独导出 |

Immich 的媒体库和数据库要分开：媒体库可以是 NFS，PostgreSQL 最好在本地盘。把 PostgreSQL 放在 NFS 上，崩溃恢复时经常出现 `could not fsync` 或数据损坏。

### Immich 为什么不能用普通 PostgreSQL

Immich 用向量检索做人脸和 CLIP 语义搜索，数据库需要 `vectorchord` 与 `pgvectors` 扩展。官方 Compose 用的镜像是 `ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0`，普通 `postgres:16` 启动后会报扩展不存在。这个镜像已经包含扩展和初始化脚本，直接拿来当 StatefulSet 的镜像即可。

### 文档流水线

Paperless 的工作流是「consume 目录 → OCR → 归档到 media → 元数据写数据库」。扫描仪或手机扫描 App 只需要把 PDF 丢进 `consume` 的共享目录（NFS 或 SMB），Paperless 会自动消费。OCR 语言由两个变量控制：

- `PAPERLESS_OCR_LANGUAGE`：实际使用的语言，如 `chi_sim+eng`。
- `PAPERLESS_OCR_LANGUAGES`：启动时额外安装的语言包，如 `chi-sim`。

只设前者不设后者，中文 PDF 会退化成英文识别，甚至直接报错。

## 实验一：Immich 相册

**目标**：用官方 OCI chart 部署 Immich，数据库使用 VectorChord 镜像，媒体库落在独立 PVC；手机 App 能通过 HTTPS 备份照片。

**环境**：默认 StorageClass；如果需要从手机访问，先完成 [cert-manager](/platform/cert-manager) 并给 Ingress 加 TLS。清单在 [`labs/homelab/media/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/homelab/media)。

**步骤 1 · 创建命名空间、数据库与媒体库 PVC**

```bash
kubectl create namespace immich
kubectl apply -f labs/homelab/media/immich-db.yaml
kubectl apply -f labs/homelab/media/immich-library.yaml
kubectl -n immich rollout status sts/immich-pg --timeout=180s
```

数据库清单包含 Secret、PVC、StatefulSet 和 Service，关键部分是镜像与初始化参数：

```yaml
image: ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0
env:
  - name: POSTGRES_USER
    value: immich
  - name: POSTGRES_DB
    value: immich
  - name: POSTGRES_PASSWORD
    valueFrom:
      secretKeyRef:
        name: immich-db
        key: DB_PASSWORD
  - name: POSTGRES_INITDB_ARGS
    value: "--data-checksums"
```

::: details immich-db.yaml（完整清单）
```yaml
apiVersion: v1
kind: Secret
metadata:
  name: immich-db
  namespace: immich
type: Opaque
stringData:
  DB_PASSWORD: ChangeMe-immich-db
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: immich-pg
  namespace: immich
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 20Gi
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: immich-pg
  namespace: immich
spec:
  serviceName: immich-pg
  replicas: 1
  selector:
    matchLabels:
      app: immich-pg
  template:
    metadata:
      labels:
        app: immich-pg
    spec:
      containers:
        - name: postgres
          image: ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0
          env:
            - name: POSTGRES_USER
              value: immich
            - name: POSTGRES_DB
              value: immich
            - name: POSTGRES_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: immich-db
                  key: DB_PASSWORD
            - name: POSTGRES_INITDB_ARGS
              value: "--data-checksums"
            - name: PGDATA
              value: /var/lib/postgresql/data
          ports:
            - containerPort: 5432
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql/data
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: immich-pg
---
apiVersion: v1
kind: Service
metadata:
  name: immich-pg
  namespace: immich
spec:
  selector:
    app: immich-pg
  ports:
    - port: 5432
      targetPort: 5432
```
:::

**步骤 2 · 安装 Immich chart**

Immich 的 HTTP Helm 仓库已经停止更新，官方改用 OCI：

```bash
helm install immich oci://ghcr.io/immich-app/immich-charts/immich \
  --version 0.13.4 -n immich \
  -f labs/homelab/media/immich-values.yaml
```

```yaml [labs/homelab/media/immich-values.yaml]
controllers:
  main:
    containers:
      main:
        env:
          DB_HOSTNAME: immich-pg
          DB_USERNAME: immich
          DB_DATABASE_NAME: immich
        envFrom:
          - secretRef:
              name: immich-db
immich:
  persistence:
    library:
      existingClaim: immich-library
valkey:
  enabled: true
server:
  ingress:
    main:
      enabled: true
      className: traefik
      hosts:
        - host: immich.home.arpa
          paths:
            - path: /
              service:
                identifier: main
```

chart 不会自动创建媒体库 PVC，所以必须先建 `immich-library` 再引用。`valkey.enabled: true` 用 chart 自带的 Valkey 做任务队列，省掉一个 Redis 清单。

**步骤 3 · 验收**

```bash
kubectl -n immich get pod,pvc,ingress
kubectl -n immich logs deploy/immich-server --tail=30
curl -s -H 'Host: immich.home.arpa' http://192.168.2.210/api/server/ping
```

```json
{"res":"pong"}
```

打开 `http://immich.home.arpa` 创建管理员，上传一张照片。首次上传后 `immich-machine-learning` 会下载模型并生成缩略图：

```bash
kubectl -n immich logs deploy/immich-machine-learning -f
```

手机 App 需要 HTTPS：给 Ingress 加 `cert-manager.io/cluster-issuer: lab-ca`，并在 `server.ingress.main.tls` 里指定 secret；或者在手机端用 Tailscale/WireGuard 回到内网，避免把相册直接暴露公网。

**步骤 4 · 备份**

Immich 的备份分两部分：

```bash
kubectl -n immich exec immich-pg-0 -- \
  pg_dump -U immich immich | gzip > immich-$(date +%F).sql.gz
```

媒体库直接备份 PVC 对应目录（或 NAS 上的共享目录）。恢复时先恢复数据库，再把媒体库挂回同一个挂载点；不要只备份数据库，否则缩略图和原图会对不上。

## 实验二：Jellyfin 影音

**目标**：把 NAS 上的媒体目录以只读 NFS 挂进 Jellyfin，通过 `jellyfin.home.arpa` 播放；有 Intel 核显时启用 QSV 转码。

**步骤 1 · 安装**

```bash
helm repo add jellyfin https://jellyfin.github.io/jellyfin-helm
helm repo update jellyfin
helm install jellyfin jellyfin/jellyfin --version 3.7.0 \
  -n media --create-namespace \
  -f labs/homelab/media/jellyfin-values.yaml
```

```yaml [labs/homelab/media/jellyfin-values.yaml]
persistence:
  config:
    enabled: true
    size: 10Gi
  media:
    enabled: true
    type: nfs
    nfsServer: 192.168.2.101
    nfsPath: /volume1/media
    readOnly: true
  cache:
    enabled: true
    size: 10Gi
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: jellyfin.home.arpa
      paths:
        - path: /
          pathType: Prefix
```

`media.type: nfs` 会让 chart 直接生成 NFS volume，不需要先建 PV/PVC；`readOnly: true` 防止 Jellyfin 误删电影。媒体路径按你的 NAS 实际共享名改，`nfsPath` 必须是 NFS 服务器导出的子目录。

**步骤 2 · 验收**

```bash
kubectl -n media rollout status deploy/jellyfin --timeout=300s
kubectl -n media get pod,ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: jellyfin.home.arpa' http://192.168.2.210/
```

打开页面完成初始化向导，添加媒体库时选 `/media`。播放一个 1080p 文件确认能直连；如果客户端提示转码，观察 Pod CPU。

**步骤 3 · 硬件转码（可选）**

Intel QSV 需要把宿主机的 `/dev/dri` 挂进容器：

```yaml
# 追加到 jellyfin-values.yaml
volumes:
  - name: dri
    hostPath:
      path: /dev/dri
volumeMounts:
  - name: dri
    mountPath: /dev/dri
```

```bash
helm upgrade jellyfin jellyfin/jellyfin --version 3.7.0 -n media \
  -f labs/homelab/media/jellyfin-values.yaml
```

NVIDIA 显卡则是另一条路径：装 GPU Operator，给 Pod 申请 `nvidia.com/gpu`，并在 Jellyfin 里选 NVENC。转码任务不要和 Ollama 抢同一张卡；GPU 显存不够时，Jellyfin 会回退到 CPU。

## 实验三：Paperless-ngx 文档归档

**目标**：把扫描件丢进 consume 目录，自动 OCR（中英文）并全文检索；通过 `paperless.home.arpa` 访问。

**步骤 1 · 部署数据库与 Redis**

```bash
kubectl create namespace docs
kubectl apply -f labs/homelab/media/paperless-deps.yaml
kubectl -n docs rollout status sts/paperless-pg --timeout=180s
kubectl -n docs rollout status deploy/paperless-redis
```

这里刻意不用 chart 自带的 Bitnami 子 chart：Paperless 的社区 chart 仍依赖已停更的 Bitnami 镜像，自己用 `postgres:16-alpine` 与 `redis:7-alpine` 更可控。完整清单见 `labs/homelab/media/paperless-deps.yaml`。

**步骤 2 · 安装 Paperless**

```bash
helm repo add gabe565 https://charts.gabe565.com
helm repo update gabe565
helm install paperless gabe565/paperless-ngx --version 0.24.1 \
  -n docs \
  -f labs/homelab/media/paperless-values.yaml
```

```yaml [labs/homelab/media/paperless-values.yaml]
image:
  tag: 3.5.1
env:
  TZ: Asia/Shanghai
  PAPERLESS_SECRET_KEY: ChangeMe-paperless-secret-key
  PAPERLESS_DBHOST: paperless-pg
  PAPERLESS_DBNAME: paperless
  PAPERLESS_DBUSER: paperless
  PAPERLESS_DBPASS: ChangeMe-paperless-db
  PAPERLESS_REDIS: redis://paperless-redis:6379
  PAPERLESS_OCR_LANGUAGE: chi_sim+eng
  PAPERLESS_OCR_LANGUAGES: chi-sim
  PAPERLESS_TIME_ZONE: Asia/Shanghai
  USERMAP_UID: "1000"
  USERMAP_GID: "1000"
persistence:
  data:
    enabled: true
    accessMode: ReadWriteOnce
    size: 2Gi
  media:
    enabled: true
    accessMode: ReadWriteOnce
    size: 50Gi
  consume:
    enabled: true
    accessMode: ReadWriteOnce
    size: 10Gi
  export:
    enabled: true
    accessMode: ReadWriteOnce
    size: 2Gi
ingress:
  main:
    enabled: true
    ingressClassName: traefik
    hosts:
      - host: paperless.home.arpa
        paths:
          - path: /
            pathType: Prefix
# 使用外部 Redis，关闭 chart 自带的 Bitnami Redis
redis:
  enabled: false
```

chart 默认的 appVersion 是 2.14.7，这里用 `image.tag: 3.5.1` 跟上上游；升级前先看 [Paperless release notes](https://github.com/paperless-ngx/paperless-ngx/releases)，大版本可能带数据库迁移。

**步骤 3 · 验收与 OCR**

```bash
kubectl -n docs rollout status deploy/paperless-paperless-ngx --timeout=600s
kubectl -n docs get pvc
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: paperless.home.arpa' http://192.168.2.210/
```

登录后把一份中文 PDF 拖进「Upload」，等状态变成 `SUCCESS`，搜索正文里的中文词。首次启用中文 OCR 时启动会安装语言包，时间比平时长：

```bash
kubectl -n docs logs deploy/paperless-paperless-ngx --tail=50 | grep -i ocr
```

**步骤 4 · 扫描仪接入**

把扫描仪或手机扫描 App 的输出目录指到 `consume` PVC。如果扫描仪只支持 SMB/NFS，就在 NAS 上建一个共享目录，再用 NFS 挂到 `consume`；Paperless 会按文件出现顺序消费。

## 实验四：Calibre-Web Automated

**目标**：部署 CWA，监听 `cwa-book-ingest` 目录，丢入 EPUB/PDF 后自动入库并转换格式，通过 `books.home.arpa` 在线阅读或推送 Kindle。

**步骤 1 · 安装**

```bash
helm install calibre oci://ghcr.io/jedaniels000/charts/calibre-web-automated \
  --version 1.2.4 -n books --create-namespace \
  -f labs/homelab/media/calibre-values.yaml
kubectl apply -f labs/homelab/media/calibre-ingress.yaml
```

```yaml [labs/homelab/media/calibre-values.yaml]
fullnameOverride: calibre
servicePort: 80
containers:
  cwa:
    image:
      tag: v4.0.8
    env:
      PUID: "1000"
      PGID: "1000"
      TZ: Asia/Shanghai
    volumeClaims:
      config:
        mountPath: /config
        storage: 2Gi
      calibre-library:
        mountPath: /calibre-library
        storage: 50Gi
      cwa-book-ingest:
        mountPath: /cwa-book-ingest
        storage: 20Gi
resources:
  requests:
    cpu: 200m
    memory: 512Mi
  limits:
    memory: 2Gi
```

chart 没有 Ingress 模板，所以额外 apply 一个 Ingress 指向 `calibre:80`。

**步骤 2 · 验收**

```bash
kubectl -n books rollout status sts/calibre --timeout=300s
kubectl -n books get pod,svc,ingress
kubectl -n books exec sts/calibre -- ls -l /cwa-book-ingest
```

把一本 EPUB 放进 `cwa-book-ingest`（可以 `kubectl cp`），等 1–2 分钟刷新区，书应该出现在书架里。默认管理员是 `admin` / `admin123`，登录后先改密码：

```bash
kubectl -n books logs sts/calibre --tail=50 | grep -i "admin\|password"
```

## 实验五：Navidrome 音乐流媒体

**目标**：复用已有的音乐 PVC（NFS），部署 Navidrome，用 Subsonic 客户端播放。

**步骤 1 · 准备音乐 PVC**

如果你已经有媒体库 PVC，直接引用；没有就按 [NFS subdir provisioner](/platform/nfs-provisioner) 建一个，假设名为 `media-library`。

**步骤 2 · 安装**

```bash
helm repo add djjudas21 https://djjudas21.github.io/charts/
helm repo update djjudas21
helm install navidrome djjudas21/navidrome --version 6.8.8 \
  -n music --create-namespace \
  -f labs/homelab/media/navidrome-values.yaml
```

```yaml [labs/homelab/media/navidrome-values.yaml]
env:
  TZ: Asia/Shanghai
  ND_MUSICFOLDER: /music
  ND_ENABLESHARING: "true"
persistence:
  config:
    enabled: true
    size: 2Gi
  music:
    enabled: true
    existingClaim: media-library
ingress:
  main:
    enabled: true
    ingressClassName: traefik
    hosts:
      - host: music.home.arpa
        paths:
          - path: /
            pathType: Prefix
```

`ND_MUSICFOLDER` 必须与 `persistence.music.mountPath`（默认 `/music`）一致；`existingClaim` 指向的 PVC 里放你的音乐目录。

**步骤 3 · 验收**

```bash
kubectl -n music rollout status deploy/navidrome --timeout=300s
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: music.home.arpa' http://192.168.2.210/
```

第一次扫描大库会持续几分钟，`kubectl -n music logs deploy/navidrome -f` 能看到扫描进度。客户端用 Subsonic 协议，地址填 `http://music.home.arpa`。

## 备份与恢复

| 应用 | 必须备份 | 恢复顺序 |
| --- | --- | --- |
| Immich | PostgreSQL dump + 媒体库目录 | 先恢复数据库，再挂媒体库 |
| Paperless | media/consume 目录 + PostgreSQL dump | 先恢复数据库，再恢复 media |
| Calibre | `/config` 与 `/calibre-library` | 先恢复 library，再恢复 config |
| Navidrome | `/data`（数据库）与音乐库 | 先恢复音乐库，再恢复 `/data` |
| Jellyfin | `/config`（元数据、用户）与媒体库 | 媒体库是只读的，重点是 config |

备份命令不要只写「用 Velero」：Velero 默认只备份 Kubernetes 资源，PVC 数据要靠文件系统备份或应用级 dump。恢复演练至少做一次，否则备份等于没有。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Immich 数据库启动失败 `extension vectorchord does not exist` | 用了普通 PostgreSQL 镜像 | 换 `ghcr.io/immich-app/postgres:14-vectorchord...` |
| Immich Pod 一直等数据库 | `DB_HOSTNAME` 或 Secret 键名不对 | 看 server 日志，核对 `immich-pg` Service 与 Secret |
| 上传大文件 413 | Ingress 请求体限制 | 给 Ingress 加 `traefik.ingress.kubernetes.io/router.middlewares` 或调大 body 限制 |
| Paperless 中文 OCR 乱码 | 只设了 `PAPERLESS_OCR_LANGUAGE`，没装语言包 | 加 `PAPERLESS_OCR_LANGUAGES: chi-sim` 后重启 |
| Calibre 看不到新书 | 文件权限或 ingest 目录挂错 | `kubectl exec` 进 Pod 看 `/cwa-book-ingest`，核对 PUID/PGID |
| Jellyfin 播放卡顿 | 软件转码或 NFS 带宽不足 | 启用 QSV/NVENC，或改用有线网络与更高码率直连 |
| Navidrome 扫描不到歌 | 挂载路径与 `ND_MUSICFOLDER` 不一致 | 进 Pod `ls /music`，检查 PVC 内容 |

## 清理

```bash
helm -n media uninstall jellyfin
helm -n docs uninstall paperless
helm -n books uninstall calibre
helm -n music uninstall navidrome
helm -n immich uninstall immich
kubectl delete namespace immich docs books music media
```

删除命名空间会连同 PVC 一起删。媒体数据在 NFS 上的，命名空间删除不会动 NAS；local-path 上的 PVC 会被回收，确认备份后再执行。

## 进阶挑战

1. 把 Immich 的媒体库迁到 NFS，数据库留在本地盘，验证上传与缩略图仍正常。
2. 给 Paperless 配一条「邮件附件自动导入」的流程（IMAP 或 n8n）。
3. 让 Jellyfin 使用 QSV 转码 4K HDR，记录 CPU 与 GPU 占用差异。
4. 用 Velero 或 restic 做一次 Immich 的「删库 → 恢复」演练，记录 RTO。

## 小结

- 媒体与数据库分开放：NFS 放大文件，块存储放数据库和索引。
- Immich 的数据库镜像不能省，VectorChord 是硬依赖。
- Paperless 的中文 OCR 需要语言包；Calibre 的自动导入靠 ingest 目录。
- 备份要覆盖 PVC 数据，且至少恢复过一次。

## 延伸阅读

- [Immich 文档](https://docs.immich.app/)
- [Jellyfin 文档](https://jellyfin.org/docs/)
- [Paperless-ngx 文档](https://docs.paperless-ngx.com/)
- [Calibre-Web Automated](https://github.com/crocodilestick/calibre-web-automated)
- [Navidrome 文档](https://www.navidrome.org/docs/)
- [NFS subdir external provisioner](/platform/nfs-provisioner)
