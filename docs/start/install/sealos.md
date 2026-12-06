---
level: "L1 · 入门"
difficulty: "进阶"
duration: "90 分钟"
prereq: "kubeadm 部署流程、容器镜像基础"
---

# Sealos：用集群镜像部署 Kubernetes

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/sealos/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/sealos)，文末「本文清单文件」一节有完整内容。
:::

Sealos 由 labring 社区维护，最出名的是「集群镜像」思路：把 Kubernetes 二进制、容器镜像、kubeadm 配置和安装脚本打包成一个 OCI 镜像（`labring/kubernetes:v1.33.6`），像 `docker run` 一样 `sealos run` 就能在一组机器上装出高可用集群。Helm、CNI、Ingress 等组件也做成同样的镜像，按顺序叠加运行。

::: warning 先看版本：Sealos 装不了 v1.37
本手册的基线是 Kubernetes v1.37，但 Sealos 目前**最高只能装到 v1.33**（2026-12 核对）：

| 项 | 现状 |
| --- | --- |
| Sealos CLI | 最新正式版 v5.1.1（2025-11）；之后只有 v5.1.2-rc 预发布 |
| `labring/kubernetes` 集群镜像 | 最高 `v1.33.6`，2025-11 之后没有新版本 |
| `labring/calico`、`labring/flannel` 等组件镜像 | 停在 2024 年的版本 |
| 项目重心 | 已转向 Sealos Cloud（云操作系统、DevBox、应用商店） |

所以本文的定位是：**维护存量 Sealos 集群、或者在离线环境快速拉起一套 v1.33 测试集群**。新建生产集群请用 [KubeKey](/start/install/kubekey)、[kubeadm](/start/install/kubeadm) 等能装 v1.37 的工具。v1.33 已经超出上游的维护期，装完要尽快规划迁移。
:::

本文用 Sealos v5.1.1 部署 **Kubernetes v1.33.6**，3 控制面 + 2 工作节点，地址沿用 [实验环境约定](/appendix/lab-environment)。CNI 不用 labring 的旧组件镜像，而是集群起来后直接装上游 Calico v3.33.1，和 [集群部署](/start/cluster-install) 一章用同一份配置。

::: warning 验证状态
命令和配置按 Sealos v5.1.1 官方文档、Docker Hub 上的镜像标签整理，**预期输出尚未在真实机器上逐条跑过**。遇到与本文不一致的输出，以 `sealos` 实际打印为准。
:::

<StepRows
  title="Sealos 部署流程"
  :steps="[
    '1 安装 sealos CLI<br/>v5.1.1|external',
    '2 sealos gen<br/>生成 Clusterfile|messagebus',
    '3 改网段<br/>保持 IPVS|messagebus',
    '4 sealos apply<br/>kubeadm + lvscare|cloud',
    '5 装 Calico<br/>v3.33.1|backend',
    '6 验收<br/>Ready + VIP|security',
  ]"
  :per-row="3"
/>

| 文件 | 说明 |
| --- | --- |
| `install-sealos.sh` | 下载并安装 sealos CLI（默认 v5.1.1，自动识别 amd64 / arm64） |
| `gen-clusterfile.sh` | 用 `sealos gen` 生成 Clusterfile，把网段改成实验环境约定的值，并检查 kube-proxy 是 IPVS |
| `clusterfile-excerpt.yaml` | Clusterfile 中本文关心的片段，供对照检查 |

