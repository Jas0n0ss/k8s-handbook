---
level: "L3 · 平台"
difficulty: "入门"
duration: "40 分钟"
prereq: "PV/PVC 与 StorageClass、Linux NFS 基础"
---

# NFS subdir external provisioner

::: info 本文清单
所有 YAML 与脚本位于 [`labs/storage/nfs-provisioner/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/storage/nfs-provisioner)，文末「本文清单文件」一节有完整内容。
:::

用一台 NFS 服务器为集群提供动态 StorageClass：每个 PVC 在 NFS 共享下自动创建一个子目录，支持 `ReadWriteMany`。

| 文件 | 说明 |
| --- | --- |
| `setup-nfs.sh` | 在 NFS 服务器上安装并导出共享目录 |
| `test-nfs.yaml` | RWX PVC + 持续写文件的测试 Pod |

参考：https://github.com/kubernetes-sigs/nfs-subdir-external-provisioner

先看动态供给与挂载链路：

```mermaid
%% title: NFS 动态供给与挂载链路
flowchart TD
  pvc["PVC<br/>ReadWriteMany"]:::frontend
  sc["StorageClass<br/>nfs-client"]:::security
  prov["nfs-provisioner<br/>创建子目录"]:::backend
  nfs[("NFS 服务器<br/>/nfs 共享")]:::database
  dir[("子目录<br/>pvc-xxx")]:::database
  pv[("PV")]:::database
  pod["测试 Pod"]:::frontend
  kubelet["节点 kubelet<br/>NFS 客户端"]:::cloud

  pvc -->|"引用"| sc
  sc -->|"触发供给"| prov
  prov -->|"创建"| dir
  nfs -->|"包含"| dir
  dir -->|"登记"| pv
  pv -->|"绑定"| pvc
  pod -->|"使用"| pvc
  kubelet -->|"挂载"| pod
  kubelet -->|"NFS 读写"| nfs
```

## 1. 搭建 NFS 服务端

在 NFS 服务器（示例 `192.168.2.101`）上执行：

```bash
sudo ./setup-nfs.sh /nfs 192.168.2.0/24
```

```bash
exportfs -v
```

所有 Kubernetes 节点也要安装 NFS 客户端（RHEL 系 `nfs-utils`，Debian 系 `nfs-common`），否则 Pod 挂载会失败：

```bash
sudo dnf install -y nfs-utils
```

## 2. 安装 provisioner

```bash
helm repo add nfs-subdir-external-provisioner https://kubernetes-sigs.github.io/nfs-subdir-external-provisioner/ && helm repo update
```

```bash
helm upgrade --install nfs-provisioner nfs-subdir-external-provisioner/nfs-subdir-external-provisioner --version 4.0.18 -n kube-system --set nfs.server=192.168.2.101 --set nfs.path=/nfs
```

chart 会创建名为 `nfs-client` 的 StorageClass，本仓库的 Harbor、Prometheus、LunaTV 都引用这个名字。

## 3. 验证

```bash
kubectl create namespace lab
```

```bash
kubectl apply -f test-nfs.yaml
```

```bash
kubectl get pvc -n lab
```

实际输出示例：

```text
NAME           STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   AGE
test-nfs-pvc   Bound    pvc-6d4b21e4-39cc-48f6-a5d3-9cd7e8920609   1Gi        RWX            nfs-client     82s
```

在 NFS 服务器上可以看到自动创建的子目录：

```text
[root@master-01 ~]# ll /nfs/
drwxrwxrwx 2 root root 22 Nov 18 22:37 lab-test-nfs-pvc-pvc-6d4b21e4-39cc-48f6-a5d3-9cd7e8920609
```

## 卸载

```bash
helm uninstall nfs-provisioner -n kube-system
```

## 注意

- NFS 适合共享文件，不适合数据库：PostgreSQL、Prometheus TSDB、Loki 索引放在 NFS 上容易出现锁和性能问题，优先用 [local-path](/platform/local-path) 或 [Longhorn](/platform/longhorn)。
- `no_root_squash` 方便实验，但意味着客户端 root 等同于服务端 root；生产环境请收紧导出参数。
- 默认 `reclaimPolicy: Delete`，删除 PVC 会把子目录归档为 `archived-*`（chart 的 `archiveOnDelete` 默认开启）。

## 本文清单文件

以下文件位于仓库的 [`labs/storage/nfs-provisioner/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/storage/nfs-provisioner)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/storage/nfs-provisioner
```

::: details setup-nfs.sh

````bash [setup-nfs.sh]
#!/usr/bin/env bash
# 在 NFS 服务器（示例 192.168.2.101，RHEL/Rocky/CentOS）上搭建 NFS 共享。
# 用法：sudo ./setup-nfs.sh [共享目录] [允许访问的网段]
set -euo pipefail

EXPORT_DIR="${1:-/nfs}"
CLIENT_CIDR="${2:-192.168.2.0/24}"

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 或 sudo 运行" >&2
  exit 1
fi

dnf install -y nfs-utils || yum install -y nfs-utils

mkdir -p "$EXPORT_DIR"
chown nobody:nobody "$EXPORT_DIR"
chmod 0777 "$EXPORT_DIR"

# 追加而不是覆盖 /etc/exports，重复执行也不会写入重复行
LINE="$EXPORT_DIR $CLIENT_CIDR(rw,sync,no_subtree_check,no_root_squash)"
grep -qxF "$LINE" /etc/exports 2>/dev/null || echo "$LINE" >> /etc/exports

systemctl enable --now nfs-server
exportfs -ra

# 开启防火墙时放行 NFS
if systemctl is-active --quiet firewalld; then
  firewall-cmd --permanent --add-service={nfs,rpc-bind,mountd}
  firewall-cmd --reload
fi

exportfs -v
````

:::

::: details test-nfs.yaml

````yaml [test-nfs.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: test-nfs-pvc
  namespace: lab
spec:
  accessModes:
    - ReadWriteMany
  resources:
    requests:
      storage: 1Gi
  storageClassName: nfs-client   # 根据你的实际 StorageClass 修改

---
apiVersion: v1
kind: Pod
metadata:
  name: busybox-nfs-test
  namespace: lab
spec:
  containers:
  - name: busybox
    image: busybox:1.36
    command: ["sh", "-c", "while true; do echo $(date) >> /data/test.txt; sleep 5; done"]
    volumeMounts:
    - name: nfs-vol
      mountPath: /data
  volumes:
  - name: nfs-vol
    persistentVolumeClaim:
      claimName: test-nfs-pvc
````

:::
