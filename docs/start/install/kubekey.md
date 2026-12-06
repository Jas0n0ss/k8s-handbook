---
level: "L1 · 入门"
difficulty: "进阶"
duration: "100 分钟"
prereq: "kubeadm 部署流程"
---

# KubeKey：KubeSphere 的一键部署工具

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/kubekey/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubekey)，文末「本文清单文件」一节有完整内容。
:::

KubeKey（命令名 `kk`）是 KubeSphere 社区维护的集群部署工具，用 Go 写成，单个二进制。它底层调用 kubeadm，但把「装依赖包、装容器运行时、装 etcd、配高可用入口、装 CNI 和存储」都收进一条 `kk create cluster`，并提供国内下载源（`zone: cn`）、离线包和 Web 安装界面。v4 重写了执行框架：用 `Inventory`（机器清单）+ `Config`（集群配置）两份 YAML 描述集群，内部按 playbook / role / task 执行，概念上接近 Ansible，但不需要在部署节点装 Ansible。

本文用 KubeKey v4.0.10 部署 **Kubernetes v1.37.3**，按 3 控制面（etcd 同机）+ 2 工作节点，API Server 用 kube-vip 提供 VIP `192.168.2.100`，地址沿用 [实验环境约定](/appendix/lab-environment)。

::: warning 验证状态
本文的命令和配置字段按 KubeKey v4.0.10 官方文档与内置默认配置整理（2026-12 核对），**预期输出尚未在真实机器上逐条跑过**。遇到与本文不一致的输出，以 `kk` 实际打印为准，并欢迎提 Issue。
:::

<StepRows
  title="KubeKey 部署流程"
  :steps="[
    '1 准备节点<br/>SSH 免密 · 时间同步|external',
    '2 下载 kk<br/>KKZONE=cn|backend',
    '3 写 inventory<br/>5 台主机 · 分组|messagebus',
    '4 写 config<br/>版本 · VIP · 网段|messagebus',
    '5 kk create cluster<br/>预检 → 安装|cloud',
    '6 验收<br/>Ready + 插件|security',
  ]"
  :per-row="3"
/>

| 文件 | 说明 |
| --- | --- |
| `prepare-node.sh` | 在 cp-1 上生成密钥、推送到所有节点并检查免密、时间同步、swap |
| `inventory.yaml` | 机器清单：5 台主机的 SSH 连接信息与分组 |
| `config.yaml` | 集群配置：v1.37.3、kube-vip VIP、IPVS、Calico、网段 |

## 和其他部署工具比

KubeKey 在本章工具里的位置：比 kubeadm 省事，比 Kubespray / kubeasz 少一层 Ansible，比 RKE2 / k3s 更接近「原生 kubeadm 集群」。

| 对比项 | KubeKey | kubeadm | Kubespray / kubeasz | RKE2 / k3s | Talos |
| --- | --- | --- | --- | --- | --- |
| 执行方式 | 单二进制 `kk`，SSH 到各节点 | 每台节点手动执行 | Ansible playbook | 每台节点装一个发行版二进制 | 通过 API 下发机器配置 |
| 集群形态 | 标准 kubeadm 集群 | 标准 kubeadm 集群 | Kubespray 用 kubeadm；kubeasz 纯二进制 | 发行版自带组件 | 不可变 OS |
| 高可用入口 | 内置 local / kube-vip / haproxy 三选一 | 自己装 kube-vip 或 LB | 内置（nginx / haproxy / kube-lb） | 需要固定注册地址 | 内置 VIP |
| 国内网络 | `zone: cn` 走国内源，离线包 | 自己准备镜像 | kubeasz 好，Kubespray 需自备 | 需配置镜像源 | 需配置镜像源 |
| 适合 | 想要一条命令装好、以后可能上 KubeSphere | 学原理 | 熟悉 Ansible | 合规、边缘 | 不可变基础设施 |

和 kubeasz 最接近：都对国内网络友好、都有离线包。区别是 kubeasz 用 Ansible + 纯二进制安装，控制面组件是 systemd 服务；KubeKey 用 kubeadm 安装，控制面是静态 Pod，证书、升级方式与 [kubeadm](/start/install/kubeadm) 一章完全一致。

## 前置条件

