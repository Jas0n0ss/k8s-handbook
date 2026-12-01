---
level: "L3 · 平台"
difficulty: "进阶"
duration: "100 分钟"
prereq: "PV/PVC、StorageClass 与 CSI 基础"
---

# Ceph 与 Longhorn 存储实践

> 前几章的存储还停留在 emptyDir、hostPath 与 NFS：要么数据随 Pod 消失，要么被钉死在一台机器上。真正有状态的服务需要的是「一块能在节点间漂移的块设备」或「一个多节点可写的共享文件系统」。本章用 Ceph 的 RBD/CephFS 讲清分布式存储的接法，再用 Longhorn 演示如何在集群内部自己造出带副本的块存储。

## 你将学到

- Ceph 的 RBD 与 CephFS 在 Kubernetes 中各自解决什么问题，字段怎么落到 PV 上。
- 为什么原书的 in-tree `rbd`/`cephfs` 清单在 v1.31 上跑不起来，CSI 写法长什么样。
- Longhorn 的 manager、engine、replica 分工，以及副本、快照、动态供给的完整链路。
- Ceph、Longhorn、OpenEBS、NFS CSI 的选型边界。

## 为什么需要它

存储方案的分水岭是「数据放在哪」。hostPath 与 localPV 把数据绑在节点上，Pod 漂移就看不到；NFS 把数据集中到一台服务器，性能与可用性都押在那一台上。Ceph 用 CRUSH 把数据分散到整个存储集群，同时提供块（RBD）、文件（CephFS）、对象（RGW）三种接口；Longhorn 则反过来，把每个节点的本地磁盘聚合成带副本的块存储，不依赖外部存储集群。原书这一章是存储卷的总览，本站把基础卷类型放在[存储与持久化](../core/storage)，本章只处理分布式存储的两条主线；OpenEBS 与 NFS CSI 在[存储扩展](storage-addons)中。

## 核心概念

### Ceph 的三种接口

RBD 是块设备，挂进容器后是一个格式化成 xfs/ext4 的磁盘，只支持 `ReadWriteOnce`；CephFS 是 POSIX 文件系统，多个节点可以同时挂载，支持 `ReadWriteMany`；RGW 提供 S3 兼容的对象接口，用在备份与数据湖。三者的元数据都由 monitor 集群维护，数据落在 OSD 上。

PV 里的关键字段对应关系是：`monitors` 指向 monitor 地址，`pool` 是存储池，`image` 是 RBD 块设备名，`user` + `keyring` 是认证凭据，`fsType` 决定挂载时格式化成什么文件系统。CephFS 多一个 `path`，指定挂载文件系统里的哪个子目录。

### in-tree 已移除：v1.31 必须走 CSI

原书的 `pv-rbd-demo.yaml`、`volumes-rbd-demo.yaml`、`volumes-cephfs-demo.yaml`、`storageclass-rbd-demo.yaml` 全部使用 in-tree 插件（`rbd`、`cephfs`、`kubernetes.io/rbd`）。这两个插件在 Kubernetes v1.31 被移除，`rbd` 与 `cephfs` 卷类型随之失效，Pod 会卡在挂载阶段。

