---
level: "L3 · 平台"
difficulty: "进阶"
duration: "90 分钟"
prereq: "PV/PVC 与 StorageClass"
---

# 存储扩展：OpenEBS、NFS CSI 与 MinIO

> Pod 一重建，emptyDir 里的数据就没了；hostPath 又把数据钉死在某台机器上。生产集群需要的是动态供给、可快照、可扩容的持久卷。本章从 CSI 的 controller/node 分工讲起，依次落地 NFS CSI、OpenEBS 本地卷与 LVM 卷，最后用 MinIO 补上对象存储。

## 你将学到

- CSI 的 controller/node 分工与一次 PVC 绑定流程，OpenEBS 4.x/3.x 的差异及 hostpath、LVM 的边界。
- csi-driver-nfs 的部署方式与 `dnsPolicy` 坑，NFS StorageClass 的动态供给流程。
- MinIO 的单机与分布式部署、对象存储的典型场景，以及快照与扩容的验证方法。

## 为什么需要它

Kubernetes 的存储抽象只有三层：StorageClass 描述「怎么造卷」，PVC 描述「我要什么样的卷」，PV 是真正造出来的存储。静态供给要管理员手工建 PV，规模一大就不可维护；动态供给让 CSI 驱动在 PVC 出现时按参数自动创建 PV，这才是生产用法。

早期 in-tree 插件（如 `kubernetes.io/aws-ebs`）已全部迁出，v1.37 上新增能力只走 CSI。CSI 只定义 gRPC 接口，不定义实现，所以同样标 `ReadWriteMany`，NFS 能多节点同时写，LVM 本地卷只能单节点。

| 方案 | 访问模式 | 数据位置 | 快照 | 适用场景 |
| --- | --- | --- | --- | --- |
| hostPath / localpv | RWO | 节点本地目录 | 依驱动 | 单节点缓存、日志 |
| OpenEBS LVM | RWO | 节点上的 LVM 逻辑卷 | 支持 | 数据库、需要快照的有状态服务 |
| NFS CSI | RWX | 集中式 NFS Server | 支持 | 共享配置、多副本读写 |
| MinIO | S3 API | 对象桶 | 版本化 | 备份、数据湖、模型仓库 |

## 核心概念

### CSI 架构：controller 与 node

CSI 驱动分两组进程。controller 侧通常以 Deployment 运行，包含 `external-provisioner`、`external-attacher`、`external-resizer`、`external-snapshotter` 等 sidecar，它们监听 PV/PVC 事件，调用驱动实现的 `CreateVolume`、`ControllerPublishVolume`、`CreateSnapshot`。node 侧以 DaemonSet 运行，包含 `node-driver-registrar` 与驱动本体，负责在 kubelet 挂载时执行 `NodeStageVolume`、`NodePublishVolume`。

PVC 的绑定流程是：创建 PVC → provisioner 发现未绑定对象 → 调 `CreateVolume` → 建 PV 并绑定 → 创建 Pod → kubelet 在目标节点调 node 插件挂载。`volumeBindingMode: WaitForFirstConsumer` 把造卷推迟到调度之后，localpv 才知道该在哪台节点切空间。

```mermaid
%% title: CSI 动态供给与挂载
sequenceDiagram
  autonumber
  participant U as 用户
  participant A as API Server
  participant P as provisioner
  participant S as 存储系统
  participant N as node plugin
  U->>A: 创建 PVC
  A->>P: watch 到未绑定 PVC
  P->>S: CreateVolume
  S-->>P: 返回 volumeId
  P->>A: 创建 PV 并绑定
  U->>A: 创建 Pod
  A->>N: 调度后触发挂载
  N->>S: NodeStage / NodePublish
```

> 图：动态供给从 PVC 到挂载的调用顺序，controller 造卷，node 挂载。

### OpenEBS 4.x 与 3.x 的差异

OpenEBS 4.x 几乎完全重构，以 Helm umbrella chart 交付，引擎收敛为 local（hostpath、LVM、ZFS）与 replicated（Mayastor）；3.x 被称为 Legacy，localpv-provisioner、Jiva、cstor、LVM Operator 各自独立部署。两者不能原地升级。

| 维度 | OpenEBS 4.x | OpenEBS 3.x |
| --- | --- | --- |
| 交付方式 | Helm chart 或聚合 YAML | Operator / 单组件 YAML |
| 本地卷引擎 | hostpath、LVM、ZFS | hostpath、LVM |
| 复制卷引擎 | Mayastor | Jiva、cstor |
| Jiva | 不再提供 | 需要 iSCSI client |
| 典型安装 | `openebs-localpv-lvm-4.1.yaml` | `openebs-operator.yaml` |

