---
level: "L3 · 平台"
difficulty: "进阶"
duration: "120 分钟"
prereq: "PV/PVC、StorageClass、CSI 基础"
---

# 分布式块存储：Ceph、Longhorn、Mayastor 与云盘

> hostPath 和 localPV 把数据钉在一台机器上，NFS 又把可用性押在一台服务器上。数据库、消息队列、etcd 这类有状态服务真正需要的是「一块能在节点间漂移、带副本、能快照的块设备」。这一章把自建和公有云的常见块存储放在一起，讲清数据路径、复制模型、YAML 和可复现实验。

## 你将学到

- 块存储、文件存储、对象存储的边界，以及为什么数据库通常选块存储。
- PVC → CSI → 分布式卷 → 节点挂载的完整数据路径。
- Ceph RBD、Longhorn、OpenEBS Mayastor、Piraeus/LINSTOR 的复制原理与选型。
- 公有云 EBS、Persistent Disk、Azure Disk、ESSD 的 StorageClass 写法。
- 五套可复现实验：Rook Ceph、Longhorn、Mayastor、Piraeus 和公有云盘。

## 为什么需要它

`emptyDir` 随 Pod 消失；`hostPath` 和 localPV 把数据绑在节点上，Pod 漂到别的节点就看不到；NFS 虽然能跨节点，但所有读写都经过一台服务器，性能和可用性都有单点。块存储把一块「像本地磁盘一样的设备」通过网络暴露给节点，由存储系统在后台做副本、故障切换和快照。

块存储只解决「一块盘」的问题，不解决多 Pod 同时写同一目录的问题。需要 `ReadWriteMany` 时，应该用 CephFS、NFS 或 Longhorn 的 share-manager，而不是硬把块设备挂给多个写者。

## 核心概念

### 块、文件、对象

| 类型 | 暴露方式 | 典型接口 | Kubernetes 访问模式 |
| --- | --- | --- | --- |
| 块存储 | 一块块设备，格式化成 ext4/xfs | RBD、iSCSI、NVMe-oF、云盘 | `ReadWriteOnce` / `ReadWriteOncePod` |
| 文件存储 | POSIX 目录，多节点可同时挂载 | CephFS、NFS、SMB | `ReadWriteMany` |
| 对象存储 | HTTP API，按对象读写 | S3、OSS、COS | 不作为 PV，应用直接用 SDK |

### 从 PVC 到 Pod 的数据路径

<StepRows
  title="块存储从 PVC 到 Pod 的数据路径"
  :steps="[
    'PVC<br/>ReadWriteOnce|frontend',
    'CSI controller<br/>CreateVolume|backend',
    '分布式卷<br/>3 副本|database',
    'CSI node<br/>attach · stage|cloud',
    '文件系统<br/>ext4 / xfs|security',
    'Pod<br/>挂载点|backend',
  ]"
  :per-row="3"
/>

> 图：PVC 触发 CSI 创建分布式卷；卷 attach 到 Pod 所在节点后，kubelet 格式化成文件系统并挂载进容器。

CSI 把「创建卷」和「挂载卷」拆成两组组件：controller 负责调用存储 API，node 插件负责在节点上 attach、stage、mount。块设备只能被一个节点 attach（RWO），所以有状态服务通常配合 StatefulSet 使用。

### 复制、故障域与一致性

分布式块存储的核心在「写一份，后台复制多份」，「把盘连起来」只是第一步：

- **同步复制**：写请求要等多数副本确认才返回，延迟高但故障切换不丢数据，Ceph、Longhorn、Mayastor、DRBD 默认都走这条。
- **异步复制**：先写主副本，再后台复制，延迟低，但主副本损坏可能丢最近的数据。
- **故障域**：副本要分散到不同节点、机架或可用区；三个副本全在同一台机器上，等于没有副本。
- **Quorum**：Ceph 的 MON、Longhorn 的 engine、DRBD 的 quorum 都要求多数派在线；少于多数派时，存储会拒绝写入，避免脑裂。

### 快照、克隆与扩容

