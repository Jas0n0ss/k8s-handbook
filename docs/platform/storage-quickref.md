---
level: "L3 · 平台"
difficulty: "入门"
duration: "45 分钟"
prereq: "PV/PVC 与 StorageClass"
---

# Kubernetes 存储指南

本仓库的实操目录：[local-path](/platform/local-path) · [NFS](/platform/nfs-provisioner) · [Longhorn](/platform/longhorn)。备份见 [Velero](/platform/velero)。

先看各类存储的选型关系：

```mermaid
%% title: Kubernetes 存储方案的选型关系
flowchart TD
  pod["Pod<br/>volumeMounts"]:::frontend
  pvc["PVC<br/>StorageClass"]:::backend
  eph["EmptyDir / HostPath<br/>节点临时数据"]:::cloud
  nfs[("NFS / CephFS<br/>RWX 共享文件")]:::database
  local[("Local PV<br/>节点本地盘")]:::database
  lh[("Longhorn<br/>多副本块存储")]:::database
  csi["云厂商 CSI<br/>EBS / PD / 云盘"]:::external

  pod -->|"临时卷"| eph
  pod -->|"声明"| pvc
  pvc -->|"nfs-client"| nfs
  pvc -->|"local-storage"| local
  pvc -->|"longhorn"| lh
  pvc -->|"csi 驱动"| csi
```

## Kubernetes 存储类型概览

| 类型               | 描述                          | 典型使用场景                     |
| ------------------ | ----------------------------- | -------------------------------- |
| EmptyDir           | 临时存储，与 Pod 生命周期绑定 | 缓存、临时文件、中间计算结果     |
| HostPath           | 节点本地目录                  | 本地开发、调试、快速实验         |
| NFS                | 网络共享文件系统              | 多 Pod 共享文件、轻量级生产环境  |
| Ceph RBD / CephFS  | 分布式块存储与文件存储        | 企业级数据库、高可用、可扩展     |
| Local PV           | 节点本地磁盘                  | 高性能数据库、低延迟应用         |
| CSI 驱动（云厂商） | 云原生存储接口                | 云上生产环境、动态创建磁盘/NAS   |
| Longhorn           | 轻量级分布式存储              | K3s、边缘集群、无专用存储设备    |
| OpenEBS            | 容器原生本地存储              | 数据库、边缘节点、高性能本地磁盘 |

------

## 1. EmptyDir

- 官方文档: https://kubernetes.io/docs/concepts/storage/volumes/#emptydir
- YAML 示例:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: emptydir-demo
spec:
  containers:
    - name: app
      image: nginx:1.27
      volumeMounts:
        - mountPath: /cache
          name: cache-volume
  volumes:
    - name: cache-volume
      emptyDir: {}
```

## 2. HostPath

- 官方文档: https://kubernetes.io/docs/concepts/storage/volumes/#hostpath
- YAML 示例:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: hostpath-demo
spec:
  containers:
    - name: app
      image: busybox:1.37
      command: ["sh", "-c", "sleep 3600"]
      volumeMounts:
        - mountPath: /data
          name: test-volume
  volumes:
    - name: test-volume
      hostPath:
        path: /tmp/data
        type: DirectoryOrCreate
```

## 3. NFS

- 官方文档: https://github.com/kubernetes-sigs/nfs-subdir-external-provisioner
- 本仓库完整步骤（含 NFS 服务端搭建）: [nfs-provisioner](/platform/nfs-provisioner)
- 安装 StorageClass（chart 默认创建名为 `nfs-client` 的 StorageClass）:

```bash
helm repo add nfs-subdir-external-provisioner https://kubernetes-sigs.github.io/nfs-subdir-external-provisioner/
helm install nfs-provisioner nfs-subdir-external-provisioner/nfs-subdir-external-provisioner --version 4.0.18 \
  -n kube-system --set nfs.server=192.168.2.101 --set nfs.path=/nfs
```

- PVC 和 Pod 示例:

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: nfs-pvc
spec:
  storageClassName: nfs-client
  accessModes:
    - ReadWriteMany
  resources:
    requests:
      storage: 5Gi