CNI 用的是 [`labs/start/cluster-install/calico-custom-resources.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/start/cluster-install/calico-custom-resources.yaml)，与 [集群部署](/start/cluster-install) 共用。

## 集群镜像是怎么工作的

```mermaid
%% title: sealos run 做了什么
flowchart LR
  img("1 拉取集群镜像<br/>labring/kubernetes"):::external --> rootfs("2 分发 rootfs<br/>二进制 · 镜像 · 脚本"):::backend --> init("3 kubeadm init/join<br/>+ 本地 registry"):::cloud --> lvs("4 lvscare<br/>IPVS 负载均衡"):::security
```

- **rootfs**：镜像解开后是一棵目录树，包含 kubelet、kubeadm、containerd、所有系统镜像和安装脚本，Sealos 通过 SSH 分发到每台节点。
- **本地 registry**：每台控制面会跑一个 `sealos-registry`（端口 5000），集群需要的镜像都从这里拉，所以装好之后断网也能重建 Pod。
- **lvscare**：每台工作节点上运行一个 lvscare 静态 Pod，用 IPVS 把虚拟地址 `10.103.97.2:6443` 负载均衡到所有控制面，并做健康检查。工作节点通过 `/etc/hosts` 里的 `apiserver.cluster.local` 访问这个地址。所以 Sealos 的高可用**不需要额外的 VIP**，但它依赖 kube-proxy 的 IPVS 模式和内核 IPVS 模块。
- **Clusterfile**：每次 `run` / `apply` 之后，Sealos 把集群的最终状态写到 `/root/.sealos/default/Clusterfile`，后续增删节点、重置集群都以它为准。

## 和其他部署工具比

| 对比项 | Sealos | KubeKey | kubeasz | k3s / RKE2 |
| --- | --- | --- | --- | --- |
| 安装单位 | 集群镜像（OCI） | 二进制 + 在线下载或离线包 | Ansible + 离线目录 | 单个发行版二进制 |
| 底层 | kubeadm | kubeadm | 纯二进制 | 发行版自带 |
| 控制面高可用 | 工作节点 lvscare（IPVS），无需 VIP | local / kube-vip / haproxy | 节点上 kube-lb | 需要固定注册地址 |
| 离线 | 天然离线：镜像就是离线包 | 需要 `package.sh` 打包 | `ezdown -P` 打包 | 需要 airgap 镜像包 |
| 最高 Kubernetes 版本 | **v1.33** | v1.37 | v1.36（kubeasz 3.7.1） | 跟随上游 |
| 活跃度 | CLI 与集群镜像基本停更 | 活跃 | 活跃 | 活跃 |

一句话：Sealos 的「镜像即集群」在离线交付上体验最好，但版本已经跟不上；需要同样的离线体验又要新版本，选 KubeKey（离线包）或 kubeasz（`ezdown`）。

## 前置条件

| 项 | 要求 |
| --- | --- |
| 节点 | 3 控制面 + 2 工作节点；控制面 2C/4G 起，工作节点 2C/4G 起，`/var/lib` 所在磁盘 40G 起 |
| 系统 | amd64 或 arm64 的 Ubuntu、Debian、Rocky 等 systemd 发行版 |
| 部署节点 | 在第一台控制面 cp-1 上执行 `sealos`，用 root |
| SSH | 所有节点 root 密码相同，或 cp-1 已免密登录所有节点 |
| 状态 | **干净系统，不要预装 Docker / containerd**，Sealos 会自己装容器运行时 |
| 主机名 | 各节点主机名唯一，Sealos 用主机名作为节点名 |

## 步骤 1 · 安装 sealos CLI

在 cp-1 上以 root 执行：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/sealos
```

```bash
bash install-sealos.sh
```

脚本从 GitHub Release 下载 `sealos_5.1.1_linux_<arch>.tar.gz`，把 `sealos` 装到 `/usr/bin`。预期最后一行输出：

```text
5.1.1
```

## 步骤 2 · 生成 Clusterfile

最快的方式是一条 `sealos run` 直接装（见下方提示），但它会用 Sealos 的默认网段。本文先用 `sealos gen` 生成 Clusterfile，改好网段再 `apply`：

```bash
SSH_PASSWD='ChangeMe-root' bash gen-clusterfile.sh
```

已经配置了免密登录时，用密钥代替密码：

```bash
SSH_PK=/root/.ssh/id_ed25519 bash gen-clusterfile.sh
```

国内拉 Docker Hub 慢，把镜像仓库换成阿里云上的同步地址：

```bash
REGISTRY=registry.cn-shanghai.aliyuncs.com/labring SSH_PASSWD='ChangeMe-root' bash gen-clusterfile.sh
```

脚本做了三件事：`sealos gen` 生成 `Clusterfile`；把 `podSubnet` 改成 `10.244.0.0/16`、`serviceSubnet` 改成 `10.96.0.0/12`（Sealos 默认是 `100.64.0.0/10` 和 `10.96.0.0/22`）；检查 `KubeProxyConfiguration` 的 `mode` 是 `ipvs`。预期输出类似：

```text
== 检查关键字段
…: podSubnet: 10.244.0.0/16
…: serviceSubnet: 10.96.0.0/12
…: mode: ipvs
…: - 10.103.97.2/32
Clusterfile 已生成，确认无误后执行：sealos apply -f Clusterfile
```

::: tip 一条命令的快速版
不在乎网段时，可以跳过 Clusterfile，直接：

```bash
sealos run labring/kubernetes:v1.33.6 labring/helm:v3.19.2 \
  --masters 192.168.2.11,192.168.2.12,192.168.2.13 \
  --nodes 192.168.2.21,192.168.2.22 -p 'ChangeMe-root'
```

多个镜像按顺序执行，`labring/helm` 要放在依赖 Helm 的组件镜像前面。
:::

::: danger 不要把 kube-proxy 改成 nftables 或用 Cilium 替代 kube-proxy
lvscare 用 IPVS 实现 `10.103.97.2` 这个地址，`excludeCIDRs` 让 kube-proxy 清理 IPVS 规则时跳过它。把 kube-proxy 切到 nftables / iptables，或者用 `kubeProxyReplacement` 删掉 kube-proxy，都可能让工作节点连不上 API Server。labring 的 Cilium 镜像默认就会开启 kube-proxy 替换，这也是本文改用上游 Calico 的原因之一。
:::

## 步骤 3 · 检查 Clusterfile

打开生成的文件，对照 [`clusterfile-excerpt.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/install/sealos/clusterfile-excerpt.yaml) 看这几处：

```bash
less Clusterfile
```

- `Cluster.spec.hosts`：`master` 角色是 3 台控制面，`node` 角色是 2 台工作节点。
- `Cluster.spec.image`：只有 `kubernetes` 和 `helm` 两个镜像，没有 CNI，CNI 在下一步之后单独装。
- `ClusterConfiguration.networking`：网段已改好。
- `KubeProxyConfiguration`：`mode: ipvs`，`excludeCIDRs` 包含 `10.103.97.2/32`。

想把 `k8s-api.home.arpa` 也写进 API Server 证书，在 `ClusterConfiguration.apiServer.certSANs` 里追加即可，生成的文件里已经有 `apiserver.cluster.local`、`10.103.97.2`、`127.0.0.1`。

## 步骤 4 · 安装集群

```bash
sealos apply -f Clusterfile
```

Sealos 会拉取集群镜像、把 rootfs 分发到每台节点、安装 containerd 和本地 registry、`kubeadm init` 第一台控制面、其余控制面和工作节点 `kubeadm join`，最后在工作节点上放好 lvscare 静态 Pod。看到类似下面的输出就是成功了：

```text
… succeeded in creating a new cluster, enjoy it!
```

此时节点会是 `NotReady`，因为还没有 CNI：

```bash
kubectl get nodes
```

```text
NAME       STATUS     ROLES           AGE   VERSION
cp-1       NotReady   control-plane   3m    v1.33.6
cp-2       NotReady   control-plane   2m    v1.33.6
cp-3       NotReady   control-plane   2m    v1.33.6
worker-1   NotReady   <none>          1m    v1.33.6
worker-2   NotReady   <none>          1m    v1.33.6
```

## 步骤 5 · 安装 Calico

和 [集群部署](/start/cluster-install) 一章完全相同：先装 tigera-operator，再应用改过 Pod 网段的 custom-resources。

```bash
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/tigera-operator.yaml
```

```bash
kubectl create -f ../../start/cluster-install/calico-custom-resources.yaml
```

```bash
kubectl wait --for=condition=Ready nodes --all --timeout=300s
```

预期每个节点一行 `condition met`。`calico-custom-resources.yaml` 里的 `cidr: 10.244.0.0/16` 必须和 Clusterfile 的 `podSubnet` 一致。

::: tip 拉不到 quay.io / docker.io 的镜像
Calico 的镜像来自 `quay.io` 和 `docker.io`，不在 Sealos 的本地 registry 里。网络受限时，先在联网机器上 `sealos pull` / `sealos save` 一个包含这些镜像的组件镜像，或者把镜像推到内网仓库后修改 `Installation.spec.registry`。
:::

## 步骤 6 · 验收

```bash
kubectl get nodes -o wide
```

预期 5 个节点全部 `Ready`，版本 `v1.33.6`。

确认 kube-proxy 是 IPVS：

```bash
kubectl -n kube-system get cm kube-proxy -o jsonpath='{.data.config\.conf}' | grep '^mode'
```

```text
mode: ipvs
```

在任意一台**工作节点**上确认 lvscare 和 `apiserver.cluster.local`：

```bash
grep apiserver.cluster.local /etc/hosts
```

```text
10.103.97.2 apiserver.cluster.local
```

```bash
ipvsadm -Ln -t 10.103.97.2:6443
```

预期输出：

```text
TCP  10.103.97.2:6443 rr
  -> 192.168.2.11:6443            Masq    1      …
  -> 192.168.2.12:6443            Masq    1      …
  -> 192.168.2.13:6443            Masq    1      …
```

工作节点上没有 `ipvsadm` 时先装：`apt install -y ipvsadm`（Rocky 用 `dnf install -y ipvsadm`）。最后跑一遍 [统一验收](/start/install/#部署完成后的统一验收)。

### 故障演练：关掉一台控制面

1. 把 cp-2 关机：`poweroff`。
2. 在 worker-1 上再看 IPVS 规则：`ipvsadm -Ln -t 10.103.97.2:6443`。预期十几秒内 `192.168.2.12` 的权重变成 0 或从列表消失。
3. 在 cp-1 上 `kubectl get nodes`，cp-2 变成 `NotReady`，其余节点不受影响，业务 Pod 照常运行。
4. 把 cp-2 开机，lvscare 健康检查通过后会自动把它加回来。

## 日常运维

| 操作 | 命令 |
| --- | --- |
| 增加工作节点 | `sealos add --nodes 192.168.2.23` |
| 增加控制面 | `sealos add --masters 192.168.2.14`（保持控制面为奇数台） |
| 删除工作节点 | `sealos delete --nodes 192.168.2.23` |
| 删除控制面 | `sealos delete --masters 192.168.2.14` |
| 查看本地镜像 | `sealos images` |
| 导出离线包 | `sealos pull labring/kubernetes:v1.33.6` 后 `sealos save -o kubernetes.tar labring/kubernetes:v1.33.6` |
| 离线导入 | `sealos load -i kubernetes.tar`，再 `sealos run` 或 `sealos apply` |
| 重置（销毁）集群 | `sealos reset`（清空所有节点上的 Kubernetes 数据） |

- 新节点同样要求干净系统、主机名唯一、SSH 能登录。增删节点后 Sealos 会更新 `/root/.sealos/default/Clusterfile` 和 lvscare 的后端列表。
- 升级：Sealos 只能升级到集群镜像已有的版本，也就是最多到 v1.33.x。要上更高版本，需要用 kubeadm 在节点上手动升级（集群底层就是 kubeadm，参见 [集群升级](/start/upgrade)），或者用新工具新建集群再迁移工作负载（参见 [Velero](/platform/velero)）。
- 升级或删除节点前先做 [etcd 备份](/start/etcd-backup)。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 拉镜像超时 | 访问 Docker Hub 慢 | `REGISTRY=registry.cn-shanghai.aliyuncs.com/labring` 重新生成 Clusterfile |
| `ssh: handshake failed` | 密码不对，或节点禁止 root 密码登录 | 改用 `SSH_PK`，先 `ssh-copy-id` 到所有节点 |
| 安装报容器运行时冲突 | 节点上预装了 Docker 或 containerd | 用干净系统；或卸载后 `sealos reset` 再重装 |
| 节点一直 `NotReady` | 还没装 CNI，或 Calico 网段和 `podSubnet` 不一致 | 完成步骤 5；对照两处 CIDR |
| 工作节点 kubelet 报连不上 `apiserver.cluster.local` | lvscare 没起来，或 kube-proxy 被改成了非 IPVS 模式 | `crictl ps --name lvscare`；`ipvsadm -Ln`；确认 kube-proxy `mode: ipvs` |
| 想要 v1.34 以上 | `labring/kubernetes` 没有对应镜像 | 换 [KubeKey](/start/install/kubekey) 或 [kubeadm](/start/install/kubeadm)；不建议自己构建集群镜像用于生产 |

## 进阶挑战

1. 用 `sealos save` 导出 `kubernetes` 和 `helm` 两个镜像，在一台断网的虚拟机上 `sealos load` 后完成单机安装（`sealos run ... --single`）。
2. 用 `sealos add --nodes` 加入第三台工作节点，确认它的 `/etc/hosts` 和 IPVS 规则与其他工作节点一致。
3. 读一读集群镜像的 rootfs：`sealos create labring/kubernetes:v1.33.6` 会把镜像挂载出来，看看 `scripts/`、`etc/kubeadm.yml` 里装了什么。
4. 对比 [KubeKey](/start/install/kubekey) 的离线包流程，写下两者在「打包 → 传输 → 安装 → 升级」四个环节的差异。

## 小结

- Sealos 把整个集群打包成 OCI 镜像，`sealos run` / `sealos apply` 一步装出 kubeadm 高可用集群，天然适合离线交付。
- 控制面高可用靠工作节点上的 lvscare + IPVS，不需要额外 VIP，但要求 kube-proxy 保持 IPVS 模式。
- 集群镜像最高只到 v1.33，CLI 和组件镜像基本停更；本手册只把它用于维护存量集群和离线测试，新集群请选 KubeKey 等工具。

## 延伸阅读

- 官方仓库：https://github.com/labring/sealos
- 文档（集群生命周期管理）：https://sealos.io/docs/self-hosting/lifecycle-management/
- lvscare 原理：https://sealos.io/docs/self-hosting/lifecycle-management/reference/lvscare
- 集群镜像标签：https://hub.docker.com/r/labring/kubernetes/tags

## 本文清单文件

以下文件位于仓库的 [`labs/install/sealos/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/sealos)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/sealos
```

::: details install-sealos.sh

````bash [install-sealos.sh]
#!/usr/bin/env bash
# 在第一台控制面（cp-1）上以 root 执行：下载并安装 sealos CLI
# 用法：bash install-sealos.sh            # 默认 v5.1.1
#       SEALOS_VERSION=5.1.1 bash install-sealos.sh
set -euo pipefail

VERSION="${SEALOS_VERSION:-5.1.1}"
case "$(uname -m)" in
  x86_64)  ARCH=amd64 ;;
  aarch64) ARCH=arm64 ;;
  *) echo "不支持的架构：$(uname -m)"; exit 1 ;;
esac

TMP=$(mktemp -d)
trap 'rm -rf "${TMP}"' EXIT
curl -fL -o "${TMP}/sealos.tar.gz" \
  "https://github.com/labring/sealos/releases/download/v${VERSION}/sealos_${VERSION}_linux_${ARCH}.tar.gz"
tar -xzf "${TMP}/sealos.tar.gz" -C "${TMP}" sealos
install -m 0755 "${TMP}/sealos" /usr/bin/sealos
sealos version --short
````

:::

::: details gen-clusterfile.sh

````bash [gen-clusterfile.sh]
#!/usr/bin/env bash
# 生成 Clusterfile，并把网段改成实验环境约定的值；kube-proxy 保持 IPVS
# 用法：SSH_PASSWD='ChangeMe-root' bash gen-clusterfile.sh
#       （改用密钥：先 ssh-copy-id 到所有节点，再加 SSH_PK=/root/.ssh/id_ed25519）
set -euo pipefail

REGISTRY="${REGISTRY:-docker.io/labring}"   # 国内可换成 registry.cn-shanghai.aliyuncs.com/labring
K8S_IMAGE="${REGISTRY}/kubernetes:v1.33.6"   # labring/kubernetes 目前最高只到 v1.33.x
HELM_IMAGE="${REGISTRY}/helm:v3.19.2"
MASTERS="192.168.2.11,192.168.2.12,192.168.2.13"
NODES="192.168.2.21,192.168.2.22"

auth=()
if [[ -n "${SSH_PK:-}" ]]; then
  auth=(--pk "${SSH_PK}")
else
  auth=(--passwd "${SSH_PASSWD:?请设置 SSH_PASSWD 或 SSH_PK}")
fi

sealos gen "${K8S_IMAGE}" "${HELM_IMAGE}" \
  --masters "${MASTERS}" --nodes "${NODES}" "${auth[@]}" > Clusterfile

# Pod / Service 网段与实验环境约定保持一致（Sealos 默认 100.64.0.0/10 与 10.96.0.0/22）
sed -i -E 's#^(\s*)podSubnet: .*#\1podSubnet: 10.244.0.0/16#; s#^(\s*)serviceSubnet: .*#\1serviceSubnet: 10.96.0.0/12#' Clusterfile

echo "== 检查关键字段"
grep -nE 'podSubnet|serviceSubnet|^mode:|10\.103\.97\.2' Clusterfile
if ! grep -qE '^mode: "?ipvs"?' Clusterfile; then
  echo "警告：KubeProxyConfiguration 不是 ipvs，请手动确认后再 apply" >&2
  exit 1
fi
echo "Clusterfile 已生成，确认无误后执行：sealos apply -f Clusterfile"
````

:::

::: details clusterfile-excerpt.yaml

````yaml [clusterfile-excerpt.yaml]
# sealos gen 生成的 Clusterfile 中本文关心的片段（其余字段保持生成值）
# gen-clusterfile.sh 会自动改好 podSubnet / serviceSubnet，这里供对照检查
apiVersion: apps.sealos.io/v1beta1
kind: Cluster
metadata:
  name: default
spec:
  hosts:
    - ips: [192.168.2.11:22, 192.168.2.12:22, 192.168.2.13:22]
      roles: [master, amd64]
    - ips: [192.168.2.21:22, 192.168.2.22:22]
      roles: [node, amd64]
  image:
    - docker.io/labring/kubernetes:v1.33.6
    - docker.io/labring/helm:v3.19.2
  ssh:
    user: root
    port: 22
    passwd: ChangeMe-root
---
apiVersion: kubeadm.k8s.io/v1beta3   # apiVersion 以 sealos gen 生成的为准
kind: ClusterConfiguration
networking:
  dnsDomain: cluster.local
  podSubnet: 10.244.0.0/16
  serviceSubnet: 10.96.0.0/12
---
apiVersion: kubeproxy.config.k8s.io/v1alpha1
kind: KubeProxyConfiguration
# Sealos 默认就是 IPVS，并把 lvscare 的 VIP 排除在 kube-proxy 的清理范围之外
mode: ipvs
ipvs:
  excludeCIDRs:
    - 10.103.97.2/32
````

:::
