---
level: "L2 · 核心"
difficulty: "进阶"
duration: "90 分钟"
prereq: "集群部署、etcd 与 PKI 基础"
---

# 集群升级、证书与节点维护

> 升级不是「换一个 kubelet 二进制」，而是一次涉及控制平面、etcd、证书、CNI 与入口控制器的协同变更。这一章把 kubeadm 的升级路径、version skew 约束、drain/uncordon 与回滚方案串成一条可演练的流水线，并在集群上完成一次 v1.36 → v1.37 的完整实操。

## 你将学到

- kubeadm 的逐 minor 升级路径与控制平面 → worker 的顺序约束。
- version skew 的硬性边界，以及为什么不能先升 kubelet。
- `kubeadm upgrade plan/apply`、`kubeadm upgrade node` 各自改了什么。
- drain/cordon/uncordon 与 PDB 的配合，证书续期与 etcd 快照恢复。
- 升级前检查表、验证清单、失败回滚与排错路径。

## 升级到底改了什么

kubeadm 管理的集群里，版本不是一个数字，而是一组组件的组合：静态 Pod 形式的 `kube-apiserver`、`kube-controller-manager`、`kube-scheduler`、`etcd`，DaemonSet 形式的 `kube-proxy`，节点上的 `kubelet` 与 `kubectl`，以及 addon 层的 CoreDNS。`kubeadm upgrade apply` 负责前四类与 addon 的镜像和配置，`kubelet` 必须由你在每台节点上单独升级，CNI、Ingress、CSI 则各有自己的发布节奏。

升级的动机通常有三类：跟进安全补丁、使用新特性、以及保持版本仍在社区支持窗口内。Kubernetes 每个 minor 大约支持 14 个月，跨过三个 minor 就会同时失去补丁与文档支持，所以生产集群应把「每年至少两次 minor 升级」写进维护计划，而不是等到 EOL 再一次性跳版。

### version skew 的硬约束

Kubernetes 只承诺有限范围内的版本偏差，超出范围的行为没有保证：

| 组件 | 与 kube-apiserver 的允许偏差 | 说明 |
| --- | --- | --- |
| kube-apiserver | 基准 | 集群里版本最高的组件 |
| controller-manager / scheduler | 不得更新，最多旧 1 个 minor | 新 API 由 apiserver 提供，控制器可以稍旧 |
| kubelet | 不得更新，最多旧 3 个 minor | 先升控制平面再升 kubelet 的根因 |
| kube-proxy | 与 kubelet 同 minor，最多旧 3 个 minor | 通常随 kubelet 一起换镜像 |
| kubectl | 新旧各 1 个 minor 以内 | 客户端兼容窗口，超出会报字段错误 |

由此得到两条操作纪律：第一，**控制平面必须先升**；第二，**kubeadm 不能跨 minor**，v1.35 → v1.37 必须经过 v1.36，但同一个 minor 内的 patch 可以自由选择。

### 顺序不能变

```mermaid
%% title: kubeadm 集群升级顺序
flowchart LR
  subgraph L_cp["控制平面"]
    bk[("<b>备份</b><br/>etcd 快照 + 清单")]:::database
    apply("<b>kubeadm<br/>upgrade apply</b><br/>升级控制面组件"):::security
    cpk("<b>升级 kubelet</b><br/>控制面节点"):::backend
  end
  subgraph L_wk["工作节点"]
    drain("<b>drain worker</b><br/>逐台进行"):::messagebus
    wup("<b>升级 kubeadm /<br/>kubelet</b><br/>upgrade node"):::backend
    unc("<b>uncordon</b><br/>跑验证清单"):::cloud
  end
  bk --> apply
  apply --> cpk
  cpk --> drain
  drain --> wup
  wup --> unc
  unc -. "下一台" .-> drain
```

> 图：一次 minor 升级的固定顺序。每个 worker 内部又是 drain → 升包 → `kubeadm upgrade node` → uncordon 的循环。

多控制平面集群先升第一个节点（`upgrade apply`），其余控制平面用 `kubeadm upgrade node`；worker 一次只动一台，确保业务副本始终有地方调度。