仓库推荐 4.1 的一键安装：

```bash
kubectl apply -f https://raw.githubusercontent.com/iKubernetes/learning-k8s/master/OpenEBS/deployment/openebs-localpv-lvm-4.1.yaml
kubectl -n openebs get pods
```

也可以走 Helm，并按需关掉用不到的重型引擎：

```bash
helm repo add openebs https://openebs.github.io/openebs
helm repo update
helm install openebs --namespace openebs openebs/openebs \
  --set engines.replicated.mayastor.enabled=false \
  --set engines.local.zfs.enabled=false \
  --create-namespace
```

### hostpath localpv 与 LVM PV

hostpath 版 StorageClass 的 provisioner 是 `openebs.io/local`，用 `cas.openebs.io/config` 指定 `StorageType` 与 `BasePath`。它在节点上建目录并作为 local PV 暴露，`WaitForFirstConsumer` 保证卷与 Pod 同节点；代价是数据与节点绑定，Pod 漂移后看不到原数据。

LVM 版用 `local.csi.openebs.io`，参数里指定卷组。前置条件必须提前满足：所有节点装 `lvm2`、内核加载 `dm-snapshot`、事先建好卷组（如 `lvmvg`）。只有部分节点有 VG 时，必须用 `allowedTopologies` 限定节点，否则调度到无 VG 节点会一直挂载失败。

### csi-driver-nfs 与 dnsPolicy 坑

csi-driver-nfs 的部署分三步：准备 NFS Server、部署驱动、创建 provisioner 为 `nfs.csi.k8s.io` 的 StorageClass。controller 与 node Pod 都用 `hostNetwork: true`，因为挂载 NFS 需要宿主机网络命名空间；但 v4.0–v4.2 的清单把 `dnsPolicy` 写成 `Default`，Pod 会使用宿主机 `/etc/resolv.conf`，解析不了 `nfs-server.nfs.svc.cluster.local`，表现为 PVC 一直 `Pending` 或挂载超时。

修法是改成 `ClusterFirstWithHostNet`，v4.3 及之后已默认如此；仓库的 `deploy/04-csi-driver-nfs-4.6.0/` 就是修好的版本。StorageClass 参数只有 `server` 与 `share`，`mountOptions` 建议显式写 `nfsvers=4.1`。

### MinIO 与对象存储

::: warning MinIO 镜像现状
MinIO 社区版已停止在 Docker Hub 发布镜像，下文的 MinIO 部署方式只作为原理参考。本手册需要 S3 兼容存储的地方（Velero、Loki）都改用 SeaweedFS，见 [Velero + SeaweedFS](./velero)。
:::

MinIO 提供兼容 S3 的 API，适合备份、日志归档、数据湖和模型文件。它不把桶挂成文件系统，而是用 SDK 或 `mc` 通过 HTTP 读写对象，天然支持多副本、跨节点访问。

部署形态有两种：单机 `mode: standalone` 适合实验，一个 Pod 加一个 PVC；分布式至少 4 个实例、每实例多卷，用纠删码提供冗余。仓库 values 用 Helm 单机形态部署（`helm install minio minio/minio -n minio -f values.yaml --create-namespace`），Console 走 LoadBalancer 或 Ingress。README 提到 MinIO 官方仓库已归档，生产选型要把维护状态纳入评估。

```bash
mc alias set myminio http://minio.example.com admin ChangeMe-minio
mc cp ./model.bin myminio/mybucket/ && mc admin info myminio
```

### 快照与扩容

快照依赖 `snapshot.storage.k8s.io` 的 CRD 与 snapshot-controller：先建 `VolumeSnapshotClass` 指定驱动与删除策略，再创建引用 PVC 的 `VolumeSnapshot`；恢复时新建 PVC，把 `dataSource` 指向快照。OpenEBS LVM 的驱动是 `local.csi.openebs.io`。

扩容的前提是 StorageClass 开了 `allowVolumeExpansion: true`，然后改 PVC 的 `spec.resources.requests.storage`。CSI 先扩后端卷，再由 kubelet 扩文件系统，通常要求 Pod 重建。NFS 的容量只是声明值，驱动不会做配额限制，不要当成可精确扩容的块设备。