---
apiVersion: v1
kind: Pod
metadata:
  name: nfs-demo
spec:
  volumes:
    - name: nfs-storage
      persistentVolumeClaim:
        claimName: nfs-pvc
  containers:
    - name: app
      image: busybox:1.37
      command: ["sh", "-c", "sleep 3600"]
      volumeMounts:
        - name: nfs-storage
          mountPath: /mnt
```

## 4. Ceph RBD / CephFS

- 官方文档: https://rook.io/docs/rook/latest/ · https://github.com/ceph/ceph-csi
- 推荐用 Rook 在集群内部署和管理 Ceph（Rook 会一并安装 ceph-csi），不要直接 apply ceph-csi 的 devel 分支清单:

```bash
helm repo add rook-release https://charts.rook.io/release && helm repo update
```

```bash
helm install rook-ceph rook-release/rook-ceph --version v1.21.3 -n rook-ceph --create-namespace
```

```bash
helm install rook-ceph-cluster rook-release/rook-ceph-cluster --version v1.21.3 -n rook-ceph --set operatorNamespace=rook-ceph
```

`rook-ceph-cluster` chart 默认会创建 `ceph-block`、`ceph-filesystem` 等 StorageClass。至少需要 3 个节点、每个节点一块未格式化的空闲磁盘。

- StorageClass 结构示例（实际使用时由 Rook 生成，还需要 `clusterID` 和 CSI secret 等参数）:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: rook-ceph-block
provisioner: rook-ceph.rbd.csi.ceph.com
parameters:
  pool: replicapool
  imageFeatures: layering
reclaimPolicy: Delete
allowVolumeExpansion: true
```

## 5. Local Persistent Volume

- 不支持动态供给，需要手动为每块盘创建 PV，并用 `nodeAffinity` 绑定到节点。需要动态供给时用 [local-path](/platform/local-path)。
- StorageClass + PV 示例:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: local-storage
provisioner: kubernetes.io/no-provisioner
volumeBindingMode: WaitForFirstConsumer   # 等 Pod 调度后再绑定，保证 Pod 落在有盘的节点
---
apiVersion: v1
kind: PersistentVolume
metadata:
  name: local-pv-node1
spec:
  capacity:
    storage: 50Gi
  accessModes:
    - ReadWriteOnce
  persistentVolumeReclaimPolicy: Retain
  storageClassName: local-storage
  local:
    path: /mnt/disks/ssd1
  nodeAffinity:
    required:
      nodeSelectorTerms:
        - matchExpressions:
            - key: kubernetes.io/hostname
              operator: In
              values:
                - node1
```

## 6. CSI 驱动（云厂商）

- 官方文档:
  - AWS EBS: https://github.com/kubernetes-sigs/aws-ebs-csi-driver/tree/master/docs
  - GCP PD: https://github.com/kubernetes-sigs/gcp-compute-persistent-disk-csi-driver
  - Azure Disk: https://github.com/kubernetes-sigs/azuredisk-csi-driver
  - Alibaba Cloud: https://github.com/kubernetes-sigs/alibaba-cloud-csi-driver
- 安装示例（AWS）:

```bash
kubectl apply -k "github.com/kubernetes-sigs/aws-ebs-csi-driver/deploy/kubernetes/overlays/stable/ecr/?ref=release-1.36"
```

## 7. Longhorn

- 官方文档: https://longhorn.io/docs/
- 本仓库完整步骤（前置依赖、UI 认证、S3 备份）: [longhorn](/platform/longhorn)
- 安装命令:

```bash
helm repo add longhorn https://charts.longhorn.io
helm install longhorn longhorn/longhorn --version 1.13.0 --namespace longhorn-system --create-namespace
```

## 8. OpenEBS

- 官方文档: https://openebs.io/docs/
- 安装命令:

```bash
helm repo add openebs https://openebs.github.io/openebs && helm repo update
helm install openebs openebs/openebs --version 4.6.2 -n openebs --create-namespace
```

旧的 `https://openebs.github.io/charts` 仓库对应 OpenEBS 3.x，已不再更新。

```bash
kubectl get storageclass
```