| 项 | 要求 |
| --- | --- |
| 节点 | 3 控制面 + 2 工作节点；控制面 2C/4G 起，工作节点 2C/4G 起，磁盘 40G 起 |
| 系统 | Ubuntu 20.04/22.04/24.04、Debian 11/12、Rocky/Alma 8–9 等 deb/rpm 发行版，节点之间可以不同 |
| 部署节点 | 复用 cp-1，能用 root SSH 免密登录所有节点（包括自己） |
| 网络 | 所有节点同一网段互通；`192.168.2.100` 未被占用；Pod / Service 网段不与 `192.168.2.0/24` 重叠 |
| 状态 | 干净系统，没装过 Docker、containerd 或其他 Kubernetes 发行版 |
| 版本 | KubeKey v4.0.10 支持 Kubernetes v1.23.x–v1.37.x，本文用 v1.37.3 |

`socat`、`conntrack`、`ipset`、`ebtables`、`chrony`、`ipvsadm` 这些依赖包不用手动装，KubeKey 初始化节点时会自动安装；完全离线时用官方的系统依赖 ISO（见文末「离线安装」）。

## 步骤 1 · 准备节点

下面的命令都在 **cp-1** 上以 root 执行（`sudo -i`）。KubeKey 通过 SSH 登录各节点执行任务，所以先让 cp-1 能免密登录所有节点：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/kubekey
```

```bash
bash prepare-node.sh
```

脚本会生成 `~/.ssh/id_ed25519`（已有则跳过），逐台执行 `ssh-copy-id`（此时要输入各节点 root 密码），最后打印每台节点的主机名、时间同步状态和 swap 数量。预期输出：

```text
192.168.2.11 cp-1 ntp=yes swap=0
192.168.2.12 cp-2 ntp=yes swap=0
192.168.2.13 cp-3 ntp=yes swap=0
192.168.2.21 worker-1 ntp=yes swap=0
192.168.2.22 worker-2 ntp=yes swap=0
```

- 主机名重复：用 `hostnamectl set-hostname` 改掉，KubeKey 用 inventory 里的名字作为节点名，但重复的系统主机名会让日志难以排查。
- `ntp=no`：先装好并启动 chrony。
- `swap` 不为 0 不用处理，KubeKey 会关闭 swap 并注释 `/etc/fstab`。

## 步骤 2 · 下载 kk

能访问 GitHub 时，直接下载指定版本（推荐固定版本，便于复现）：

```bash
curl -fLO https://github.com/kubesphere/kubekey/releases/download/v4.0.10/kubekey-v4.0.10-linux-amd64.tar.gz
```

```bash
tar -xzf kubekey-v4.0.10-linux-amd64.tar.gz
```

国内网络访问 GitHub 慢时，用官方脚本走国内源。命令行安装用不到 Web 界面和离线打包脚本，可以跳过：

```bash
export KKZONE=cn
curl -sfL https://get-kk.kubesphere.io | SKIP_WEB_INSTALLER=true SKIP_PACKAGE=true sh -
```

验证：

```bash
./kk version
```

预期能看到 `v4.0.10`（官方脚本默认下载最新版，版本号可能更高）。

## 步骤 3 · 写 inventory

v4 的 inventory 是一个 Kubernetes 风格的 YAML。可以先用 `./kk create inventory -o .` 生成模板再改，本文直接使用仓库里改好的 [`inventory.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/install/kubekey/inventory.yaml)：

```yaml [inventory.yaml]
spec:
  hosts:
    cp-1:
      connector:
        type: ssh
        host: 192.168.2.11
        port: 22
        user: root
        private_key: /root/.ssh/id_ed25519
      internal_ipv4: 192.168.2.11
    # cp-2、cp-3、worker-1、worker-2 同理
  groups:
    k8s_cluster:
      groups: [kube_control_plane, kube_worker]
    kube_control_plane:
      hosts: [cp-1, cp-2, cp-3]
    kube_worker:
      hosts: [worker-1, worker-2]
    etcd:
      hosts: [cp-1, cp-2, cp-3]
```

几个容易填错的地方：

- `spec.hosts` 的 key（`cp-1`）就是将来的节点名，只能用小写字母、数字、`-` 和 `.`。
- `internal_ipv4` 会写进各节点的 `/etc/hosts`，必须是节点之间互通的内网地址。
- 只有 3 台机器时，把 cp-1～cp-3 同时写进 `kube_worker`，控制面就会去掉污点、兼跑业务 Pod。
- `etcd` 组成员数必须是奇数。KubeKey 默认用 systemd 二进制方式在这些节点上装 etcd（`etcd.deployment_type: external`），而不是 kubeadm 的静态 Pod。