### 软件源按 minor 划分

`pkgs.k8s.io` 为每个 minor 提供一个独立仓库（`.../core:/stable:/v1.36/deb/`、`.../v1.37/deb/`）。v1.36 的仓库里**没有** v1.37 的包，所以升级 minor 的第一步是把每台节点的软件源切到目标版本。这是从旧教程照抄命令时最常见的失败原因：`apt-get install kubeadm=1.37.x` 直接报找不到包。

## 实验准备

| 项 | 要求 |
| --- | --- |
| 集群 | kubeadm 部署的 v1.36.x 集群：cp-1 + worker-1、worker-2（按 [集群部署](./cluster-install)，把软件源和 `kubernetesVersion` 换成 v1.36 即可搭出） |
| 业务 | 部署 [第一个应用](./first-app) 的 demoapp，用来观察升级期间业务是否中断 |
| 清单 | 仓库 [`labs/start/upgrade/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/start/upgrade)，**复制到每台节点** |
| 节点系统 | Ubuntu，软件源为 `pkgs.k8s.io` |

| 脚本 | 作用 | 在哪执行 |
| --- | --- | --- |
| `etcd-snapshot.sh` | 用 etcd Pod 内的工具做快照，存到 `/var/backups` | 控制面 |
| `upgrade-node.sh` | 切软件源、升级 kubeadm、`upgrade apply/node`、升级 kubelet/kubectl | 每台节点 |
| `install-etcdutl.sh` | 安装与集群同版本的 `etcdutl` | 控制面（恢复前） |
| `restore-etcd.sh` | 停控制面、用快照恢复 etcd、再启动 | 控制面 |
| `renew-certs.sh` | 不升级版本时单独续期证书 | 控制面 |

确认起点版本：

```bash
kubectl get nodes
```

```text
NAME       STATUS   ROLES           AGE   VERSION
cp-1       Ready    control-plane   30d   v1.36.5
worker-1   Ready    <none>          30d   v1.36.5
worker-2   Ready    <none>          30d   v1.36.5
```

## 步骤 1 · 升级前检查

### 1.1 备份 etcd

etcd 是集群唯一的事实来源，升级前必须有一份可验证的快照。节点上默认没有 `etcdctl`，脚本借用 etcd 静态 Pod 里的工具：

```bash [etcd-snapshot.sh]
#!/usr/bin/env bash
set -euo pipefail

NODE="$(hostname)"
POD="etcd-${NODE}"
NAME="etcd-$(date +%F-%H%M%S).db"
export KUBECONFIG=/etc/kubernetes/admin.conf

kubectl -n kube-system exec "$POD" -- etcdctl \
  --endpoints=https://127.0.0.1:2379 \
  --cacert=/etc/kubernetes/pki/etcd/ca.crt \
  --cert=/etc/kubernetes/pki/etcd/server.crt \
  --key=/etc/kubernetes/pki/etcd/server.key \
  snapshot save "/var/lib/etcd/${NAME}"

kubectl -n kube-system exec "$POD" -- etcdutl snapshot status "/var/lib/etcd/${NAME}" -w table

mkdir -p /var/backups
mv "/var/lib/etcd/${NAME}" "/var/backups/${NAME}"
ls -lh "/var/backups/${NAME}"
```

快照写到容器内的 `/var/lib/etcd`，这个目录以 hostPath 挂载自节点的同名目录，所以节点上可以直接拿到文件。在 cp-1 上：

```bash
sudo ./etcd-snapshot.sh
```

```text
{"level":"info","msg":"saved","path":"/var/lib/etcd/etcd-2026-12-01-100000.db"}
Snapshot saved at /var/lib/etcd/etcd-2026-12-01-100000.db
+----------+----------+------------+------------+---------+
|   HASH   | REVISION | TOTAL KEYS | TOTAL SIZE | VERSION |
+----------+----------+------------+------------+---------+
| 7e1c2a4f |   482113 |       1327 |     6.1 MB |   3.6.0 |
+----------+----------+------------+------------+---------+
-rw------- 1 root root 6.1M Dec  1 10:00 /var/backups/etcd-2026-12-01-100000.db
```

`REVISION` 非零、`TOTAL KEYS` 合理才说明快照完整。把它复制到集群外：

```bash
scp cp-1:/var/backups/etcd-2026-12-01-100000.db ~/k8s-backups/
```

### 1.2 检查证书、节点、工作负载

```bash
sudo kubeadm certs check-expiration | head -6
```

```bash
kubectl get nodes
```

```bash
kubectl get pods -A --field-selector=status.phase!=Running,status.phase!=Succeeded
```

```bash
kubectl get pdb -A
```

最后一条列出 PodDisruptionBudget。`ALLOWED DISRUPTIONS` 为 0 的 PDB 会让 `drain` 永远卡住，升级前先扩容副本或调整 PDB。

### 1.3 扫描即将移除的 API

```bash
kubectl get --raw /metrics | grep apiserver_requested_deprecated_apis
```

```text
apiserver_requested_deprecated_apis{group="",removed_release="",resource="...",subresource="",version="v1"} 1
```

有 `removed_release` 等于目标版本的条目时，先把对应清单改成新 API，再升级。

### 1.4 升级前检查表

| 检查项 | 命令或动作 | 通过标准 |
| --- | --- | --- |
| etcd 快照 | `etcd-snapshot.sh` | REVISION 非零，且已复制到集群外 |
| 证书有效期 | `kubeadm certs check-expiration` | 剩余时间覆盖升级窗口 |
| 节点健康 | `kubectl get nodes` | 全部 `Ready` |
| 工作负载 | `kubectl get pods -A` | 无 CrashLoop / Pending |
| PDB | `kubectl get pdb -A` | 每个 PDB 允许至少一次驱逐 |
| 废弃 API | `apiserver_requested_deprecated_apis` | 没有在目标版本移除的 API |
| 插件矩阵 | CNI / Ingress / CSI 发布说明 | 明确声明支持目标 minor |
| 回滚预案 | 快照 + 旧版本安装包 + 演练记录 | 能在测试环境 30 分钟内恢复 |

## 步骤 2 · 升级第一个控制平面

升级期间在管理机上持续访问 demoapp，观察业务是否受影响：

```bash
kubectl -n demo run watcher --image=curlimages/curl:8.10.1 --restart=Never -- sh -c 'while true; do curl -s --max-time 1 -o /dev/null -w "%{http_code}\n" http://demoapp/ || echo FAIL; sleep 1; done'
```

```bash
kubectl -n demo logs watcher -f
```

### 2.1 切软件源并升级 kubeadm

在 cp-1 上逐条执行（`upgrade-node.sh` 就是把这些命令串起来）：

```bash
sudo sed -i -E 's#core:/stable:/v1.36/deb#core:/stable:/v1.37/deb#' /etc/apt/sources.list.d/kubernetes.list
```

```bash
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | sudo gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
```

```bash
sudo apt-get update
```

找到目标 patch 对应的包版本：

```bash
apt-cache madison kubeadm | head -3
```

```text
   kubeadm | 1.37.3-1.1 | https://pkgs.k8s.io/core:/stable:/v1.37/deb  Packages
   kubeadm | 1.37.2-1.1 | https://pkgs.k8s.io/core:/stable:/v1.37/deb  Packages
   kubeadm | 1.37.1-1.1 | https://pkgs.k8s.io/core:/stable:/v1.37/deb  Packages
```

```bash
sudo apt-mark unhold kubeadm && sudo apt-get install -y kubeadm=1.37.3-1.1 && sudo apt-mark hold kubeadm
```

```bash
kubeadm version -o short
```

```text
v1.37.3
```

### 2.2 查看升级计划

```bash
sudo kubeadm upgrade plan
```

```text
[upgrade/versions] Cluster version: 1.36.5
[upgrade/versions] kubeadm version: v1.37.3
[upgrade/versions] Target version: v1.37.3

Components that must be upgraded manually after you have upgraded the control plane with 'kubeadm upgrade apply':
COMPONENT   NODE       CURRENT   TARGET
kubelet     cp-1       v1.36.5   v1.37.3
kubelet     worker-1   v1.36.5   v1.37.3
kubelet     worker-2   v1.36.5   v1.37.3

Upgrade to the latest stable version:

COMPONENT                 NODE      CURRENT    TARGET
kube-apiserver            cp-1      v1.36.5    v1.37.3
kube-controller-manager   cp-1      v1.36.5    v1.37.3
kube-scheduler            cp-1      v1.36.5    v1.37.3
kube-proxy                          1.36.5     v1.37.3
CoreDNS                             v1.13.1    v1.14.6
etcd                      cp-1      3.6.6-0    3.7.0-0

You can now apply the upgrade by executing the following command:

	kubeadm upgrade apply v1.37.3
```

注意 etcd 也会升级（3.6 → 3.7），这正是升级前必须做快照的原因。

### 2.3 执行升级

```bash
sudo kubeadm upgrade apply v1.37.3 --yes
```

```text
[upgrade/preflight] Running preflight checks
[upgrade/control-plane] Upgrading your static Pod-hosted control plane to version "v1.37.3"...
[upgrade/etcd] Upgrading to TLS for etcd
[upgrade/staticpods] Moved new manifest to "/etc/kubernetes/manifests/etcd.yaml" and backed up old manifest to "/etc/kubernetes/tmp/kubeadm-backup-manifests-.../etcd.yaml"
[upgrade/staticpods] Waiting for the kubelet to restart the component
...
[upgrade/staticpods] Component "kube-apiserver" upgraded successfully!
[upgrade/staticpods] Component "kube-controller-manager" upgraded successfully!
[upgrade/staticpods] Component "kube-scheduler" upgraded successfully!
[upgrade/addons] Applied essential addon: CoreDNS
[upgrade/addons] Applied essential addon: kube-proxy

[upgrade] SUCCESS! A control plane node of your cluster was upgraded to "v1.37.3".
```

`upgrade apply` 依次完成：预检（API 可达、版本偏差、etcd 健康）、拉取新镜像、逐个替换静态 Pod 清单（旧清单备份在 `/etc/kubernetes/tmp/`）、升级 CoreDNS 与 kube-proxy、**续期所有控制面证书**。

这段时间 `watcher` 里一直是 `200`：业务流量走的是节点上的 kube-proxy 规则，不经过 API Server。API Server 重启的那几十秒里，`kubectl` 会短暂失败，这是单控制面集群的正常现象。

### 2.4 升级本节点的 kubelet 与 kubectl

```bash
sudo apt-mark unhold kubelet kubectl && sudo apt-get install -y kubelet=1.37.3-1.1 kubectl=1.37.3-1.1 && sudo apt-mark hold kubelet kubectl
```

```bash
sudo systemctl daemon-reload && sudo systemctl restart kubelet
```

```bash
kubectl get nodes
```

```text
NAME       STATUS   ROLES           AGE   VERSION
cp-1       Ready    control-plane   30d   v1.37.3
worker-1   Ready    <none>          30d   v1.36.5
worker-2   Ready    <none>          30d   v1.36.5
```

控制面新、worker 旧，这是 skew 允许的中间状态，但不应持续超过一个维护窗口。

## 步骤 3 · 逐台升级 worker

### 3.1 驱逐 worker-1 上的业务 Pod

在管理机上：

```bash
kubectl drain worker-1 --ignore-daemonsets --delete-emptydir-data --timeout=300s
```

```text
node/worker-1 cordoned
Warning: ignoring DaemonSet-managed Pods: kube-system/calico-node-6xk2p, kube-system/kube-proxy-8wqzl
evicting pod demo/demoapp-6c9f7d8b5c-2xk9p
pod/demoapp-6c9f7d8b5c-2xk9p evicted
node/worker-1 drained
```

`drain` 做两件事：先 `cordon`（标记不可调度），再通过 Eviction API 逐个驱逐 Pod，期间遵守 PDB。被驱逐的 demoapp 会在其他节点重建，`watcher` 应保持 `200`。

```bash
kubectl get nodes worker-1
```

```text
NAME       STATUS                     ROLES    AGE   VERSION
worker-1   Ready,SchedulingDisabled   <none>   30d   v1.36.5
```

### 3.2 在 worker-1 上升级

```bash
sudo ./upgrade-node.sh 1.37.3 node
```

```text
== 切换软件源到 v1.37
包版本：1.37.3-1.1
== 升级 kubeadm
v1.37.3
[upgrade] Reading configuration from the "kubeadm-config" ConfigMap in namespace "kube-system"...
[upgrade] Skipping phase. Not a control plane node.
[upgrade/kubelet-config] The kubelet configuration for this node was successfully upgraded!
== 升级 kubelet / kubectl
完成：Kubernetes v1.37.3
```

worker 上的 `kubeadm upgrade node` 不带版本号：它从集群读取 kubelet 配置写入 `/var/lib/kubelet/config.yaml`，不会碰控制平面。

### 3.3 恢复调度

```bash
kubectl uncordon worker-1
```

```bash
kubectl get nodes
```

```text
NAME       STATUS   ROLES           AGE   VERSION
cp-1       Ready    control-plane   30d   v1.37.3
worker-1   Ready    <none>          30d   v1.37.3
worker-2   Ready    <none>          30d   v1.36.5
```

对 worker-2 重复 3.1～3.3。**不要并行**升级多台 worker，否则 PDB 可能同时卡住两台的驱逐，业务也可能没有地方调度。

## 步骤 4 · 收尾验证

```bash
kubectl get nodes
```

```text
NAME       STATUS   ROLES           AGE   VERSION
cp-1       Ready    control-plane   30d   v1.37.3
worker-1   Ready    <none>          30d   v1.37.3
worker-2   Ready    <none>          30d   v1.37.3
```

addon 镜像应随之更新：

```bash
kubectl -n kube-system get deploy coredns -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
```

```text
registry.k8s.io/coredns/coredns:v1.14.6
```

```bash
kubectl -n kube-system get ds kube-proxy -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
```

```text
registry.k8s.io/kube-proxy:v1.37.3
```

如果它们仍停在旧版本，说明 addon 被 Helm 或手工清单接管，需要按各自的方式单独升级。证书已被 `upgrade apply` 续期：

```bash
sudo kubeadm certs check-expiration | sed -n '2,3p'
```

```text
admin.conf                 Dec 01, 2027 10:05 UTC   364d            ca                      no
apiserver                  Dec 01, 2027 10:05 UTC   364d            ca                      no
```

最后跑一遍 [集群部署](./cluster-install#步骤-5--8-项验收) 中的 8 项验收，并清理观察用的 Pod：

```bash
kubectl -n demo delete pod watcher
```

### 插件兼容性核对

控制平面升级不会替你升级 CNI、Ingress 与 CSI：

| 组件 | 升级方式 | 检查点 |
| --- | --- | --- |
| CoreDNS | `kubeadm upgrade apply` 更新 addon | 是否自建 ConfigMap 覆盖 |
| kube-proxy | 随 kubeadm 更新 DaemonSet | 是否被 Cilium 替代 |
| CNI | 按 Calico/Cilium 发行版单独升级 | 发布说明中的 Kubernetes 支持矩阵 |
| Ingress | Helm 或清单单独升级 | ingress-nginx 已退役，见 [迁移指南](../platform/ingress-nginx-migration) |
| CSI | 驱动与 sidecar 分开升级 | external-provisioner 与快照 CRD 的兼容表 |
| 运行时 | containerd 与 kubelet 版本对齐 | `crictl version` 与 `kubelet --version` |

## 实验：只续期证书

集群长期不升级时，证书会在一年后过期，届时 `kubectl` 报 `x509: certificate has expired`。在每台控制面上：

```bash [renew-certs.sh]
#!/usr/bin/env bash
set -euo pipefail
kubeadm certs check-expiration
# 同时续期 /etc/kubernetes/pki 下的证书和 kubeconfig 文件中内嵌的客户端证书
kubeadm certs renew all
# 静态 Pod 不会自动加载新证书：把清单移走再放回，让 kubelet 重建控制面
mkdir -p /etc/kubernetes/manifests.tmp
mv /etc/kubernetes/manifests/*.yaml /etc/kubernetes/manifests.tmp/
sleep 20
mv /etc/kubernetes/manifests.tmp/*.yaml /etc/kubernetes/manifests/
rmdir /etc/kubernetes/manifests.tmp
if [ -n "${SUDO_USER:-}" ]; then
  cp /etc/kubernetes/admin.conf "/home/${SUDO_USER}/.kube/config"
  chown "${SUDO_USER}:" "/home/${SUDO_USER}/.kube/config"
fi
sleep 40
kubeadm certs check-expiration
```

```bash
sudo ./renew-certs.sh
```

`renew all` 会同时更新 `admin.conf`、`controller-manager.conf`、`scheduler.conf` 中内嵌的客户端证书，但正在运行的静态 Pod 不会重新读取证书文件，所以要让 kubelet 重建它们。kubelet 自己的客户端证书由 `rotateCertificates: true` 自动轮换。

## 实验：用快照恢复 etcd

模拟一次误操作，再用 1.1 的快照恢复。**只在实验集群做。**

**1. 制造事故**：删掉 demo 命名空间。

```bash
kubectl delete namespace demo
```

**2. 在 cp-1 上安装与集群同版本的 etcdutl**（恢复时 etcd 已停止，不能再借用 Pod 里的工具；`etcdctl snapshot restore` 也已在 etcd 3.6 中移除）：

```bash
sudo ./install-etcdutl.sh
```

```text
etcdutl version: 3.7.0
API version: 3.7
```

**3. 恢复**：

```bash [restore-etcd.sh]
#!/usr/bin/env bash
set -euo pipefail
SNAP="${1:?用法: restore-etcd.sh <快照文件>}"
command -v etcdutl >/dev/null || { echo "先运行 install-etcdutl.sh 安装 etcdutl" >&2; exit 1; }

etcdutl snapshot status "$SNAP" -w table

echo "== 停止控制面静态 Pod"
mkdir -p /etc/kubernetes/manifests.stopped
mv /etc/kubernetes/manifests/*.yaml /etc/kubernetes/manifests.stopped/
for _ in $(seq 1 30); do
  crictl ps --name 'etcd|kube-apiserver' -q | grep -q . || break
  sleep 2
done

echo "== 恢复数据目录"
mv /var/lib/etcd "/var/lib/etcd.broken.$(date +%s)"
etcdutl snapshot restore "$SNAP" --data-dir /var/lib/etcd

echo "== 启动控制面"
mv /etc/kubernetes/manifests.stopped/*.yaml /etc/kubernetes/manifests/
rmdir /etc/kubernetes/manifests.stopped
```

```bash
sudo ./restore-etcd.sh /var/backups/etcd-2026-12-01-100000.db
```

**4. 验证**（约 1 分钟后）：

```bash
kubectl get ns demo && kubectl -n demo get deploy
```

```text
NAME   STATUS   AGE
demo   Active   45m
NAME      READY   UP-TO-DATE   AVAILABLE   AGE
demoapp   2/2     2            2           45m
```

命名空间和应用都回来了。快照之后创建的对象全部丢失，这是 etcd 恢复的固有代价。三节点 etcd 需要在每个成员上用同一份快照恢复并重建集群，步骤见 [etcd 备份与恢复](./etcd-backup) 和 [官方文档](https://etcd.io/docs/latest/op-guide/recovery/)。

::: warning 回滚不是 downgrade
kubeadm 不支持把控制平面降回旧 minor。真正的回滚只有两条路：用升级前的 etcd 快照恢复并重装旧版本软件包，或者重建集群。一旦控制平面已写入新版本数据，用旧快照恢复才是唯一一致的选择。
:::

## 升级失败与回滚

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| `apt-get install kubeadm=1.37.x` 找不到包 | 软件源还是旧 minor | 按 2.1 切换软件源 |
| `upgrade apply` 预检失败 `etcd is not healthy` | etcd 成员异常或磁盘满 | 先修 etcd；`crictl ps` 看静态 Pod，`df -h` 看 `/var/lib/etcd` |
| 升级后 apiserver 起不来 | 证书过期、静态 Pod 清单被改 | `crictl logs` 看 apiserver；旧清单在 `/etc/kubernetes/tmp/` |
| kubelet `CrashLoop`，日志报 cgroup driver 不一致 | containerd 与 kubelet 配置不一致 | 统一为 `systemd` |
| `drain` 卡住，报 PDB 阻止驱逐 | 副本数不足或 PDB `minAvailable` 过高 | 先扩容副本或临时放宽 PDB，记录变更 |
| worker 升级后 `NotReady` | CNI 版本不兼容新 kubelet | 升级 CNI；`crictl logs` 看 sandbox 创建失败原因 |
| `kubectl` 报 `no matches for kind` | 客户端与 apiserver 版本偏差超 1 个 minor | 升级 kubectl |
| 升级后 CoreDNS `CrashLoop` | 自定义 Corefile 与新版插件不兼容 | 回退 ConfigMap，按新版语法修正后滚动重启 |

回滚的决策点要提前定：如果 30 分钟内无法让控制平面恢复 Ready，直接走快照恢复，而不是继续在故障集群上试命令。

## 验证清单

- [ ] 所有节点 `VERSION` 均为目标版本，`STATUS` 全 `Ready`。
- [ ] `kubectl -n kube-system get pods` 无非 Running 的静态 Pod 与 addon。
- [ ] CoreDNS 能解析 `kubernetes.default`，跨节点 Pod 互通。
- [ ] 入口返回预期状态码，证书链有效。
- [ ] `kubeadm certs check-expiration` 中所有证书剩余时间大于 30 天。
- [ ] etcd `endpoint health` 为 healthy，升级后的新快照已保存。
- [ ] 关键 Deployment 副本数恢复，PDB 不再阻止驱逐。

## 常见问题与排错

| 问题 | 回答 |
| --- | --- |
| 升级顺序能不能反过来？ | 不能。kubelet 不得新于 apiserver |
| 能不能跳过一个 minor？ | 不能。kubeadm 只支持逐 minor；跨版需要多次 apply |
| 控制平面节点要不要 drain？ | 单控制面集群通常直接 apply；多控制面时其余控制面先 drain 再 `upgrade node` |
| 升级后旧镜像能删吗？ | 回滚窗口结束后，用 `crictl rmi --prune` 清理未使用镜像 |
| 托管集群也要做这些吗？ | 控制平面由云厂商升级，节点池升级仍需 drain、PDB 与插件兼容检查 |

## 进阶挑战

1. 用 `kubeadm upgrade apply v1.37.3 --dry-run` 观察预检项，给每一项写一条对应的自动化检查命令。
2. 给 demoapp 加一个 `minAvailable: 2` 的 PDB，副本数保持 2，再 drain 一个节点，观察并解决卡住的问题。
3. 在独立目录恢复一份快照（`etcdutl snapshot restore --data-dir /tmp/etcd-test`），校验后删除，把它做成每周的备份验证任务。
4. 在 3 控制面集群（见 [kubeadm 高可用](./install/kubeadm)）上完成一次升级，记录第二、三台控制面与第一台的差异。

## 小结

- 升级的主线是「切软件源 → 控制平面先行 → worker 逐台 → 插件单独跟进」，version skew 决定了这个顺序。
- `upgrade plan` 告诉你目标与手动项，`upgrade apply` 负责第一台控制面，`upgrade node` 负责其余节点。
- etcd 快照用 Pod 里的 `etcdctl` 做、用 `etcdutl` 恢复；回滚的底气来自可验证的快照。

## 延伸阅读

- [kubeadm 集群升级官方文档](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-upgrade/)
- [Kubernetes 版本偏差策略](https://kubernetes.io/releases/version-skew-policy/)
- [etcd 灾难恢复](https://etcd.io/docs/latest/op-guide/recovery/)
- [kubeadm 证书管理](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-certs/)
- 相关章节：[集群部署](./cluster-install)、[etcd 备份与恢复](./etcd-backup)、[CNI 网络](../platform/cni)、[备份与恢复](../platform/backup)
