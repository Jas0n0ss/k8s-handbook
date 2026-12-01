---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "存储与持久化、CSI 快照"
---

# 备份与恢复：Velero

> etcd 快照能救回一个集群，却救不回被误删的命名空间和写坏的 PVC。Velero 把「Kubernetes 对象」和「卷里的数据」拆成两条独立路径备份，再组合成一次可回放的恢复。本章从零装一套 Velero + MinIO，走完备份、删除、恢复、定时、快照五步。

## 你将学到

- 区分「备份对象」与「备份数据」，知道什么时候该用 etcd 快照、什么时候该用 Velero
- 控制面与 node-agent 的分工，BackupStorageLocation 与 VolumeSnapshotLocation 各自存什么
- 用 MinIO 作为对象存储后端安装 Velero，完成 `backup` / `restore` / `schedule` 日常操作
- 资源过滤、标签选择、CSI 快照、Kopia 文件级备份与 pre/post hooks 的取舍

## 为什么需要它

Kubernetes 的「备份」经常被简化成「定时 etcd 快照」。但 etcd 快照保护的是 API 对象的整体状态：它能救回整个集群，却无法只恢复一个命名空间，不含 PV 里的数据，回滚还会连带丢掉快照之后的所有变更。真实故障更多是局部且具体的——误删命名空间、升级把 ConfigMap 改坏、PVC 被应用写脏、迁移到另一个集群。

Velero 的定位就是这些局部场景：用 CRD 描述一次备份（Backup）或恢复（Restore），把对象序列化后存进对象存储，把卷数据交给快照或文件级上传器。它不替代 etcd 快照，而是补上「按命名空间、按标签、按资源类型」的恢复粒度。

| 手段 | 保护范围 | 恢复粒度 | 主要局限 |
| --- | --- | --- | --- |
| etcd 快照 | 全集群 API 对象 | 整个集群 | 不含 PV 数据；回滚丢弃快照后的所有变更 |
| Velero 对象备份 | 选定的资源与命名空间 | 命名空间 / 标签 / 资源类型 | 本身不含卷数据，需配合快照或 FSB |
| CSI 卷快照 | 单个 PV 的数据 | 单个 PVC | 依赖存储驱动；快照通常不能跨集群、跨云 |
| 应用级导出（`mysqldump` 等） | 逻辑数据 | 库 / 表 / 行 | 每个应用都要单独写脚本与调度 |

## 核心概念

### 对象与数据是两条路径

一次 Velero 备份产出两部分：**对象清单**（API 对象序列化后打包上传到对象存储）和**卷数据**。后者有三条路径，选错就会出现「恢复成功但数据是空的」：

- **CSI 快照**：调用 `VolumeSnapshotClass` 让存储侧打时间点快照，一致性最好，但快照留在原存储上。
- **快照 + 数据移动**（`--snapshot-move-data`）：先打快照，再由 node-agent 把内容读出来上传到对象存储，兼顾一致性与可迁移性。
- **文件级备份（FSB，Pod Volume Backup）**：node-agent 直接读节点上的卷目录打包上传，不需要存储支持快照，但写入频繁时有数据不一致风险；也正因如此，仓库 `Velero/tests.md` 把它定位为「卷不支持快照时唯一可用的方法」。

### 组件与数据流

```mermaid
%% title: Velero 备份的两条数据路径
flowchart LR
  subgraph L_ctrl["Velero"]
    s("<b>velero server</b>"):::backend
    n("<b>node-agent</b><br/>DaemonSet ·<br/>Kopia"):::backend
  end
  subgraph L_k8s["集群"]
    api("<b>kube-apiserver</b><br/>Backup CR / 资源<br/>清单"):::security
    pv[("<b>Pod 卷</b><br/>文件数据")]:::database
    vsc("<b>CSI 快照</b><br/>VolumeSnapshotContent"):::messagebus
  end
  subgraph L_store["存储"]
    o[("<b>对象存储</b><br/>SeaweedFS S3")]:::database
    pvc("<b>新 PVC</b><br/>恢复"):::cloud
  end
  s -- "watch / 导出清单" --> api
  s -- "请求快照" --> vsc
  n -- "读取卷目录" --> pv
  n -- "Kopia 上传" --> o
  api -. "tar 清单" .-> o
  vsc -- "dataSource 重建" --> pvc
```

> 图：server 只管对象与编排，真正搬数据的是每个节点上的 node-agent。