## 步骤 4 · 写 config

生成指定版本的默认配置，可以看到全部可改字段：

```bash
./kk create config --with-kubernetes v1.37.3 -o .
```

这会生成 `config-v1.37.3.yaml`。本文只需要改少数几项，直接用仓库里的 [`config.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/install/kubekey/config.yaml)：

```yaml [config.yaml]
spec:
  zone: "cn"
  kubernetes:
    kube_version: v1.37.3
    cluster_name: k8s-01
    apiserver:
      certSANs: [192.168.2.100, k8s-api.home.arpa]
    kube_proxy:
      mode: ipvs
    control_plane_endpoint:
      host: lb.kubesphere.local
      type: kube-vip
      kube_vip:
        address: 192.168.2.100
        mode: ARP
        env:
          # …其余默认项照抄，见文末完整文件
          svc_enable: "false"
  cni:
    type: calico
    pod_cidr: 10.244.0.0/16
    service_cidr: 10.96.0.0/12
```

逐项说明：

| 字段 | 本文取值 | 说明 |
| --- | --- | --- |
| `zone` | `cn` | 二进制和镜像优先走国内源；能直连 GitHub 和 `registry.k8s.io` 时改成 `""` |
| `kube_proxy.mode` | `ipvs` | KubeKey 默认就是 IPVS，这里显式写出，与本手册其他章节保持一致 |
| `control_plane_endpoint.type` | `kube-vip` | 三种高可用入口之一，见下表 |
| `kube_vip.address` | `192.168.2.100` | kube-vip 在控制面之间漂移的 VIP，网卡自动探测 |
| `kube_vip.env.svc_enable` | `"false"` | LoadBalancer Service 交给 [MetalLB](/platform/metallb)，kube-vip 只管 API Server |
| `cni.pod_cidr` / `service_cidr` | `10.244.0.0/16` / `10.96.0.0/12` | KubeKey 默认是 `10.233.64.0/18` / `10.233.0.0/18`，这里改成实验环境约定的网段 |

`control_plane_endpoint.type` 的三种取值：

| 取值 | 原理 | 什么时候用 |
| --- | --- | --- |
| `local`（默认） | 控制面把 `lb.kubesphere.local` 解析到 `127.0.0.1`；工作节点解析到第一台控制面 | 单控制面或已有外部 LB（填 `local.address`） |
| `kube-vip` | 控制面上跑 kube-vip 静态 Pod，ARP 宣告 VIP | 同一二层网络、有一个空闲 IP，本文采用 |
| `haproxy` | 每个工作节点跑本地 haproxy，转发到所有控制面 | 没有空闲 IP 可做 VIP |

::: tip env 为什么整组写出
`kube_vip.env` 是一组环境变量，只写 `svc_enable` 一项时，有可能把其余默认项（端口、`cp_enable` 等）一起覆盖掉。仓库里的 `config.yaml` 把默认值照抄了一遍，只改了 `svc_enable`。
:::

## 步骤 5 · 安装

```bash
./kk create cluster -i inventory.yaml -c config.yaml
```

`kk` 会先做预检（系统、内核、端口、运行时兼容性），再依次执行：初始化节点（依赖包、内核参数、关闭 swap）→ 下载二进制和镜像 → 安装 etcd → 安装 containerd → `kubeadm init` 第一台控制面 → 其余控制面和工作节点 `kubeadm join` → 部署 kube-vip → 安装 Calico、CoreDNS、NodeLocalDNS、本地存储类。

整个过程 10–20 分钟，取决于下载速度。判断成功的标准：命令退出码为 0，最后没有 `failed` 的任务。

```bash
echo $?
```

预期输出 `0`。

失败时往上翻，找到第一个报错的任务名和节点，修好之后直接重跑同一条 `kk create cluster`，已完成的步骤会被跳过或幂等执行。实在需要从头来：

```bash
./kk delete cluster -i inventory.yaml -c config.yaml --all --with-data
```

::: danger
`delete cluster --with-data` 会清空所有节点上的 Kubernetes 和 etcd 数据，只在还没跑业务的新集群上用。
:::

## 步骤 6 · 验收

在 cp-1 上执行（KubeKey 已把 kubeconfig 放到 `~/.kube/config`）：

```bash
kubectl get nodes -o wide
```

预期输出：

```text
NAME       STATUS   ROLES           AGE   VERSION   INTERNAL-IP
cp-1       Ready    control-plane   12m   v1.37.3   192.168.2.11
cp-2       Ready    control-plane   11m   v1.37.3   192.168.2.12
cp-3       Ready    control-plane   11m   v1.37.3   192.168.2.13
worker-1   Ready    worker          10m   v1.37.3   192.168.2.21
worker-2   Ready    worker          10m   v1.37.3   192.168.2.22
```

确认 kube-proxy 用的是 IPVS：

```bash
kubectl -n kube-system get cm kube-proxy -o jsonpath='{.data.config\.conf}' | grep '^mode'
```

预期输出：

```text
mode: ipvs
```

确认 VIP 生效（在 3 台控制面中的任意一台执行，只有当前 leader 那台会有输出）：

```bash
ip -4 addr | grep 192.168.2.100
```

```bash
kubectl --server https://192.168.2.100:6443 get --raw='/readyz' ; echo
```

预期输出 `ok`。再看系统组件：

```bash
kubectl get pods -A
```

预期：`calico-system` 里的 `calico-node-*`、`kube-system` 里的 `kube-vip-cp-*`、`coredns-*`、`nodelocaldns-*` 全部 Running。最后跑一遍 [统一验收](/start/install/#部署完成后的统一验收)。

### 故障演练：关掉 VIP 所在的控制面

1. 找到持有 VIP 的节点（上一步 `ip addr` 有输出的那台），假设是 cp-1，关机：`poweroff`。
2. 在另一台控制面上持续访问 VIP：

   ```bash
   while true; do kubectl --server https://192.168.2.100:6443 get --raw='/readyz' --request-timeout=2s; echo " $(date +%T)"; sleep 1; done
   ```

3. 预期：几秒内出现少量超时，随后恢复为 `ok`；在 cp-2 或 cp-3 上 `ip addr` 能看到 VIP 已经漂过来。
4. 把 cp-1 开机，`kubectl get nodes` 中它重新变为 `Ready`。

## 日常运维

| 操作 | 命令 |
| --- | --- |
| 增加节点 | 在 `inventory.yaml` 的 `hosts` 和对应分组里加上新节点，再 `./kk add nodes -i inventory.yaml -c config.yaml` |
| 增加节点（命令行指定角色） | `./kk add nodes --worker worker-3 -i inventory.yaml -c config.yaml --override`（`--override` 会把新节点写回 inventory） |
| 删除节点 | `./kk delete nodes worker-3 -i inventory.yaml -c config.yaml` |
| 升级 Kubernetes | `./kk upgrade cluster -i inventory.yaml -c config.yaml --with-kubernetes v1.37.x` |
| 连同 etcd、containerd、CNI 一起升级 | 上一条命令加 `--all`，或 `--set upgrade.cni=true` 单独打开 |
| 销毁集群 | `./kk delete cluster -i inventory.yaml -c config.yaml --all --with-data` |
| v3 配置迁移到 v4 | `./kk create convert`，把 v3 的 `config-sample.yaml` 转成 inventory + config |

升级注意：

- kubeadm 一次只能跨一个小版本。目标版本跨多个小版本时，KubeKey 会自动逐个小版本升级。
- KubeKey 逐台升级控制面，但**工作节点是并行升级、不会自动 drain**。业务副本不足时先手动 `kubectl drain`，或一次只把一台工作节点留在 inventory 里升级。
- 升级前先做 [etcd 备份](/start/etcd-backup)。KubeKey 装的 etcd 本身也会每 30 分钟在 `/var/lib/etcd-backup` 做一次快照，保留 5 份。
- 每次执行 `create cluster` / `add nodes`，KubeKey 会把 `kubeadm-config.yaml` 备份到各控制面的 `/etc/kubekey/backup/kubernetes/`，集群出问题时可以拿来对照。

## 离线安装

离线环境分三步：在能联网的机器上打包 → 拷到内网 → 用离线包安装。

1. 在联网机器上写一份只含 `spec.download` 的打包配置（要哪些 Kubernetes 版本、CNI、运行时、架构、系统依赖 ISO），然后执行官方的 `package.sh config.yaml` 生成 `artifact.tgz`。不想手写可以用 https://get-images.kubesphere.io 勾选生成。
2. 把 `artifact.tgz` 和 `kk` 拷到内网的部署节点。
3. 镜像推到内网仓库，再带上离线包安装：

   ```bash
   ./kk artifact images --push -c config.yaml -a kubekey-artifact.tgz
   ```

   ```bash
   ./kk create cluster -a kubekey-artifact.tgz -i inventory.yaml -c config.yaml
   ```

内网没有镜像仓库时，可以在 inventory 里加 `image_registry` 组、在 config 里设置 `image_registry.type: harbor`（或 `docker-registry`），让 KubeKey 顺手把仓库也装上。离线细节以官方文档 `docs/en/installation/offline.md` 为准。

## 图形化安装（Web Installer）

v4 的发布包里带了 Web 安装界面，适合给不熟悉命令行的同事演示：

```bash
./kk web --schema-path web-installer/schema --ui-path web-installer/dist
```

浏览器打开它打印的地址，按页面填写节点和组件即可。注意 Web 界面目前**不支持增删节点和升级**，这些操作仍要回到命令行；官方文档给了从 Web 安装结果导出 inventory / config 的方法。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 下载二进制或镜像超时 | 访问 GitHub、`registry.k8s.io` 慢 | `config.yaml` 里设 `zone: "cn"`，下载 kk 前 `export KKZONE=cn` |
| 预检报 SSH 连接失败 | 部署节点没有免密到目标节点，或 `private_key` 路径不对 | 重跑 `prepare-node.sh`；确认 inventory 里的 `private_key` 存在 |
| 预检报运行时不兼容 | 节点上已装了别的 Docker / containerd | 用干净系统；或卸载旧运行时后重跑 |
| 节点一直 `NotReady` | Calico 没起来，常见是 Pod 网段和物理网络冲突 | `kubectl -n calico-system get pod`；确认 `pod_cidr` 不和 `192.168.2.0/24` 重叠 |
| 从集群外用 VIP 访问报 x509 | 证书里没有这个地址 | 把地址加进 `apiserver.certSANs`，再按 [证书维护](/start/upgrade) 重新签发 |
| VIP 没有出现在任何节点 | kube-vip 没探测到正确网卡，或 IP 被占用 | `kubectl -n kube-system logs kube-vip-cp-1`；`arping 192.168.2.100` 确认没被别的机器占用 |
| 想重来一次 | — | `./kk delete cluster ... --all --with-data` 后重新 `create cluster` |

## 进阶挑战

1. 把 `control_plane_endpoint.type` 改成 `haproxy`，重新部署一套集群，对比工作节点 `/etc/hosts` 和 kube-vip 方案的区别。
2. 用 `./kk add nodes` 加入第三台工作节点，再用 `./kk delete nodes` 把它安全移除。
3. 部署一套 v1.36 集群，再用 `./kk upgrade cluster --with-kubernetes v1.37.3` 升级，观察工作节点是否被 drain。
4. 在这套集群上安装 KubeSphere（`ks-core` Helm Chart），体验图形化多租户管理。

## 小结

- KubeKey 用 `Inventory` + `Config` 两份 YAML 描述集群，一条 `kk create cluster` 完成从系统初始化到 CNI 的全部工作。
- 装出来的是标准 kubeadm 集群，证书、升级和排错方法与 [kubeadm](/start/install/kubeadm) 相同。
- 高可用入口内置 local / kube-vip / haproxy 三种，kube-proxy 默认 IPVS。
- 对国内网络友好：`zone: cn`、离线包、Web 安装界面。增删节点和升级仍以命令行为准。

## 延伸阅读

- 官方仓库：https://github.com/kubesphere/kubekey
- 配置参考：仓库中 `docs/en/reference/config.md`
- 在线 / 离线 / 增删节点 / 升级：仓库中 `docs/en/installation/`

## 本文清单文件

以下文件位于仓库的 [`labs/install/kubekey/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubekey)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/kubekey
```

::: details prepare-node.sh

````bash [prepare-node.sh]
#!/usr/bin/env bash
# 在部署节点（cp-1）上以 root 执行：生成密钥、推送到所有节点、检查免密和时间同步
# 用法：bash prepare-node.sh
set -euo pipefail

NODES=(192.168.2.11 192.168.2.12 192.168.2.13 192.168.2.21 192.168.2.22)

[[ -f ~/.ssh/id_ed25519 ]] || ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519

for ip in "${NODES[@]}"; do
  ssh-copy-id -i ~/.ssh/id_ed25519.pub "root@${ip}"
done

fail=0
for ip in "${NODES[@]}"; do
  if out=$(ssh -o BatchMode=yes "root@${ip}" \
      'echo "$(hostname) ntp=$(timedatectl show -p NTPSynchronized --value) swap=$(swapon --noheadings | wc -l)"'); then
    echo "${ip} ${out}"
  else
    echo "${ip} 免密失败"
    fail=1
  fi
done
exit "${fail}"
````

:::

::: details inventory.yaml

````yaml [inventory.yaml]
# KubeKey v4 inventory：3 控制面（etcd 同机）+ 2 工作节点
# 在部署节点（cp-1）上执行：./kk create cluster -i inventory.yaml -c config.yaml
apiVersion: kubekey.kubesphere.io/v1
kind: Inventory
metadata:
  name: default
spec:
  hosts:
    cp-1:
      connector:
        type: ssh
        host: 192.168.2.11
        port: 22
        user: root
        private_key: /root/.ssh/id_ed25519
      internal_ipv4: 192.168.2.11
    cp-2:
      connector:
        type: ssh
        host: 192.168.2.12
        port: 22
        user: root
        private_key: /root/.ssh/id_ed25519
      internal_ipv4: 192.168.2.12
    cp-3:
      connector:
        type: ssh
        host: 192.168.2.13
        port: 22
        user: root
        private_key: /root/.ssh/id_ed25519
      internal_ipv4: 192.168.2.13
    worker-1:
      connector:
        type: ssh
        host: 192.168.2.21
        port: 22
        user: root
        private_key: /root/.ssh/id_ed25519
      internal_ipv4: 192.168.2.21
    worker-2:
      connector:
        type: ssh
        host: 192.168.2.22
        port: 22
        user: root
        private_key: /root/.ssh/id_ed25519
      internal_ipv4: 192.168.2.22
  groups:
    # 所有 Kubernetes 节点
    k8s_cluster:
      groups:
        - kube_control_plane
        - kube_worker
    kube_control_plane:
      hosts:
        - cp-1
        - cp-2
        - cp-3
    kube_worker:
      hosts:
        - worker-1
        - worker-2
    # etcd 与控制面同机（KubeKey 以 systemd 二进制方式安装）
    etcd:
      hosts:
        - cp-1
        - cp-2
        - cp-3
````

:::

::: details config.yaml

````yaml [config.yaml]
# KubeKey v4 集群配置：在 `kk create config --with-kubernetes v1.37.3` 生成的文件基础上
# 只改动了下面带注释的字段；未写出的字段沿用 KubeKey 内置默认值
apiVersion: kubekey.kubesphere.io/v1
kind: Config
spec:
  # 国内网络：二进制、镜像优先走国内源；能直连 GitHub / registry.k8s.io 时改回 ""
  zone: "cn"
  kubernetes:
    kube_version: v1.37.3
    cluster_name: k8s-01
    apiserver:
      # 证书里加上 VIP 和内网域名，以后从集群外访问不会报 x509 错误
      certSANs:
        - 192.168.2.100
        - k8s-api.home.arpa
    # 保持 IPVS（KubeKey 默认值），与本手册其他章节一致
    kube_proxy:
      mode: ipvs
    control_plane_endpoint:
      host: lb.kubesphere.local
      # 用 kube-vip 在 3 台控制面之间漂移 VIP 192.168.2.100
      type: kube-vip
      kube_vip:
        address: 192.168.2.100
        mode: ARP
        # env 整组写出，避免只写一项时覆盖掉其余默认值
        env:
          port: "6443"
          vip_cidr: "32"
          cp_enable: "true"
          cp_namespace: kube-system
          vip_ddns: "false"
          # LoadBalancer Service 交给 MetalLB，kube-vip 只管 API Server 的 VIP
          svc_enable: "false"
          lb_enable: "true"
          lb_port: "6443"
  etcd:
    etcd_version: v3.7.0
  cri:
    container_manager: containerd
  cni:
    type: calico
    # 与实验环境约定一致（KubeKey 默认是 10.233.64.0/18 与 10.233.0.0/18）
    pod_cidr: 10.244.0.0/16
    service_cidr: 10.96.0.0/12
  storage_class:
    local:
      enabled: true
      default: true
    nfs:
      enabled: false
  dns:
    nodelocaldns:
      enabled: true
````

:::