## 动手实验

**环境**：3 个工作节点；清单与脚本位于 [`labs/platform/storage-addons/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/storage-addons)。

```bash
cd k8s-handbook/labs/platform/storage-addons
```

### 实验一：部署 NFS CSI 并跑通动态供给

**目标**：在集群内起一个 NFS 服务器，用 CSI 驱动按需为每个 PVC 创建子目录，验证 RWX 与在线扩容。和 [NFS provisioner](./nfs-provisioner) 相比，CSI 驱动是社区当前推荐的实现，支持扩容、快照等 CSI 能力。

**步骤 1 · 集群内的 NFS 服务器（实验用）**

有现成的 NFS 服务器（例如 192.168.2.101）可以跳过这一步，把 StorageClass 中的 `server` 和 `share` 改成它的地址和导出目录。

```bash
kubectl create namespace nfs
```

```bash
kubectl apply -n nfs -f https://raw.githubusercontent.com/kubernetes-csi/csi-driver-nfs/v4.13.6/deploy/example/nfs-provisioner/nfs-server.yaml
```

```bash
kubectl -n nfs rollout status deploy/nfs-server
```

所有节点都要能挂载 NFS（安装 `nfs-common` 或 `nfs-utils`），否则 Pod 会卡在 `ContainerCreating`，事件里是 `mount: bad option`。

**步骤 2 · 安装 CSI 驱动**

```bash
helm repo add csi-driver-nfs https://raw.githubusercontent.com/kubernetes-csi/csi-driver-nfs/master/charts && helm repo update
```

```bash
helm upgrade --install csi-driver-nfs csi-driver-nfs/csi-driver-nfs -n kube-system --version 4.13.6
```

```bash
kubectl -n kube-system get pod -l 'app in (csi-nfs-node,csi-nfs-controller)'
```

```text
NAME                                  READY   STATUS    RESTARTS   AGE
csi-nfs-controller-6f8d7c9b5d-x2k8p   5/5     Running   0          40s
csi-nfs-node-4xk2p                    3/3     Running   0          40s
csi-nfs-node-8wqzl                    3/3     Running   0          40s
csi-nfs-node-q4r7m                    3/3     Running   0          40s
csi-nfs-node-z6n2c                    3/3     Running   0          40s
```

CSI 的典型结构：`controller`（Deployment）负责创建、删除、扩容卷，旁边的 sidecar 容器（external-provisioner、resizer 等）监听 PVC 并调用驱动；`node`（每个节点一个）负责把卷挂载到 Pod。

```bash
kubectl get csidriver nfs.csi.k8s.io
```

**步骤 3 · 创建 StorageClass**

```yaml [nfs-csi-storageclass.yaml]
# NFS CSI 的 StorageClass：每个 PVC 在 NFS 共享下创建一个子目录
# 不设为默认 StorageClass，避免与 local-path 冲突；需要时在 PVC 里写 storageClassName: nfs-csi
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: nfs-csi
provisioner: nfs.csi.k8s.io
parameters:
  server: nfs-server.nfs.svc.cluster.local
  share: /
reclaimPolicy: Delete
volumeBindingMode: Immediate
allowVolumeExpansion: true
mountOptions:
  - nfsvers=4.1
```

```bash
kubectl apply -f nfs-csi-storageclass.yaml
```

**步骤 4 · 创建 PVC 并挂载到 Pod**

```yaml [nfs-pvc-pod.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-nfs-dynamic
spec:
  accessModes:
    - ReadWriteMany
  resources:
    requests:
      storage: 10Gi
  storageClassName: nfs-csi
---
apiVersion: v1
kind: Pod
metadata:
  name: volumes-nfs-csi-demo
spec:
  containers:
  - name: redis
    image: redis:alpine
    volumeMounts:
    - mountPath: /data
      name: redisdata
  volumes:
  - name: redisdata
    persistentVolumeClaim:
      claimName: pvc-nfs-dynamic
```

```bash
kubectl apply -f nfs-pvc-pod.yaml && kubectl wait --for=condition=Ready pod/volumes-nfs-csi-demo --timeout=120s
```

```bash
kubectl get pvc pvc-nfs-dynamic
```

```text
NAME              STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   AGE
pvc-nfs-dynamic   Bound    pvc-5b6c7d8e-1f2a-4b3c-9d4e-5f6a7b8c9d0e   10Gi       RWX            nfs-csi        30s
```

写入一个文件，然后在 NFS 服务器上找到它：

```bash
kubectl exec volumes-nfs-csi-demo -- sh -c 'echo hello-nfs > /data/probe.txt'
```

```bash
kubectl -n nfs exec deploy/nfs-server -- sh -c 'ls /nfs-vol; cat /nfs-vol/*/probe.txt'
```

```text
pvc-5b6c7d8e-1f2a-4b3c-9d4e-5f6a7b8c9d0e
hello-nfs
```

每个 PVC 对应 NFS 导出目录下的一个子目录，名字就是 PV 名。

**步骤 5 · 在线扩容**

```bash
kubectl patch pvc pvc-nfs-dynamic -p '{"spec":{"resources":{"requests":{"storage":"20Gi"}}}}' && sleep 10 && kubectl get pvc pvc-nfs-dynamic
```

```text
NAME              STATUS   VOLUME          CAPACITY   ACCESS MODES   STORAGECLASS   AGE
pvc-nfs-dynamic   Bound    pvc-5b6c7d8e-   20Gi       RWX            nfs-csi        2m
```

StorageClass 里 `allowVolumeExpansion: true` 才允许扩容。对 NFS 来说这只是改了记录的容量，NFS 本身不强制配额。

### 实验二：用 OpenEBS LVM 创建可扩容的本地卷

**目标**：在节点本地磁盘上按需创建 LVM 逻辑卷，并在线扩容，体会它和 local-path（只是目录，没有容量限制）的区别。

**步骤 1 · 在每个工作节点准备卷组**

把脚本复制到每个工作节点上执行。有空闲磁盘时传入设备名，否则会用一个 20G 的 loop 文件模拟：

```bash
sudo ./prepare-lvm-vg.sh
```

```text
  Physical volume "/dev/loop0" successfully created.
  Volume group "lvmvg" successfully created
  VG    #PV #LV #SN Attr   VSize   VFree
  lvmvg   1   0   0 wz--n- <20.00g <20.00g
```

**步骤 2 · 安装 OpenEBS（只启用本地引擎）**

```yaml [openebs-values.yaml]
# OpenEBS 4.x：只启用本地引擎（hostpath + LVM），关闭需要更多资源的 Mayastor 与 ZFS
# helm upgrade --install openebs openebs/openebs --version 4.6.2 -n openebs --create-namespace -f openebs-values.yaml
engines:
  local:
    lvm:
      enabled: true
    zfs:
      enabled: false
  replicated:
    mayastor:
      enabled: false
loki:
  enabled: false   # chart 自带的日志组件，本手册有独立的日志方案
alloy:
  enabled: false
```

```bash
helm repo add openebs https://openebs.github.io/openebs && helm repo update
```

```bash
helm upgrade --install openebs openebs/openebs --version 4.6.2 -n openebs --create-namespace -f openebs-values.yaml
```

```bash
kubectl -n openebs get pods
```

```text
NAME                                              READY   STATUS    RESTARTS   AGE
openebs-localpv-provisioner-7d8f9c6b5d-x2k8p      1/1     Running   0          60s
openebs-lvm-localpv-controller-6b8c7d9f5d-q4r7m   5/5     Running   0          60s
openebs-lvm-localpv-node-4xk2p                    2/2     Running   0          60s
openebs-lvm-localpv-node-8wqzl                    2/2     Running   0          60s
openebs-lvm-localpv-node-z6n2c                    2/2     Running   0          60s
```

**步骤 3 · StorageClass、PVC 与 Pod**

```yaml [openebs-local-lvm-storageclass.yaml]
# 使用节点上名为 lvmvg 的卷组，按需创建逻辑卷；支持在线扩容
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: openebs-lvmpv
provisioner: local.csi.openebs.io
parameters:
  storage: lvm
  volgroup: lvmvg
  fsType: ext4
allowVolumeExpansion: true
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete
```

```bash
kubectl apply -f openebs-local-lvm-storageclass.yaml -f openebs-lvm-pvc.yaml -f openebs-lvm-pod.yaml
```

```bash
kubectl wait --for=condition=Ready pod/lvm-demo --timeout=120s && kubectl exec lvm-demo -- df -h /data
```

```text
Filesystem                Size      Used Available Use% Mounted on
/dev/lvmvg/pvc-2a3b4c5d   4.9G     24.0K      4.6G   0% /data
```

卷是真实的 5G 逻辑卷，写满就是写满——这和 local-path 只建一个目录、不限制容量不同。到 Pod 所在节点上确认：

```bash
sudo lvs lvmvg
```

```text
  LV                                       VG    Attr       LSize
  pvc-2a3b4c5d-...                         lvmvg -wi-ao---- 5.00g
```

**步骤 4 · 在线扩容**

```bash
kubectl patch pvc openebs-lvm-pvc -p '{"spec":{"resources":{"requests":{"storage":"10Gi"}}}}'
```

```bash
sleep 20 && kubectl get pvc openebs-lvm-pvc && kubectl exec lvm-demo -- df -h /data
```

```text
NAME              STATUS   VOLUME             CAPACITY   ACCESS MODES   STORAGECLASS    AGE
openebs-lvm-pvc   Bound    pvc-2a3b4c5d-...   10Gi       RWO            openebs-lvmpv   2m
Filesystem                Size      Used Available Use% Mounted on
/dev/lvmvg/pvc-2a3b4c5d   9.8G     24.0K      9.3G   0% /data
```

逻辑卷和文件系统都在 Pod 不重启的情况下扩大了：CSI resizer 先扩 LV，node 插件再执行 `resize2fs`。

### 清理

```bash
kubectl delete -f openebs-lvm-pod.yaml -f openebs-lvm-pvc.yaml -f nfs-pvc-pod.yaml
```

```bash
helm uninstall openebs -n openebs && helm uninstall csi-driver-nfs -n kube-system && kubectl delete namespace nfs openebs
```

```bash
kubectl delete -f openebs-local-lvm-storageclass.yaml -f nfs-csi-storageclass.yaml
```

用 loop 文件模拟的卷组，在节点上执行 `sudo vgremove -y lvmvg && sudo losetup -D && sudo rm -f /var/lib/openebs-lvm.img` 清理。

### 验证清单

- [ ] `nfs-csi` StorageClass 存在，PVC 自动绑定；Pod 写入的文件在 NFS Server 可见。
- [ ] OpenEBS LVM PVC 扩容后 `CAPACITY` 变为 `10Gi`，且 PVC 事件中没有扩容失败。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| PVC 一直 `Pending` | 没有默认 StorageClass，或 provisioner Pod 未就绪 | `kubectl describe pvc` 看事件；确认 CSI controller 日志 |
| PVC 等待 Pod 调度 | StorageClass 是 `WaitForFirstConsumer` | 先创建使用该 PVC 的 Pod，再看绑定结果 |
| NFS PVC 创建成功但挂载超时 | `dnsPolicy` 为 `Default`，解析不了 `nfs-server.nfs.svc` | 改为 `ClusterFirstWithHostNet`；或直接用 NFS Server 的 IP |
| LVM 挂载失败 | 节点没有对应 VG、缺 `dm-snapshot`、未装 lvm2 | `vgs` 查卷组、`lsmod` 查模块；用 `allowedTopologies` 限定节点 |
| 扩容后容量没变 | StorageClass 未开 `allowVolumeExpansion` | 先改 StorageClass，再重建 Pod 触发文件系统扩容 |

## 进阶挑战

1. 用 `allowedTopologies` 把 LVM StorageClass 限制在带 NVMe 的两台节点上，并验证调度行为。
2. 用 MinIO 的 `mc mirror` 把 NFS 上的备份目录同步到桶里，设计一条从 PV 到对象存储的备份链路。

## 小结

- CSI 把「造卷」与「挂载」拆给 controller 和 node；OpenEBS 4.x 是重构后的 Helm 交付体系，3.x 是 Legacy，不能原地升级。
- csi-driver-nfs 的 `dnsPolicy` 是典型部署坑，v4.3 之前必须手动改成 `ClusterFirstWithHostNet`。
- 对象存储不是文件系统的替代品：需要 S3 API、多副本、版本化时选 MinIO，需要随机读写文件时选块或文件存储。

## 延伸阅读

- [CSI 规范](https://github.com/container-storage-interface/spec)
- [csi-driver-nfs](https://github.com/kubernetes-csi/csi-driver-nfs)
- [原仓库 OpenEBS 示例](https://github.com/iKubernetes/learning-k8s/tree/master/OpenEBS)
- [原仓库 csi-driver-nfs](https://github.com/iKubernetes/learning-k8s/tree/master/csi-driver-nfs)
- 需要给 MinIO Console 配 HTTPS？读[证书管理与 cert-manager](cert-manager)。