`velero install` 会创建整套 CRD（`kubectl api-resources --api-group=velero.io` 可查）：`Backup`、`Restore`、`Schedule`、`BackupStorageLocation`（`bsl`）、`VolumeSnapshotLocation`（`vsl`）、`PodVolumeBackup`、`DeleteBackupRequest`。**BSL 决定备份元数据存哪里，VSL 决定快照存在哪里**——两者可以是完全不同的存储系统，前者必须是对象存储。安装后自动创建的 `default` BSL，只有 `PHASE=Available` 才代表凭据、网络、bucket 三者都对。

### hooks：让备份发生在「一致的那一刻」

文件级备份是「边写边读」，数据库类应用需要先落盘。Velero 用 Pod 注解在备份前后注入命令，hook 失败会让备份变成 `PartiallyFailed` 而不是静默成功：

常用的是 `pre.hook.backup.velero.io/command`（备份前执行，如 `redis-cli BGSAVE`）、`post.hook.backup.velero.io/command`（备份后清理或解冻）、`pre.hook.backup.velero.io/container` 与 `/timeout`（默认第一个容器、30s），恢复侧对应 `post.hook.restore.velero.io/command`。

## 动手实验

### 实验：备份一个命名空间，删掉它，再恢复回来

**目标**：用集群内的 SeaweedFS 做备份存储（BSL）安装 Velero，完成对象级备份/恢复、定时备份，以及 NFS PVC 的 CSI 快照与恢复。

**环境**：已按 [存储扩展](./storage-addons) 实验一部署 NFS CSI（`nfs-csi` StorageClass）；管理机安装了 `velero` 命令行。清单位于 [`labs/platform/backup/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/backup)，SeaweedFS 清单复用 [`labs/backup/velero/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/backup/velero)。用 Helm values 管理 Velero 的方式见 [Velero + SeaweedFS 实战](./velero)。

```bash
brew install velero
```

```bash
cd k8s-handbook/labs/platform/backup
```

### 步骤 1 · 准备备份存储并安装 Velero

原书用 docker compose 起一个 MinIO。MinIO 社区版镜像已停止在 Docker Hub 发布，这里在集群内部署同样兼容 S3 的 SeaweedFS，并自动创建 `velero` 桶：

```bash
kubectl apply -f ../../backup/velero/seaweedfs.yaml
```

```bash
kubectl -n seaweedfs wait --for=condition=complete job/create-velero-bucket --timeout=180s && kubectl -n seaweedfs logs job/create-velero-bucket | tail -1
```

```text
2026-12-01 12:00:00 velero
```

写一个与 `seaweedfs.yaml` 中 Secret 一致的凭据文件：

```bash
printf '[default]\naws_access_key_id = velero\naws_secret_access_key = ChangeMe-velero-secret\n' > credentials-velero
```

安装 Velero。插件版本必须与 Velero 版本匹配（v1.18 ↔ velero-plugin-for-aws v1.14）：

```bash
velero install --image velero/velero:v1.18.5 --provider aws --plugins velero/velero-plugin-for-aws:v1.14.5 --bucket velero --secret-file ./credentials-velero --use-node-agent --uploader-type kopia --features=EnableCSI --backup-location-config region=us-east-1,s3ForcePathStyle=true,s3Url=http://seaweedfs.seaweedfs.svc.cluster.local:8333,checksumAlgorithm="" --snapshot-location-config region=us-east-1
```

| 参数 | 作用 |
| --- | --- |
| `--use-node-agent` | 部署 node-agent DaemonSet，负责把 PV 里的文件搬到对象存储（文件系统备份） |
| `--uploader-type kopia` | 文件系统备份的上传器；restic 已在 v1.15 移除 |
| `--features=EnableCSI` | 启用 CSI 快照支持（步骤 5 需要）；v1.14 起 CSI 插件已并入 Velero，但仍需打开开关 |
| `s3ForcePathStyle=true` | 用 `host/bucket` 而不是 `bucket.host` 的地址形式，非 AWS 的 S3 实现都需要 |
| `checksumAlgorithm=""` | 关闭 AWS SDK v2 默认的 CRC 校验头，很多非 AWS 的 S3 实现不支持 |

```bash
kubectl -n velero get pods && velero backup-location get
```

```text
NAME                      READY   STATUS    RESTARTS   AGE
node-agent-4xk2p          1/1     Running   0          60s
node-agent-8wqzl          1/1     Running   0          60s
node-agent-z6n2c          1/1     Running   0          60s
velero-6d8f7c9b5d-x2k8p   1/1     Running   0          60s
NAME      PROVIDER   BUCKET/PREFIX   PHASE       LAST VALIDATED                  ACCESS MODE   DEFAULT
default   aws        velero          Available   2026-12-01 12:01:00 +0800 CST   ReadWrite     true
```