| 能力 | 作用 | 依赖 |
| --- | --- | --- |
| 快照 | 某一时刻的只读视图，用于回滚 | `VolumeSnapshotClass` + CSI 支持 |
| 克隆 | 从快照/卷快速创建新卷 | CSI `CloneVolume` 或存储侧克隆 |
| 扩容 | 在线增大 PVC | StorageClass `allowVolumeExpansion: true` + 文件系统支持 |
| 备份 | 把快照推到对象存储/NFS，跨集群恢复 | Velero、Longhorn backup target、Ceph RBD mirror |

快照不是备份：快照和卷通常在同一套副本里，集群整体损坏时一起丢失。生产上至少要把快照定期导出到对象存储，并做一次恢复演练。

### 常见方案对比

| 方案 | 数据位置 | 复制方式 | 典型场景 |
| --- | --- | --- | --- |
| Ceph RBD | 独立 Ceph 集群的 OSD | CRUSH + 副本/纠删码 | 大规模自建、块/文件/对象统一 |
| Longhorn | 节点本地盘 | 卷级 3 副本 + iSCSI | 中小集群、边缘、云上自建 |
| OpenEBS Mayastor | 节点本地 NVMe/SSD | NVMe-oF + 多副本 | 低延迟、云原生、需要本地性能 |
| Piraeus/LINSTOR | 节点本地盘 | DRBD 同步复制 | 已有 DRBD 经验、Linux 内核态复制 |
| 公有云盘 | 云厂商分布式存储 | 云厂商多副本 | 不想自建存储团队 |

## 自建块存储

### Ceph RBD

Ceph 把数据切成对象，经 CRUSH 映射到 PG，再落到多个 OSD。RBD 是 Ceph 的块接口：一个 RBD image 就是一块虚拟磁盘，`ceph-csi` 负责把 image 映射成节点上的块设备。

```mermaid
%% title: Ceph RBD 的写入路径
flowchart TB
  pvc["PVC<br/>ceph-block"]:::frontend
  csi["ceph-csi RBD<br/>CreateVolume"]:::backend
  img[("RBD image<br/>ceph-blockpool")]:::database
  pg["PG<br/>CRUSH 映射"]:::security
  osd[("OSD ×3<br/>每节点一块盘")]:::database
  mon["MON ×3<br/>集群地图"]:::cloud
  mgr["MGR<br/>指标与编排"]:::cloud

  pvc --> csi
  csi --> img
  img --> pg
  pg --> osd
  mon -.->|"认证与映射"| csi
  mgr -.->|"状态"| osd
```

> 图：RBD image 被切成对象，CRUSH 决定每个对象落在哪些 OSD；MON 维护集群地图，MGR 提供指标和管理接口。

最小 PVC：

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-ceph-rbd
spec:
  storageClassName: ceph-block
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 2Gi
---
apiVersion: v1
kind: Pod
metadata:
  name: ceph-rbd-demo
spec:
  containers:
    - name: redis
      image: redis:7-alpine
      volumeMounts:
        - {name: data, mountPath: /data}
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: pvc-ceph-rbd
```

完整 Rook 安装、三节点空闲磁盘准备和验证命令见 [Ceph 与 Longhorn 存储实践](storage-ceph-longhorn)。实验文件在 [`labs/platform/storage-ceph-longhorn/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/storage-ceph-longhorn)。

### Longhorn

Longhorn 不依赖外部存储集群，直接把每个节点的本地盘切成 replica，卷由「一个 engine + N 个 replica」组成，engine 通过 iSCSI 把块设备暴露给节点。

```mermaid
%% title: Longhorn 卷的 engine 与 replica
flowchart TB
  pvc["PVC<br/>longhorn"]:::frontend
  csi["Longhorn CSI<br/>provisioner"]:::backend
  eng["Engine<br/>每卷一个"]:::security
  rep[("Replica ×3<br/>节点本地盘")]:::database
  node["Pod 所在节点<br/>iSCSI initiator"]:::cloud
  pod["Pod<br/>/data"]:::backend
  mgr["longhorn-manager<br/>调度与生命周期"]:::cloud

  pvc --> csi
  csi --> eng
  eng -->|"同步写"| rep
  eng -.->|"iSCSI"| node
  node --> pod
  mgr -.->|"创建/重建"| eng
```