替代方案是 [ceph-csi](https://github.com/ceph/ceph-csi)：controller 侧提供 `rbd.csi.ceph.com` 与 `cephfs.csi.ceph.com` 两个 provisioner，node 侧以 DaemonSet 常驻。认证不再依赖节点上的 keyring 文件，而是通过 Secret 传递，`clusterID` 用 Ceph 集群的 fsid。

| 原书文件 | 内容 | v1.31 可用性 |
| --- | --- | --- |
| `pv-rbd-demo.yaml` | in-tree RBD PV | 不可用，改 CSI PV |
| `volumes-rbd-demo.yaml` | Pod 内联 `rbd` | 不可用 |
| `volumes-cephfs-demo.yaml` | Pod 内联 `cephfs` | 不可用 |
| `storageclass-rbd-demo.yaml` | `kubernetes.io/rbd` | 不可用，改 `rbd.csi.ceph.com` |
| `pvc-dyn-longhorn-demo.yaml` / `volumes-pvc-longhorn-demo.yaml` | Longhorn 动态 PVC 与其 Pod | 可用 |
| `longhorn.yaml` | v1.0.1 部署清单 | CRD 为 `apiextensions/v1beta1`，不可 apply |

### Longhorn 架构

Longhorn 把每个节点的本地磁盘切成副本，卷由「一个 engine + N 个 replica」组成，engine 通过 iSCSI 把块设备暴露给节点，kubelet 再把它挂进 Pod。

```mermaid
%% title: Longhorn 卷的组成
flowchart LR
  subgraph L_k8s["Kubernetes"]
    pvc("<b>PVC</b>"):::frontend
    pod("<b>Pod</b>"):::frontend
  end
  subgraph L_lh["Longhorn"]
    p("<b>CSI<br/>provisioner</b>"):::backend
    m("<b>longhorn-manager</b><br/>DaemonSet"):::backend
    v("<b>Volume CR</b>"):::messagebus
    e("<b>Engine</b><br/>每卷一个"):::security
  end
  subgraph L_rep["副本（分布在不同节点）"]
    r1[("<b>Replica A</b>")]:::database
    r2[("<b>Replica B</b>")]:::database
    r3[("<b>Replica C</b>")]:::database
  end
  pvc --> p
  p --> m
  m --> v
  v --> e
  e -- "同步写" --> r1
  e --> r2
  e --> r3
  e -. "块设备" .-> pod
```

> 图：PVC 触发 provisioner 建 Volume CR，manager 在节点上调度 engine 与 replica，engine 把块设备暴露给 Pod 所在节点。

`longhorn-manager` 是 DaemonSet，负责调度与生命周期；每个节点还有 `instance-manager`，真正跑 engine 与 replica 进程；`longhorn-ui` 只读展示与运维操作；`longhorn-driver-deployer` 负责安装 CSI 组件。副本数是 StorageClass 参数，`longhorn` 用 1（实验环境省空间），`lh3replicas` 用 3。

### 副本、快照与备份

副本保证「节点坏了数据还在」：3 副本时允许 1 个节点离线，卷进入 degraded 状态并在新节点重建副本。快照保证「误删能回滚」：快照是卷在某一时刻的只读视图，存在同一个卷的副本里，节点整体损坏时快照也没了。备份才解决「集群级灾难」：先把快照推到外部 backup target（S3 或 NFS），恢复时从 backup 重建。三者对应三个对象：`VolumeSnapshotClass` 声明用哪个驱动做快照，`VolumeSnapshot` 引用 PVC 发起快照，`Backup`/`backup target` 负责离群存储。Longhorn 还支持 `recurringJobs`，在 StorageClass 里用 JSON 声明定时快照与备份，不必依赖外部 CronJob。

### 动态供给与对比

动态供给的链路是：PVC 指定 StorageClass → provisioner 调 `CreateVolume` → Longhorn 建 Volume CR → manager 调度 replica → engine 就绪后 PV 绑定 → Pod 调度到节点时 attach 并挂载。`WaitForFirstConsumer` 对 Longhorn 不是必须的，因为副本可以落在任意节点，但本地盘方案（OpenEBS localpv）必须用它。

| 维度 | Longhorn | Ceph RBD/CephFS | OpenEBS | NFS CSI |
| --- | --- | --- | --- | --- |
| 数据位置 | 节点本地盘 + 副本 | 独立存储集群 | 节点本地 | 集中式 NFS |
| 复制 | 卷级副本 | CRUSH + 副本/纠删码 | 依引擎 | 无 |
| RWX | 通过 share-manager | CephFS 原生 | 弱 | 原生 |
| 运维成本 | 低，集群内自洽 | 高，需专职存储运维 | 中 | 低 |

## 动手实验

**环境**：至少 3 个工作节点；实验一要求每个节点有一块**未分区、未格式化**的空闲磁盘，实验二要求每个节点安装并启动 `open-iscsi`。清单位于 [`labs/platform/storage-ceph-longhorn/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/storage-ceph-longhorn)。

```bash
cd k8s-handbook/labs/platform/storage-ceph-longhorn
```

### 实验一：用 Rook 在集群内部署 Ceph 并使用 RBD

**目标**：不依赖外部 Ceph 集群，用 Rook Operator 在 Kubernetes 节点上搭一个 3 副本 Ceph，并通过 `ceph-block` StorageClass 动态创建 RBD 卷。

**步骤 1 · 确认空闲磁盘**

在每个工作节点上：

```bash
lsblk -f
```

```text
NAME   FSTYPE   FSVER LABEL UUID                                 FSAVAIL FSUSE% MOUNTPOINTS
sda
├─sda1 ext4     1.0         7e3c...                                  31G    21% /
sdb
```

`sdb` 没有 `FSTYPE`、没有分区，Rook 才会使用它。虚拟机上可以直接给每台加一块 20 GB 的磁盘。

**步骤 2 · 安装 Rook Operator**

```bash
helm repo add rook-release https://charts.rook.io/release && helm repo update
```

```bash
helm upgrade --install rook-ceph rook-release/rook-ceph -n rook-ceph --create-namespace --version v1.21.3
```

```bash
kubectl -n rook-ceph rollout status deploy/rook-ceph-operator
```

**步骤 3 · 创建 Ceph 集群**

```yaml [rook-cluster-values.yaml]
# Rook 管理的 Ceph 集群：3 个 mon，使用每个节点上所有未格式化的空闲磁盘
# helm upgrade --install rook-ceph-cluster rook-release/rook-ceph-cluster -n rook-ceph -f rook-cluster-values.yaml
operatorNamespace: rook-ceph
toolbox:
  enabled: true          # 带 ceph 命令行的调试 Pod
cephClusterSpec:
  mon:
    count: 3
  mgr:
    count: 1
  dashboard:
    enabled: true
  storage:
    useAllNodes: true
    useAllDevices: true  # 只会使用没有分区和文件系统的空闲磁盘
cephBlockPools:
  - name: ceph-blockpool
    spec:
      failureDomain: host
      replicated:
        size: 3
    storageClass:
      enabled: true
      name: ceph-block
      isDefault: false
      reclaimPolicy: Delete
      allowVolumeExpansion: true
      parameters:
        imageFormat: "2"
        imageFeatures: layering
        csi.storage.k8s.io/provisioner-secret-name: rook-csi-rbd-provisioner
        csi.storage.k8s.io/provisioner-secret-namespace: rook-ceph
        csi.storage.k8s.io/controller-expand-secret-name: rook-csi-rbd-provisioner
        csi.storage.k8s.io/controller-expand-secret-namespace: rook-ceph
        csi.storage.k8s.io/node-stage-secret-name: rook-csi-rbd-node
        csi.storage.k8s.io/node-stage-secret-namespace: rook-ceph
        csi.storage.k8s.io/fstype: ext4
cephFileSystems: []
cephObjectStores: []
```

```bash
helm upgrade --install rook-ceph-cluster rook-release/rook-ceph-cluster -n rook-ceph --version 1.21.3 -f rook-cluster-values.yaml
```

Operator 会依次启动 mon、mgr，再为每块空闲磁盘创建一个 OSD，整个过程约 5～10 分钟：

```bash
kubectl -n rook-ceph get cephcluster -w
```

```text
NAME        DATADIRHOSTPATH   MONCOUNT   AGE   PHASE         MESSAGE                        HEALTH        EXTERNAL
rook-ceph   /var/lib/rook     3          2m    Progressing   Configuring Ceph Mons
rook-ceph   /var/lib/rook     3          8m    Ready         Cluster created successfully   HEALTH_OK     false
```

```bash
kubectl -n rook-ceph exec deploy/rook-ceph-tools -- ceph status
```

```text
  cluster:
    id:     4c0f8e2a-...
    health: HEALTH_OK

  services:
    mon: 3 daemons, quorum a,b,c (age 5m)
    mgr: a(active, since 4m)
    osd: 3 osds: 3 up (since 3m), 3 in (since 3m)

  data:
    pools:   2 pools, 33 pgs
    usage:   82 MiB used, 60 GiB / 60 GiB avail
```

**步骤 4 · 动态创建 RBD 卷**

```yaml [ceph-rbd-pvc-pod.yaml]
# 使用 Rook 创建的 ceph-block StorageClass 动态申请 RBD 卷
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

```bash
kubectl apply -f ceph-rbd-pvc-pod.yaml && kubectl wait --for=condition=Ready pod/ceph-rbd-demo --timeout=180s
```

```bash
kubectl exec ceph-rbd-demo -- df -hT /data
```

```text
Filesystem           Type   Size      Used Available Use% Mounted on
/dev/rbd0            ext4   1.9G     24.0K      1.9G   0% /data
```

Pod 里看到的是一块块设备 `/dev/rbd0`。在 Ceph 里找到对应的镜像：

```bash
kubectl -n rook-ceph exec deploy/rook-ceph-tools -- rbd ls ceph-blockpool
```

```text
csi-vol-6a7b8c9d-1e2f-4a3b-8c4d-5e6f7a8b9c0d
```

**进阶：挂载外部 Ceph 中已有的 RBD 镜像（静态卷）**

已有独立的 Ceph 集群、并部署了 ceph-csi 时，可以把一个已存在的镜像直接做成 PV：

**静态卷步骤 1 · 建 Secret 与 PV**

```yaml [ceph-rbd-pv.yaml]
apiVersion: v1
kind: Secret
metadata: {name: ceph-rbd-secret, namespace: default}
stringData:
  userID: kube
  userKey: AQB3xWljAAAAABAA...==
---
apiVersion: v1
kind: PersistentVolume
metadata: {name: pv-rbd-demo}
spec:
  capacity: {storage: 2Gi}
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  csi:
    driver: rbd.csi.ceph.com
    volumeHandle: kube/pv-test
    volumeAttributes: {clusterID: 4c0f..., pool: kube, staticVolume: "true"}
    nodeStageSecretRef: {name: ceph-rbd-secret, namespace: default}
```

::: tip 静态 PV 的三个关键字段
`volumeHandle` 是 `<pool>/<image>`；`staticVolume: "true"` 表示复用已有镜像；`nodeStageSecretRef` 取代节点 keyring，Secret 需与 PV 同命名空间或显式写 namespace。
:::

**静态卷步骤 2 · 建 PVC 与 Pod**

```yaml [ceph-rbd-claim.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: pvc-rbd-demo}
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: ""
  volumeName: pv-rbd-demo
  resources: {requests: {storage: 2Gi}}
---
apiVersion: v1
kind: Pod
metadata: {name: volumes-rbd-demo}
spec:
  containers:
  - name: redis
    image: redis:alpine
    volumeMounts: [{mountPath: /data, name: redis-rbd-vol}]
  volumes:
  - name: redis-rbd-vol
    persistentVolumeClaim: {claimName: pvc-rbd-demo}
```

`storageClassName: ""` 是静态绑定的关键：留空表示「不参与动态供给」，直接按 `volumeName` 绑定。写 `storageClassName` 又写错名字，PVC 会一直 Pending。

**静态卷步骤 3 · 验证挂载与访问模式**

```bash
kubectl apply -f ceph-rbd-pv.yaml -f ceph-rbd-claim.yaml
kubectl get pv,pvc
kubectl exec volumes-rbd-demo -- sh -c 'df -hT /data; echo ok > /data/probe.txt'
```

`kubectl get pv` 应显示 `Bound`，`df -T` 应显示 `xfs` 或 `ext4`。RWO 表示同一时刻只能被一个节点挂载：把 Pod 调度到另一节点会卡在 `Multi-Attach error`，这正是块设备的边界。


### 实验二：Longhorn 部署、动态 PVC、快照与恢复

**前置**：所有节点安装 `open-iscsi` 并启动 `iscsid`。完整的安装与 UI 配置见 [Longhorn 实战](./longhorn)；原书的 `longhorn.yaml`（v1.0.1）使用已删除的 `apiextensions/v1beta1`，在当前版本上无法 apply，这里用 Helm。

**步骤 5 · 安装 Longhorn**

```bash
helm repo add longhorn https://charts.longhorn.io && helm repo update
```

```bash
helm upgrade --install longhorn longhorn/longhorn -n longhorn-system --create-namespace --set defaultSettings.defaultReplicaCount=3
```

```bash
kubectl -n longhorn-system rollout status ds/longhorn-manager && kubectl get sc longhorn
```

```text
NAME                 PROVISIONER          RECLAIMPOLICY   VOLUMEBINDINGMODE   ALLOWVOLUMEEXPANSION   AGE
longhorn (default)   driver.longhorn.io   Delete          Immediate           true                   2m
```

Longhorn chart 默认把自己设为默认 StorageClass；如果集群已有默认的 local-path，两个默认会导致不写 `storageClassName` 的 PVC 行为不确定，去掉其中一个的默认标记：

```bash
kubectl patch storageclass longhorn -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"false"}}}'
```

**步骤 6 · 动态 PVC 与副本分布**

```yaml [longhorn-pvc-pod.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: pvc-dyn-longhorn-demo}
spec:
  storageClassName: longhorn
  accessModes: [ReadWriteOnce]
  resources: {requests: {storage: 2Gi}}
---
apiVersion: v1
kind: Pod
metadata: {name: volumes-pvc-longhorn-demo}
spec:
  containers:
  - name: redis
    image: redis:alpine
    volumeMounts: [{mountPath: /data, name: redis-data-vol}]
  volumes:
  - name: redis-data-vol
    persistentVolumeClaim: {claimName: pvc-dyn-longhorn-demo}
```

```bash
kubectl apply -f longhorn-pvc-pod.yaml && kubectl wait --for=condition=Ready pod/volumes-pvc-longhorn-demo --timeout=180s
```

```bash
kubectl -n longhorn-system get volumes.longhorn.io,replicas.longhorn.io -o wide
```

```text
NAME                                                        DATA ENGINE   STATE      ROBUSTNESS   SCHEDULED   SIZE         NODE       AGE
volume.longhorn.io/pvc-7c8d9e0f-...                         v1            attached   healthy                  2147483648   worker-2   40s

NAME                                                          DATA ENGINE   STATE     NODE       DISK        AGE
replica.longhorn.io/pvc-7c8d9e0f-...-r-1a2b3c4d               v1            running   worker-1   1f2e3d...   40s
replica.longhorn.io/pvc-7c8d9e0f-...-r-5e6f7a8b               v1            running   worker-2   1f2e3d...   40s
replica.longhorn.io/pvc-7c8d9e0f-...-r-9c0d1e2f               v1            running   worker-3   1f2e3d...   40s
```

一个卷、三个副本，分布在三个节点上。写入数据：

```bash
kubectl exec volumes-pvc-longhorn-demo -- sh -c 'echo v1 > /data/version.txt'
```

**步骤 7 · 安装快照 CRD 与控制器**

CSI 快照不是 Kubernetes 内置功能：需要 `VolumeSnapshot` 等 CRD 和一个 `snapshot-controller`。kubeadm 集群默认没有，Longhorn chart 也不会安装：

```bash
kubectl apply -k 'https://github.com/kubernetes-csi/external-snapshotter/client/config/crd?ref=v8.7.1'
```

```bash
kubectl apply -k 'https://github.com/kubernetes-csi/external-snapshotter/deploy/kubernetes/snapshot-controller?ref=v8.7.1'
```

```bash
kubectl get crd | grep snapshot.storage.k8s.io && kubectl -n kube-system get deploy snapshot-controller
```

```text
volumesnapshotclasses.snapshot.storage.k8s.io    2026-12-01T12:00:00Z
volumesnapshotcontents.snapshot.storage.k8s.io   2026-12-01T12:00:00Z
volumesnapshots.snapshot.storage.k8s.io          2026-12-01T12:00:00Z
NAME                  READY   UP-TO-DATE   AVAILABLE   AGE
snapshot-controller   2/2     2            2           20s
```

**步骤 8 · 快照与恢复**

```yaml [longhorn-snapshot.yaml]
# Longhorn 的 CSI 快照类与一次快照
# 前置：已安装 external-snapshotter 的 CRD 与 snapshot-controller（见文章步骤 6）
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshotClass
metadata:
  name: longhorn-snapshot
driver: driver.longhorn.io
deletionPolicy: Delete
parameters:
  type: snap            # snap：卷内快照；bak：备份到 Backup Target（S3/NFS）
---
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: pvc-dyn-longhorn-snap1
spec:
  volumeSnapshotClassName: longhorn-snapshot
  source:
    persistentVolumeClaimName: pvc-dyn-longhorn-demo
```

```bash
kubectl apply -f longhorn-snapshot.yaml
```

```bash
kubectl get volumesnapshot pvc-dyn-longhorn-snap1
```

```text
NAME                     READYTOUSE   SOURCEPVC               RESTORESIZE   SNAPSHOTCLASS       SNAPSHOTCONTENT                                    AGE
pvc-dyn-longhorn-snap1   true         pvc-dyn-longhorn-demo   2Gi           longhorn-snapshot   snapcontent-3d4e5f6a-...                           10s
```

快照之后修改原卷，模拟一次误操作：

```bash
kubectl exec volumes-pvc-longhorn-demo -- sh -c 'echo v2-broken > /data/version.txt; cat /data/version.txt'
```

```text
v2-broken
```

从快照恢复出一个新 PVC：

```yaml [longhorn-restore.yaml]
# 从快照恢复出一个新 PVC，并挂载到新 Pod 中检查数据
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-restored
spec:
  storageClassName: longhorn
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 2Gi
  dataSource:
    apiGroup: snapshot.storage.k8s.io
    kind: VolumeSnapshot
    name: pvc-dyn-longhorn-snap1
---
apiVersion: v1
kind: Pod
metadata:
  name: restored-reader
spec:
  containers:
    - name: reader
      image: busybox:1.36
      command: ["sh", "-c", "cat /data/version.txt; sleep 3600"]
      volumeMounts:
        - {name: data, mountPath: /data}
  volumes:
    - name: data
      persistentVolumeClaim:
        claimName: pvc-restored
```

```bash
kubectl apply -f longhorn-restore.yaml && kubectl wait --for=condition=Ready pod/restored-reader --timeout=180s
```

```bash
kubectl logs restored-reader
```

```text
v1
```

新卷里是快照时刻的内容。生产中恢复的做法是：从快照建新 PVC → 停应用 → 把应用指向新 PVC（或把数据拷回去）。

### 清理

```bash
kubectl delete -f longhorn-restore.yaml -f longhorn-snapshot.yaml -f longhorn-pvc-pod.yaml -f ceph-rbd-pvc-pod.yaml --ignore-not-found
```

Longhorn 和 Rook 都会在节点上留下数据，卸载需要按官方步骤进行（Longhorn 要先把 `deleting-confirmation-flag` 设为 true；Rook 要清理 `/var/lib/rook` 并抹掉磁盘），不再需要时参考 [Longhorn 卸载](https://longhorn.io/docs/latest/deploy/uninstall/) 和 [Rook 清理](https://rook.io/docs/rook/latest/Storage-Configuration/ceph-teardown/)。

### 验证清单

- [ ] `ceph status` 为 `HEALTH_OK`，`pvc-ceph-rbd` 为 `Bound`，Pod 内 `df -T` 显示 `/dev/rbd0`。
- [ ] Longhorn 的 Volume 有 3 个 Replica 且分布在 3 个节点，状态 `healthy`。
- [ ] 删除并重建 Pod 后，PVC 中的数据仍在。
- [ ] `VolumeSnapshot` 的 `readyToUse` 为 `true`，从快照恢复的 PVC 能挂载。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| PVC 一直 `Pending` | StorageClass 不存在，或 provisioner Pod 未就绪 | `kubectl describe pvc` 看事件；确认 ceph-csi/longhorn 的 controller |
| Pod `ContainerCreating`，事件里有 `rbd: map failed` | image features 与内核不匹配，或 pool 权限不足 | 核对 `imageFeatures: layering`；用 `rbd map` 在节点手工验证 |
| Longhorn Volume `degraded` | 某节点离线、磁盘满或 replica 重建中 | 查 `lhr` 状态与节点磁盘；恢复后自动重建 |
| Longhorn Pod 起不来，日志提示 iSCSI | 节点未装 `open-iscsi` 或 `iscsid` 未启动 | `systemctl enable --now iscsid`，装 `iscsi-initiator-utils` |

## 进阶挑战

1. 用 ceph-csi 的 `cephfs.csi.ceph.com` 建一个 RWX StorageClass，让两个副本同时写同一目录，观察文件锁与一致性。
2. 给 Longhorn 配 SeaweedFS（见 [Velero](./velero) 一章）作为 S3 backup target，用 `recurringJobs` 做「每天快照、每周备份」，再演练从 backup 恢复。
3. 对比 Longhorn 3 副本与 OpenEBS Mayastor 在随机写下的延迟与写放大，给出选型结论。

## 小结

- RBD 是块设备、CephFS 是共享文件系统，PV 字段与 CSI 的 `volumeAttributes` 一一对应；in-tree 的 `rbd`/`cephfs` 在 v1.31 已移除，生产必须用 ceph-csi，静态绑定靠 `storageClassName: ""` 加 `volumeName`。
- Longhorn 用 manager + engine + replica 在集群内部造块存储；选型看数据放在哪：有 Ceph 用 Ceph，没有外部存储要副本用 Longhorn，只要共享配置用 NFS CSI。

## 延伸阅读

- [ceph-csi](https://github.com/ceph/ceph-csi)
- [原书第 5 章代码](https://github.com/iKubernetes/Kubernetes_Advanced_Practical_2rd/tree/main/chapter5)
- 相关章节：[存储与持久化](../core/storage)、[存储扩展](storage-addons)