`PHASE` 为 `Available` 说明 Velero 能读写桶；为 `Unavailable` 时看 `kubectl -n velero logs deploy/velero | grep -i error`，多半是地址或凭据不对。

### 步骤 2 · 备份一个命名空间

先造数据：一个带 NFS PVC 的 Redis，并用 `pre` hook 保证备份前落盘。

```yaml [demo-redis.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: nfs-pvc
  namespace: demo
spec:
  storageClassName: nfs-csi
  accessModes: ["ReadWriteMany"]
  resources: {requests: {storage: 5Gi}}
---
apiVersion: v1
kind: Pod
metadata:
  name: redis-with-nfs-pvc
  namespace: demo
  annotations:
    pre.hook.backup.velero.io/command: '["/bin/sh", "-c", "redis-cli BGSAVE"]'
    pre.hook.backup.velero.io/timeout: "60s"
spec:
  containers:
    - name: redis
      image: redis:7-alpine
      volumeMounts: [{name: data, mountPath: /data}]
  volumes:
    - name: data
      persistentVolumeClaim: {claimName: nfs-pvc}
```

```bash
kubectl create namespace demo
kubectl apply -f demo-redis.yaml
kubectl -n demo exec redis-with-nfs-pvc -- redis-cli set course k8s
velero backup create demo-fsb --include-namespaces demo --default-volumes-to-fs-backup --wait
velero backup describe demo-fsb --details
```

```console
Backup Volumes:
  Pod Volume Backups:
    demo/redis-with-nfs-pvc:
      Uploader Type: kopia / Volume: data
```

### 步骤 3 · 删掉再恢复

```bash
kubectl delete namespace demo && velero restore create --from-backup demo-fsb --wait
kubectl -n demo exec redis-with-nfs-pvc -- redis-cli get course
```

```console
NAME       BACKUP     STATUS      ERRORS
demo-fsb   demo-fsb   Completed   0
"k8s"
```

`--namespace-mappings demo:demo-restored` 可恢复到另一个命名空间；`--include-resources`、`-l/--selector` 只恢复备份集的一部分；目标对象已存在时用 `--existing-resource-policy=update` 覆盖。

### 步骤 4 · 定时备份

```bash
velero schedule create demo-nightly --schedule="0 2 * * *" --include-namespaces demo \
  --default-volumes-to-fs-backup --ttl 168h
velero schedule get
velero backup create --from-schedule demo-nightly --wait   # 不等 cron，立即验证
```

```console
NAME           STATUS    SCHEDULE    BACKUP TTL   LAST BACKUP
demo-nightly   Enabled   0 2 * * *   168h0m0s     12s ago
```

cron 按 **UTC** 解释，`0 2 * * *` 在东八区是上午 10 点；`--ttl` 控制保留期（默认 720h）。`velero backup delete demo-fsb --confirm` 删单个，`--all --confirm` 清空。

### 步骤 5 · NFS PVC 的 CSI 快照与恢复

CSI 快照需要三件套：`snapshot.storage.k8s.io/v1` 的 CRD、`snapshot-controller`、存储驱动的快照能力。前两者如果还没装，按 [Ceph 与 Longhorn](./storage-ceph-longhorn) 步骤 7 的两条 `kubectl apply -k` 安装；csi-driver-nfs 的快照把 PV 目录打包成 tar 存到 NFS 上。

```yaml [nfs-csi-volumesnapshotclass.yaml]
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshotClass
metadata:
  name: nfs-csi
  labels: {velero.io/csi-volumesnapshot-class: "true"}   # 全集群只能标一个
driver: nfs.csi.k8s.io
parameters:
  server: nfs-server.nfs.svc.cluster.local   # 存储扩展一章部署的集群内 NFS
  share: /
deletionPolicy: Delete
```

仓库同名文件把 `parameters:` 写了两遍（第一处是空值），`kubectl apply` 会报 `duplicate field`；不同 YAML 解析器对重复键的行为并不一致，直接用上面这版。

```bash
kubectl apply -f nfs-csi-volumesnapshotclass.yaml
velero backup create demo-csi --include-namespaces demo --snapshot-volumes --wait
velero backup describe demo-csi --details
```

