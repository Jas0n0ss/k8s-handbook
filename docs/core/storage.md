---
level: "L2 · 核心"
difficulty: "进阶"
duration: "55 分钟"
prereq: "Pod、工作负载"
---

# 存储与持久化

> Pod 随时会被删除、重建、漂移，容器里的文件也跟着消失。存储卷要解决的就是：哪些数据应该跟着 Pod 走，哪些应该独立于 Pod 存在。

## 你将学到

- emptyDir、hostPath、NFS、PVC 的适用场景与边界
- PV / PVC / StorageClass 的绑定流程
- 静态供给与动态供给的差异
- 访问模式、回收策略、绑定模式的实际含义
- StatefulSet 的卷模板与数据保留
- PVC 一直 Pending 的排查路径

## 为什么需要卷

容器的文件系统是临时的。Pod 重建后，容器层的数据全部丢失。Kubernetes 用卷（Volume）把存储的生命周期从容器中解耦：

| 存储 | 生命周期 | 适合 |
| --- | --- | --- |
| 容器文件系统 | 容器重启即丢 | 临时文件 |
| `emptyDir` | Pod 删除即丢 | 容器间共享、缓存 |
| `hostPath` | 跟节点走 | 节点级代理、实验 |
| NFS | 独立于 Pod | 多 Pod 共享 |
| PVC | 独立于 Pod，可动态供给 | 数据库、业务数据 |

```mermaid
%% title: 卷、PVC、PV 与 StorageClass
flowchart LR
  subgraph L_pod["Pod 侧"]
    p("<b>Pod</b>"):::frontend
    v("<b>volumes</b>"):::backend
  end
  subgraph L_direct["直接卷"]
    e("<b>emptyDir</b><br/>随 Pod 消失"):::external
    h("<b>hostPath</b><br/>绑定节点"):::external
    n("<b>nfs</b><br/>直连 NFS"):::external
  end
  subgraph L_claim["持久化声明"]
    pvc("<b>PVC</b><br/>申请容量"):::messagebus
    pv[("<b>PV</b><br/>实际卷")]:::database
    sc("<b>StorageClass</b><br/>供给模板"):::cloud
  end
  subgraph L_backend["存储后端"]
    csi("<b>CSI Driver</b>"):::backend
    d[("<b>云盘 / 本地盘<br/>/ NFS</b>")]:::database
  end
  p --> v
  v --> e
  v --> h
  v --> n
  v --> pvc
  pvc -- "绑定" --> pv
  pv -.-> sc
  sc -- "动态创建" --> csi
  csi --> d
```

> 图：Pod 通过 volume 使用存储；PVC 是「存储申请」，PV 是「存储资源」。

## 临时卷

### emptyDir

Pod 启动时创建，Pod 删除时销毁。适合同一 Pod 内多容器共享文件、临时缓存。

```yaml [emptydir.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: emptydir-demo
spec:
  initContainers:
    - name: prepare
      image: busybox:1.36
      command: ["sh", "-c", "echo hello > /data/index.html"]
      volumeMounts:
        - name: data
          mountPath: /data
  containers:
    - name: web
      image: nginx:1.27
      volumeMounts:
        - name: data
          mountPath: /usr/share/nginx/html
  volumes:
    - name: data
      emptyDir:
        medium: Memory
        sizeLimit: 16Mi
```

`medium: Memory` 使用 tmpfs，速度快但占内存；`sizeLimit` 防止写满节点。

### hostPath

把节点上的目录挂进 Pod。适合 DaemonSet 类型的节点代理，不适合业务数据。

```yaml [hostpath.yaml]
volumes:
  - name: host-data
    hostPath:
      path: /var/lib/app-data
      type: DirectoryOrCreate
```

风险：

- Pod 漂移到别的节点后，看不到原数据；
- 容器可能读写节点敏感目录；
- 多 Pod 并发写同一目录容易冲突。

## PV / PVC / StorageClass

### 三个角色

| 对象 | 谁创建 | 作用 |
| --- | --- | --- |
| PV | 管理员 / 动态供给 | 一块实际存储资源 |
| PVC | 应用开发者 | 对存储的申请（大小、访问模式） |
| StorageClass | 管理员 | 定义「如何动态创建 PV」 |