最小 PVC：

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-longhorn
spec:
  storageClassName: longhorn
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 2Gi
```

3 副本、快照、备份和 UI 的完整实验见 [Longhorn：分布式块存储](longhorn) 与 [Ceph 与 Longhorn 存储实践](storage-ceph-longhorn)。

### OpenEBS Mayastor

Mayastor 是 OpenEBS 的复制块引擎：`io-engine` 直接管理节点上的 NVMe/SSD，通过 NVMe-oF 把卷暴露给节点，副本之间走网络同步。它把数据面放在用户态，并用 hugepages 做 I/O 缓冲，适合追求本地 NVMe 性能的集群。

```mermaid
%% title: Mayastor 的 NVMe-oF 数据面
flowchart TB
  pvc["PVC<br/>mayastor-3"]:::frontend
  csi["Mayastor CSI<br/>CreateVolume"]:::backend
  ctrl["Control plane<br/>Core Agent"]:::cloud
  tgt["io-engine target<br/>NVMe-oF"]:::security
  hp["Hugepages<br/>2Mi 缓冲"]:::messagebus
  disk[("节点本地<br/>NVMe / SSD")]:::database

  pvc --> csi
  csi --> tgt
  ctrl -.->|"调度副本"| tgt
  tgt --> hp
  hp --> disk
```

> 图：CSI 创建卷后，control plane 在节点上调度 io-engine；数据经 NVMe-oF 进入 target，再由 hugepages 缓冲落到本地盘。

前置条件比较硬：

- 至少 3 个节点，每个节点 2 CPU、2GiB 内存起步。
- 每个节点预留 2Mi hugepages（示例 1024 个，约 2GiB）。
- 加载 `nvme-tcp` 内核模块；节点之间开放 NVMe-oF 端口。
- kind/Colima 这类容器节点通常不满足 hugepages 与内核模块要求，建议用 3 台虚拟机或裸金属。

安装 OpenEBS 并只启用 Mayastor：

```bash
helm repo add openebs https://openebs.github.io/openebs && helm repo update
```

```bash
helm upgrade --install openebs openebs/openebs --version 4.6.2 -n openebs --create-namespace \
  --set engines.local.lvm.enabled=false \
  --set engines.local.zfs.enabled=false \
  --set engines.replicated.mayastor.enabled=true
```

```bash
kubectl -n openebs get pods
kubectl get sc
```

创建三副本 StorageClass 和 PVC：

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: mayastor-3
provisioner: io.openebs.csi-mayastor
parameters:
  repl: "3"
  protocol: nvmf
  thin: "true"
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
reclaimPolicy: Delete
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-mayastor
spec:
  storageClassName: mayastor-3
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 2Gi
```