```console
Backup Volumes:
  CSI Snapshots:
    demo/nfs-pvc:
      Snapshot: included
```

恢复时 Velero 用快照内容重建 PVC，机理与手工写 `dataSource: {name: nfs-pvc-snap, kind: VolumeSnapshot}` 的 PVC 相同；执行 `velero restore create demo-csi-restore --from-backup demo-csi --namespace-mappings demo:demo-restored --wait` 后用 `kubectl -n demo-restored get pvc,pod` 验证。

若目标是**另一个集群**，快照内容并不跟着走，此时加 `--snapshot-move-data`，由 Kopia 把快照数据上传到对象存储，`describe --details` 会出现 `Data Movement: Data Mover: velero`。另一种指定快照类的方式是在 Backup 上加注解 `velero.io/csi-volumesnapshot-class_nfs.csi.k8s.io: "nfs-csi"`，适合一个集群有多个 CSI 驱动的场景。

### 步骤 6 · 清理

```bash
kubectl delete namespace demo demo-restored --ignore-not-found
```

```bash
velero schedule delete demo-nightly --confirm && velero backup delete --all --confirm
```

Velero 和 SeaweedFS 可以保留给 [Velero + SeaweedFS 实战](./velero) 继续使用；彻底卸载用 `velero uninstall` 和 `kubectl delete -f ../../backup/velero/seaweedfs.yaml`。

### 验证清单

- [ ] `velero backup-location get` 显示 `Available`，`velero version` 能连上 server
- [ ] `kubectl -n velero get ds node-agent` 的 `DESIRED` 等于工作节点数
- [ ] 备份 `Phase=Completed`、`ERRORS 0`，且 `--details` 中卷段非空
- [ ] 快照恢复出的 PVC `Bound`，`kubectl get vs` 中 `READYTOUSE=true`

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| BSL 一直 `Unavailable` | `s3Url` 不可达、bucket 不存在、凭据错 | `kubectl -n velero logs deploy/velero` 看 `NoSuchBucket` / `SignatureDoesNotMatch`，再用 `mc ls` 从集群内验证 |
| `node-agent` 0/1 `CrashLoopBackOff` | 未挂载 `/var/lib/kubelet/pods`、SELinux 拒绝、hostPath 只读 | 检查 DaemonSet 的 hostPath 与 `privileged`；`kubectl -n velero logs ds/node-agent` |
| 备份 `PartiallyFailed`，错误提到 volumes | PVC 后端不支持快照且没开 FSB | 加 `--default-volumes-to-fs-backup`，或给驱动配带 Velero 标签的 `VolumeSnapshotClass` |
| 恢复后 PVC `Pending`，事件 `no volume snapshot class` | 目标集群缺 VolumeSnapshotClass 或快照内容已删 | 恢复前重建快照类；`kubectl get vsc` 确认 `READYTOUSE` |
| 恢复成功但 Pod 里没数据 | 备份时只备了对象，未备卷数据 | 用 `backup describe --details` 确认卷段非空，重做带卷的备份 |
| `velero backup delete` 后 bucket 里还有对象 | 删除是异步的 `DeleteBackupRequest` | `kubectl -n velero get deletebackuprequests`，等 `Processed` |

## 进阶挑战

1. 用 `--selector app=demoapp` 做一次「按标签」备份，恢复到新命名空间，验证只带走带标签的对象。
2. 配置两个 BSL（MinIO 两个 bucket），用 `--storage-location` 做「日常 / 归档」分离，再用 `velero backup-location set` 切换默认位置。
3. 把 `demo-nightly` 的 TTL 改成 `24h`，连续触发两次，观察旧备份是否按 TTL 过期。

## 小结

- Velero 备份的是「对象 + 卷数据」，两条路径要分别确认，否则会得到一次「成功但空」的恢复。
- server 负责编排与对象打包，node-agent 负责搬数据；BSL 存元数据，VSL / `VolumeSnapshotClass` 管快照。
- 卷数据有快照、快照+数据移动、文件级备份三种方式，一致性依次降低、可迁移性依次升高。

## 延伸阅读

- [Velero 官方文档](https://velero.io/docs/)
- [csi-driver-nfs 项目](https://github.com/kubernetes-csi/csi-driver-nfs)
- [原仓库示例：Velero](https://github.com/iKubernetes/learning-k8s/tree/master/Velero)
- 相关章节：[存储扩展](storage-addons)、[多集群编排：Karmada](karmada)、[Helm 与包管理](../delivery/helm)