### 绑定流程

1. 用户创建 PVC，声明 `storageClassName`、`accessModes`、`resources.requests.storage`；
2. 控制器寻找匹配的 PV，或调用 StorageClass 的 provisioner 动态创建；
3. 绑定成功后，PVC 变为 `Bound`；
4. Pod 引用 PVC，kubelet 调用 CSI 把卷挂载到容器。

```bash
kubectl get pv,pvc -A
kubectl describe pvc <name> -n <ns>
```

### 访问模式

| 模式 | 缩写 | 含义 |
| --- | --- | --- |
| ReadWriteOnce | RWO | 单节点读写 |
| ReadOnlyMany | ROX | 多节点只读 |
| ReadWriteMany | RWX | 多节点读写 |
| ReadWriteOncePod | RWOP | 单 Pod 读写（较新） |

RWO 是「单节点」，不是「单 Pod」。同一节点上的多个 Pod 可以同时挂载同一个 RWO 卷（取决于驱动）。

### 回收策略

| 策略 | 行为 |
| --- | --- |
| `Delete` | 删除 PVC 时删除后端存储（动态供给默认） |
| `Retain` | 保留 PV 与数据，需手工清理 |

生产环境的重要数据建议 `Retain`，避免误删 PVC 导致数据丢失。

### 绑定模式

```yaml
volumeBindingMode: WaitForFirstConsumer
```

- `Immediate`：PVC 创建后立即绑定，可能绑到不满足 Pod 调度条件的节点；
- `WaitForFirstConsumer`：等 Pod 调度后再绑定，适合本地盘和拓扑受限的存储。

## 静态供给：NFS 示例

先创建一个 NFS PV：

```yaml [pv-nfs.yaml]
apiVersion: v1
kind: PersistentVolume
metadata:
  name: pv-nfs-demo
spec:
  capacity:
    storage: 5Gi
  accessModes:
    - ReadWriteMany
  persistentVolumeReclaimPolicy: Retain
  nfs:
    server: 192.168.2.101          # 实验环境的 NFS 服务器，见 /platform/nfs-provisioner
    path: /nfs/pv-nfs-demo
```

创建 PVC 绑定它：

```yaml [pvc-nfs.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: pvc-nfs-demo
spec:
  accessModes:
    - ReadWriteMany
  resources:
    requests:
      storage: 5Gi
  storageClassName: ""
```

`storageClassName: ""` 表示不使用动态供给，只匹配静态 PV。

Pod 挂载：

```yaml
volumes:
  - name: data
    persistentVolumeClaim:
      claimName: pvc-nfs-demo
```

## 动态供给：StorageClass

以 NFS CSI 为例：

```yaml [storageclass-nfs.yaml]
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: nfs-csi
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: nfs.csi.k8s.io
parameters:
  server: nfs-server.nfs.svc.cluster.local
  share: /
reclaimPolicy: Delete
volumeBindingMode: Immediate
allowVolumeExpansion: true
```

创建 PVC 时指定：

```yaml [pvc-dynamic.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: app-data
spec:
  storageClassName: nfs-csi
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 2Gi
```

```bash
kubectl apply -f pvc-dynamic.yaml
kubectl get pvc app-data -w
kubectl get pv | grep app-data
```

预期 PVC `Bound`，并自动出现一个对应的 PV。

::: tip 设置默认 StorageClass

```bash
kubectl patch storageclass nfs-csi -p \
  '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
```

集群只能有一个默认 StorageClass。PVC 不写 `storageClassName` 时使用默认值。
:::

## StatefulSet 与卷模板

StatefulSet 用 `volumeClaimTemplates` 为每个副本创建独立 PVC：

```yaml
volumeClaimTemplates:
  - metadata:
      name: data
    spec:
      accessModes: ["ReadWriteOnce"]
      storageClassName: nfs-csi
      resources:
        requests:
          storage: 10Gi
```

- `sts-demo-0` → PVC `data-sts-demo-0`
- `sts-demo-1` → PVC `data-sts-demo-1`

缩容时 PVC 默认保留，扩容后能重新挂回。需要自动删除时配置：