完整 Pod 与压测命令见 [`labs/platform/distributed-block-storage/mayastor-pvc-pod.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/platform/distributed-block-storage/mayastor-pvc-pod.yaml)。

### Piraeus / LINSTOR

Piraeus 把 LINSTOR 和 DRBD 带到 Kubernetes：LINSTOR controller 管理卷和副本位置，每个节点上的 satellite 管理本地盘，DRBD 在内核态做同步复制，CSI 负责把 DRBD 设备挂进 Pod。

```mermaid
%% title: Piraeus 的 LINSTOR 与 DRBD
flowchart TB
  pvc["PVC<br/>piraeus-3"]:::frontend
  csi["LINSTOR CSI<br/>provisioner"]:::backend
  ctrl["LINSTOR Controller<br/>卷与副本编排"]:::cloud
  sat["Satellite<br/>每节点"]:::security
  drbd[("DRBD 复制<br/>3 副本")]:::database
  disk[("LVM / 本地盘")]:::database

  pvc --> csi
  csi --> ctrl
  ctrl --> sat
  sat --> drbd
  drbd --> disk
```

> 图：CSI 调 LINSTOR 创建资源，controller 把副本放到不同节点的 satellite；DRBD 在内核里同步块写。

前置条件：每个节点加载 `drbd` 内核模块，并准备一个 LVM 卷组（示例 `vg1`）。kind/容器节点没有 DRBD 内核模块，这个实验只能跑在虚拟机或裸金属上。

```bash
kubectl apply --server-side \
  -f https://github.com/piraeusdatastore/piraeus-operator/releases/download/v2.12.1/manifest.yaml
kubectl -n piraeus-datastore wait --for=condition=Available deploy/piraeus-operator-controller-manager --timeout=180s
```

```bash
kubectl apply -f labs/platform/distributed-block-storage/piraeus-linstorcluster.yaml
kubectl -n piraeus-datastore get pods
kubectl apply -f labs/platform/distributed-block-storage/piraeus-storageclass.yaml
```

StorageClass 的关键参数：

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: piraeus-3
provisioner: linstor.csi.linbit.com
parameters:
  linstor.csi.linbit.com/storagePool: pool1
  linstor.csi.linbit.com/placementCount: "3"
  linstor.csi.linbit.com/autoPlace: "3"
  linstor.csi.linbit.com/resourceGroup: piraeus-3
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

## 公有云块存储

云盘把「分布式块存储」做成托管服务：你只创建 PVC，CSI 调云 API 创建一块盘，再 attach 到节点。区别主要在 provisioner、参数和拓扑约束。

| 云 | CSI provisioner | 常用类型 | 拓扑 |
| --- | --- | --- | --- |
| AWS EBS | `ebs.csi.aws.com` | `gp3`、`io2` | 可用区 |
| GCP PD | `pd.csi.storage.gke.io` | `pd-ssd`、`pd-balanced` | 可用区 |
| Azure Disk | `disk.csi.azure.com` | `Premium_LRS`、`StandardSSD_LRS` | 可用区 |
| 阿里云 ESSD | `diskplugin.csi.alibabacloud.com` | `cloud_essd` | 可用区 |

<StepRows
  title="公有云块存储的创建与挂载"
  :steps="[
    'PVC<br/>ReadWriteOnce|frontend',
    '云 CSI controller<br/>CreateVolume|backend',
    '云 API<br/>创建云盘|cloud',
    'EBS / PD / Disk<br/>可用区卷|database',
    '节点<br/>attach + stage|cloud',
    '文件系统<br/>ext4 / xfs|security',
    'Pod<br/>/data|backend',
  ]"
  :per-row="4"
/>

### AWS EBS

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: ebs-gp3
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
  fsType: ext4
  encrypted: "true"
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
reclaimPolicy: Delete
```

### GCP Persistent Disk

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: gce-pd-ssd
provisioner: pd.csi.storage.gke.io
parameters:
  type: pd-ssd
  replication-type: none
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

### Azure Disk

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: azure-disk-premium
provisioner: disk.csi.azure.com
parameters:
  skuName: Premium_LRS
  kind: Managed
  cachingMode: ReadOnly
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

### 阿里云 ESSD

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: aliyun-essd
provisioner: diskplugin.csi.alibabacloud.com
parameters:
  type: cloud_essd
  fsType: ext4
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

云盘实验不需要自建存储，但需要对应云账号和 CSI 插件：

```bash
# EKS：安装 EBS CSI add-on 后
kubectl apply -f labs/platform/distributed-block-storage/aws-ebs-gp3-storageclass.yaml
kubectl apply -f labs/platform/distributed-block-storage/cloud-pvc-pod.yaml
```

`cloud-pvc-pod.yaml` 默认使用 `ebs-gp3`；换 GCP/Azure/阿里云时只改 `storageClassName`。云上重点验证三件事：

```bash
kubectl get pvc -w
kubectl get pod -o wide
kubectl exec mayastor-demo -- df -h /data
```

- 卷和 Pod 是否在同一可用区（`WaitForFirstConsumer` 会保证）。
- 节点是否有 attach 数量上限（EBS 每个节点有挂载上限）。
- 加密、快照、扩容是否在 StorageClass/云侧开启。

## 动手实验

### 实验一：Rook Ceph RBD

按 [Ceph 与 Longhorn 存储实践](storage-ceph-longhorn) 的实验一执行：准备三块空闲磁盘，安装 Rook Operator 与 CephCluster，等待 `ceph status` 为 `HEALTH_OK`，再 apply `ceph-rbd-pvc-pod.yaml`。

```bash
kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph status
kubectl get pvc pvc-ceph-rbd
kubectl exec ceph-rbd-demo -- sh -c 'echo hello > /data/a; cat /data/a'
```

### 实验二：Longhorn

按 [Longhorn](longhorn) 安装，创建一个 3 副本 StorageClass，apply `longhorn-pvc-pod.yaml`，然后在 Longhorn UI 里观察 replica 分布；删掉一个 replica 所在节点，确认卷进入 degraded 后自动重建。

### 实验三：Mayastor 三副本卷

1. 三台节点配置 hugepages 和 `nvme-tcp`。
2. 安装 OpenEBS（只启用 Mayastor）。
3. apply `mayastor-storageclass.yaml` 和 `mayastor-pvc-pod.yaml`。
4. 在 Pod 里写 256MiB 数据，删掉一个 io-engine Pod，观察 PVC 仍可读写、副本自动重建。

```bash
kubectl apply -f labs/platform/distributed-block-storage/mayastor-storageclass.yaml
kubectl apply -f labs/platform/distributed-block-storage/mayastor-pvc-pod.yaml
kubectl wait --for=condition=Ready pod/mayastor-demo --timeout=180s
kubectl exec mayastor-demo -- df -h /data
kubectl exec mayastor-demo -- dd if=/dev/zero of=/data/bench bs=1M count=256
```

### 实验四：Piraeus/DRBD

前提是节点有 `drbd` 内核模块和 LVM 卷组 `vg1`：

```bash
sudo modprobe drbd
cat /proc/drbd
sudo vgs vg1
```

然后安装 Piraeus Operator、apply `piraeus-linstorcluster.yaml`、`piraeus-storageclass.yaml` 和 `piraeus-pvc-pod.yaml`，用 `kubectl exec piraeus-demo -- cat /data/hello` 验证。

### 实验五：公有云盘

选一个云，安装对应 CSI 插件，apply 对应 StorageClass，再创建 PVC/Pod。重点检查：

```bash
kubectl get pvc -o wide
kubectl describe pvc <name> | grep -E 'Provisioner|Zone|Events'
kubectl get events --sort-by=.lastTimestamp | tail -20
```

## 排错表

| 现象 | 常见原因 | 处理 |
| --- | --- | --- |
| PVC 一直 Pending | provisioner 未安装、StorageClass 名字错、容量不足 | `kubectl describe pvc` 看 Events；`kubectl get sc` 确认 |
| Pod 卡 ContainerCreating | attach 失败、iSCSI/NVMe 未安装、跨可用区 | `kubectl describe pod`；节点装 `open-iscsi`/`nvme-cli` |
| 多节点同时挂载失败 | 块卷是 RWO，被另一个节点占用 | 删掉旧 Pod/VolumeAttachment，或改用 RWX 文件存储 |
| 副本一直 degraded | 节点离线、磁盘满、副本无法调度 | 看存储控制台/CR；释放空间或加节点 |
| 扩容后文件系统没变大 | 只扩了块设备，没扩文件系统 | 重启 Pod 或 `resize2fs`/`xfs_growfs` |
| 云盘 attach 上限 | 节点挂载盘数量到顶 | 换更大规格节点，或减少小盘数量 |

## 选型建议

- **中小自建集群**：Longhorn 最省心，3 副本 + 快照 + UI，代价是 iSCSI 与本地盘依赖。
- **大规模、块/文件/对象都要**：Ceph，运维成本高，但生态最完整。
- **低延迟本地 NVMe**：Mayastor，前提是节点能配 hugepages 与 NVMe-oF。
- **已有 DRBD/内核态复制经验**：Piraeus/LINSTOR。
- **公有云**：优先用云厂商 CSI + 托管盘，不要自己在云主机上再搭一套 Ceph，除非有明确的成本/合规理由。

## 小结

分布式块存储解决的是「一块盘怎么在多个节点之间安全地漂移」。记住三件事：副本要跨故障域、快照不等于备份、块卷默认只能一个节点写。先选故障域和复制方式，再选具体产品；YAML 只是最后一步。

## 延伸阅读

- [Ceph 与 Longhorn 存储实践](storage-ceph-longhorn)
- [Longhorn：分布式块存储](longhorn)
- [存储扩展：OpenEBS、NFS CSI 与 MinIO](storage-addons)
- [存储选型速查](storage-quickref)
- [Rook 文档](https://rook.io/docs/rook/latest/)
- [OpenEBS 文档](https://openebs.io/docs/)
- [Piraeus Operator](https://piraeus.io/)