```yaml
persistentVolumeClaimRetentionPolicy:
  whenScaled: Delete
  whenDeleted: Delete
```

## 扩容与快照

### 扩容

前提：StorageClass 设置 `allowVolumeExpansion: true`。

```bash
kubectl patch pvc app-data -p \
  '{"spec":{"resources":{"requests":{"storage":"5Gi"}}}}'
kubectl get pvc app-data -w
```

文件系统扩容通常需要 Pod 重启或 CSI 支持在线扩容。

### 快照

需要 `VolumeSnapshotClass`、`VolumeSnapshot` CRD 与支持快照的 CSI：

```yaml [snapshot.yaml]
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: app-data-snapshot
spec:
  volumeSnapshotClassName: nfs-csi-snapclass
  source:
    persistentVolumeClaimName: app-data
```

NFS CSI 的快照能力取决于后端；块存储通常支持得更完整。

## 动手实验

**环境**：集群中有默认 StorageClass（按 [local-path](../platform/local-path) 安装即可）；实验四需要 [NFS 服务器](../platform/nfs-provisioner)。清单位于 [`labs/core/storage/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/core/storage)。

```bash
cd k8s-handbook/labs/core/storage
```

```bash
kubectl create namespace storage-lab && kubectl config set-context --current --namespace=storage-lab
```

### 实验一：emptyDir 随 Pod 生、随 Pod 死

`emptydir-demo.yaml` 中，initContainer 往卷里写 `index.html`，nginx 从同一个卷提供服务；`medium: Memory` 让卷放在内存（tmpfs）里。

```bash
kubectl apply -f emptydir.yaml && kubectl wait --for=condition=Ready pod/emptydir-demo
```

```bash
kubectl exec emptydir-demo -c web -- sh -c 'cat /usr/share/nginx/html/index.html; df -h /usr/share/nginx/html'
```

```text
hello
Filesystem                Size      Used Available Use% Mounted on
tmpfs                    16.0M      4.0K     16.0M   0% /usr/share/nginx/html
```

`Size 16.0M` 来自 `sizeLimit`。内存型 emptyDir 计入容器的内存用量，写满会触发驱逐。删除 Pod 再创建，数据会重新由 initContainer 生成——卷本身随 Pod 删除而消失：

```bash
kubectl exec emptydir-demo -c web -- sh -c 'echo extra > /usr/share/nginx/html/extra.txt'
```

```bash
kubectl delete pod emptydir-demo && kubectl apply -f emptydir.yaml && kubectl wait --for=condition=Ready pod/emptydir-demo
```

```bash
kubectl exec emptydir-demo -c web -- ls /usr/share/nginx/html
```

```text
index.html
```

`extra.txt` 不见了。注意：容器重启（而不是 Pod 删除）时 emptyDir 的数据会保留。

### 实验二：动态供给与数据持久化

**步骤 1 · 确认默认 StorageClass**

```bash
kubectl get storageclass
```

```text
NAME                   PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
local-path (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   false                  2d
```

**步骤 2 · 创建 PVC**

```yaml [pvc-dynamic.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: app-data
spec:
  # 不写 storageClassName：使用集群默认 StorageClass
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 2Gi
```

```bash
kubectl apply -f pvc-dynamic.yaml
```

```bash
kubectl get pvc app-data
```

```text
NAME       STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS   AGE
app-data   Pending                                      local-path     5s
```

`Pending` 不是错误：`WaitForFirstConsumer` 让绑定推迟到有 Pod 使用它时，这样才能在 Pod 被调度到的节点上创建卷。

```bash
kubectl describe pvc app-data | tail -2
```

```text
  Normal  WaitForFirstConsumer  10s (x2 over 15s)  persistentvolume-controller  waiting for first consumer to be created before binding
```

**步骤 3 · 写入数据**

```bash
kubectl apply -f writer.yaml && kubectl wait --for=condition=Ready pod/writer --timeout=120s
```

```bash
kubectl get pvc app-data && kubectl get pv
```

```text
NAME       STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   AGE
app-data   Bound    pvc-8e2c4a1b-5d6f-4e3a-9b7c-1a2b3c4d5e6f   2Gi        RWO            local-path     40s

NAME                                       CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS   CLAIM                   STORAGECLASS
pvc-8e2c4a1b-5d6f-4e3a-9b7c-1a2b3c4d5e6f   2Gi        RWO            Delete           Bound    storage-lab/app-data    local-path
```

provisioner 自动创建了 PV 并绑定。数据实际存放在哪里：

```bash
kubectl get pv -o jsonpath='{.items[0].spec.hostPath.path}{"  on "}{.items[0].spec.nodeAffinity.required.nodeSelectorTerms[0].matchExpressions[0].values[0]}{"\n"}'
```

```text
/opt/local-path-provisioner/pvc-8e2c4a1b-..._storage-lab_app-data  on worker-2
```

**步骤 4 · 删除 Pod，数据还在**

```bash
kubectl delete pod writer
```

```bash
kubectl run reader --image=busybox:1.36 --restart=Never --overrides='{"spec":{"volumes":[{"name":"data","persistentVolumeClaim":{"claimName":"app-data"}}],"containers":[{"name":"reader","image":"busybox:1.36","command":["cat","/data/hello.txt"],"volumeMounts":[{"name":"data","mountPath":"/data"}]}]}}'
```

```bash
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/reader --timeout=60s && kubectl logs reader
```

```text
persisted
```

`reader` 一定会被调度到 worker-2：PV 上的 `nodeAffinity` 把它限制在数据所在的节点。这也是本地盘的代价——节点坏了，数据就不可用。

### 实验三：回收策略 Delete 与 Retain

**Delete**：删除 PVC，PV 和后端数据一起删除。

```bash
kubectl delete pod reader && kubectl delete pvc app-data
```

```bash
kubectl get pv
```

```text
No resources found
```

**Retain**：重新创建一次，这次在删除前把 PV 改成 `Retain`：

```bash
kubectl apply -f pvc-dynamic.yaml -f writer.yaml && kubectl wait --for=condition=Ready pod/writer --timeout=120s
```

```bash
PV=$(kubectl get pvc app-data -o jsonpath='{.spec.volumeName}')
```

```bash
kubectl patch pv $PV -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
```

```bash
kubectl delete pod writer && kubectl delete pvc app-data && kubectl get pv $PV
```

```text
NAME                                       CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS     CLAIM                  STORAGECLASS
pvc-3c4d5e6f-...                           2Gi        RWO            Retain           Released   storage-lab/app-data   local-path
```

PV 变为 `Released`，数据还在节点上，但它**不会**自动被新的 PVC 绑定（`claimRef` 仍指向旧 PVC）。要重新使用，需清除 `claimRef`：

```bash
kubectl patch pv $PV --type json -p '[{"op":"remove","path":"/spec/claimRef"}]'
```

```bash
kubectl get pv $PV -o jsonpath='{.status.phase}{"\n"}'
```

```text
Available
```

生产中的数据库卷建议使用 `Retain`，误删 PVC 时还有机会找回数据。用完后手工删除：

```bash
kubectl delete pv $PV
```

local-path 的 Retain 卷删除 PV 后，节点上的目录不会自动清理，需要到节点上手工删除。

### 实验四：静态 PV 与 ReadWriteMany（NFS）

**目标**：管理员先创建 PV，用户的 PVC 按容量和访问模式匹配它；两个 Pod 在不同节点同时读写。

在 NFS 服务器（192.168.2.101）上准备目录：

```bash
sudo mkdir -p /nfs/pv-nfs-demo && sudo chmod 777 /nfs/pv-nfs-demo
```

```yaml [pv-nfs.yaml]
apiVersion: v1
kind: PersistentVolume
metadata:
  name: pv-nfs-demo
spec:
  capacity:
    storage: 5Gi
  accessModes:
    - ReadWriteMany
  persistentVolumeReclaimPolicy: Retain
  nfs:
    server: 192.168.2.101          # 实验环境的 NFS 服务器，见 /platform/nfs-provisioner
    path: /nfs/pv-nfs-demo
```

```bash
kubectl apply -f pv-nfs.yaml -f pvc-nfs.yaml
```

```bash
kubectl get pv pv-nfs-demo && kubectl get pvc pvc-nfs-demo
```

```text
NAME          CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS   CLAIM                      STORAGECLASS
pv-nfs-demo   5Gi        RWX            Retain           Bound    storage-lab/pvc-nfs-demo

NAME           STATUS   VOLUME        CAPACITY   ACCESS MODES   STORAGECLASS   AGE
pvc-nfs-demo   Bound    pv-nfs-demo   5Gi        RWX                           5s
```

`pvc-nfs.yaml` 写了 `storageClassName: ""`，表示「不要动态供给，只绑定已有的 PV」。不写这一行，默认 StorageClass 会抢先创建一个新卷。

两个 Pod 分别写入，再互相读取：

```bash
for i in 1 2; do kubectl run nfs-$i --image=busybox:1.36 --overrides='{"spec":{"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"pvc-nfs-demo"}}],"containers":[{"name":"c","image":"busybox:1.36","command":["sh","-c","echo from $(hostname) >> /d/shared.log; sleep 3600"],"volumeMounts":[{"name":"d","mountPath":"/d"}]}]}}'; done
```

```bash
kubectl wait --for=condition=Ready pod/nfs-1 pod/nfs-2 && kubectl get pods -o wide -l run && kubectl exec nfs-1 -- cat /d/shared.log
```

```text
from nfs-1
from nfs-2
```

两个 Pod（往往在不同节点上）看到同一个文件，这就是 `ReadWriteMany`。本地盘做不到这一点。

### 清理

```bash
kubectl config set-context --current --namespace=default
```

```bash
kubectl delete namespace storage-lab && kubectl delete pv pv-nfs-demo --ignore-not-found
```

`pv-nfs-demo` 是集群级资源，不会随命名空间删除；它的回收策略是 `Retain`，NFS 上的 `/nfs/pv-nfs-demo` 目录需要手工清理。

## 排错表

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| PVC 一直 `Pending` | 没有匹配 PV / SC 不存在 / 容量不足 | `describe pvc` 看 Events |
| PVC `Pending` 且 SC 是 `WaitForFirstConsumer` | 还没有 Pod 使用它 | 创建 Pod 后再看 |
| Pod `FailedMount` | NFS 不可达 / Secret 缺失 / CSI 未就绪 | `describe pod`，检查 CSI Pod |
| `Multi-Attach error` | RWO 卷被另一个节点占用 | 等旧 Pod 完全终止，或换 RWX |
| 删除 PVC 后数据还在 | 回收策略是 `Retain` | 手工清理 PV 与后端目录 |
| 扩容失败 | SC 不允许扩容 / 驱动不支持 | 检查 `allowVolumeExpansion` 与 CSI 能力 |
| 写入很慢 | NFS 网络 / 后端磁盘瓶颈 | 测网络与 IOPS，考虑本地盘 |

## 进阶挑战

1. 创建一个 `WaitForFirstConsumer` 的本地 PV，观察 PVC 在 Pod 调度前一直 Pending。
2. 把 PVC 从 2Gi 扩到 5Gi，验证文件系统是否真的变大。
3. 用 `Retain` 策略删除 PVC，手工恢复 PV 并重新绑定。
4. 用 `kubectl get pv -o custom-columns` 列出所有 PV 的回收策略与绑定状态。
5. 给 StatefulSet 配 `persistentVolumeClaimRetentionPolicy`，观察缩容时 PVC 是否被删除。

## 小结

- 临时数据用 emptyDir，节点级数据用 hostPath，共享数据用 NFS/PVC。
- PVC 是申请，PV 是资源，StorageClass 决定如何动态创建 PV。
- RWO 是节点级限制；需要多节点读写时选 RWX。
- 数据安全三件事：回收策略、备份、恢复演练。

## 延伸阅读

- [存储卷](https://kubernetes.io/docs/concepts/storage/volumes/)
- [Persistent Volume](https://kubernetes.io/docs/concepts/storage/persistent-volumes/)
- [CSI 规范](https://github.com/container-storage-interface/spec)
- 原仓库示例：[examples/volumes](https://github.com/iKubernetes/learning-k8s/tree/master/examples/volumes)
- 下一章：[服务与网络](network)
