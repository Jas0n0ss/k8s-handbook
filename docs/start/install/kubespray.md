# Kubespray：用 Ansible 部署生产集群

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/kubespray/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubespray)，文末「本文清单文件」一节有完整内容。
:::

Kubespray 是 Kubernetes SIG 维护的 Ansible playbook 集合，底层调用 kubeadm，负责把操作系统准备、容器运行时、etcd、控制面、CNI、插件一次装好，并提供扩容、缩容、升级的 playbook。

| 文件 | 说明 |
| --- | --- |
| `inventory.ini` | 3 控制面 + 2 工作节点 |
| `k8s-cluster-overrides.yml` | 覆盖默认变量：Cilium、网段、strictARP、Helm、metrics-server |

```mermaid
%% title: Kubespray 部署流程
flowchart LR
  subgraph L_ctl["控制机"]
    inv("<b>inventory</b><br/>3 控制面 + 2 工<br/>作节点"):::external
    ping("<b>ansible ping</b><br/>SSH 免密"):::security
    run("<b>cluster.yml</b><br/>安装全部组件"):::messagebus
    ver("<b>验收</b><br/>get nodes / pods"):::frontend
  end
  subgraph L_node["节点"]
    prep("<b>节点准备</b><br/>Python / 时间 /<br/>swap"):::cloud
    kube("<b>kubeadm + CNI</b><br/>由 playbook 驱动"):::backend
  end
  prep -- "先做" --> inv
  inv --> ping
  ping --> run
  run --> kube
  kube --> ver
```

## 前置条件

| 项 | 要求 |
| --- | --- |
| 控制机 | 一台能装 Docker 的机器，可以是你的笔记本，也可以是 cp-1 |
| SSH | 控制机能用密钥免密登录所有节点，且是 `root` 或带 sudo 的用户 |
| 节点 | Python 3、时间同步、主机名唯一；每台 2C/4G 起 |
| 网络 | 节点能访问 `registry.k8s.io`、`quay.io`，或已经准备好私有镜像仓库 |
| 版本 | Kubespray v2.32 对应 Kubernetes 1.36；节点系统用 Ubuntu 22.04/24.04、Rocky 9 等 |

推荐用官方容器镜像运行 Kubespray，这样不用在控制机上装一套特定版本的 Ansible。

## 部署步骤

### 1. 准备控制机

控制机就是执行 Ansible 的机器，可以是你的工作机，也可以复用 cp-1。先获取本文清单：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git ~/k8s-handbook
```

再安装 Docker，生成 SSH 密钥（已有可跳过）并推到所有节点：

```bash
ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519
```

```bash
for ip in 192.168.2.11 192.168.2.12 192.168.2.13 192.168.2.21 192.168.2.22; do
  ssh-copy-id -i ~/.ssh/id_ed25519.pub root@$ip
done
```

### 2. 下载 Kubespray 和 inventory

```bash
git clone --depth 1 --branch v2.32.0 https://github.com/kubernetes-sigs/kubespray.git && cd kubespray
```

```bash
cp -r inventory/sample inventory/homelab
```

复制本文的 inventory 和变量覆盖文件：

```bash
cp ~/k8s-handbook/labs/install/kubespray/inventory.ini inventory/homelab/inventory.ini
cp ~/k8s-handbook/labs/install/kubespray/k8s-cluster-overrides.yml inventory/homelab/group_vars/k8s_cluster/zz-overrides.yml
```

Ansible 会读取 `group_vars/k8s_cluster/` 目录下的所有文件，按文件名顺序加载，后加载的覆盖先加载的。文件名用 `zz-` 开头，保证它最后加载，不用去改 Kubespray 自带的 `k8s-cluster.yml`、`addons.yml`。

### 3. 测试连通性

```bash
docker run --rm -it --mount type=bind,source="$(pwd)"/inventory/homelab,dst=/inventory --mount type=bind,source="${HOME}"/.ssh/id_ed25519,dst=/root/.ssh/id_ed25519 quay.io/kubespray/kubespray:v2.32.0 bash
```

容器内先确认 Ansible 能连上所有节点：

```bash
ansible -i /inventory/inventory.ini all -m ping
```

预期每台都返回：

```text
192.168.2.11 | SUCCESS => {
    "changed": false,
    "ping": "pong"
}
```

有一台失败就先修 SSH，不要继续。常见原因是密钥不对、`root` 登录被禁用或主机名解析不到。

### 4. 执行安装

```bash
ansible-playbook -i /inventory/inventory.ini --private-key /root/.ssh/id_ed25519 cluster.yml -b
```

这一步会依次完成系统参数、containerd、etcd、控制面、工作节点、CNI 和插件，通常需要 10–20 分钟。结束时确认 `failed=0`：

```text
PLAY RECAP ****************************************************************
192.168.2.11 : ok=312 changed=96 unreachable=0 failed=0 skipped=58 rescued=0 ignored=0
```

### 5. 验收

在任意控制面节点：

```bash
sudo kubectl --kubeconfig /etc/kubernetes/admin.conf get nodes
```

预期 5 台节点全部 `Ready`：

```text
NAME       STATUS   ROLES           AGE   VERSION
cp-1       Ready    control-plane   12m   v1.36.x
cp-2       Ready    control-plane   11m   v1.36.x
cp-3       Ready    control-plane   11m   v1.36.x
worker-1   Ready    <none>          10m   v1.36.x
worker-2   Ready    <none>          10m   v1.36.x
```

```bash
sudo kubectl --kubeconfig /etc/kubernetes/admin.conf -n kube-system get pod
```

预期 `cilium`、`coredns`、`kube-apiserver`、`etcd` 等 Pod 全部 Running（overrides 里已经把 CNI 设为 Cilium）。

kubeconfig 位于控制面节点的 `/etc/kubernetes/admin.conf`。overrides 里设置了 `kubeconfig_localhost: true`，安装后控制机上也会有一份 `inventory/homelab/artifacts/admin.conf`。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `ansible ping` 失败 | SSH 密钥或用户不对 | 确认 `ssh-copy-id` 的目标用户和 inventory 的 `ansible_user` 一致 |
| 拉取镜像很慢或超时 | 节点访问不了 `registry.k8s.io` | 配置镜像加速或使用离线镜像包 |
| 卡在 etcd 任务 | 节点时间不同步或网络不通 | 先修 chrony，再重跑 playbook |
| 节点一直 `NotReady` | CNI 没装好 | 看 `kube-system` 里 calico/cilium Pod 的日志 |
| 想重来一遍 | 上次安装残留 | 先跑 `reset.yml`，再重跑 `cluster.yml` |

## 日常运维

| 操作 | 命令 |
| --- | --- |
| 新增工作节点 | 加到 `inventory.ini` 后 `ansible-playbook -i ... scale.yml -b --limit=worker-3` |
| 移除节点 | `ansible-playbook -i ... remove-node.yml -b -e node=worker-2` |
| 升级 | 切到新版本的 Kubespray tag，`ansible-playbook -i ... upgrade-cluster.yml -b` |
| 重置（销毁集群） | `ansible-playbook -i ... reset.yml -b`（会清空所有节点上的 Kubernetes 数据） |

升级要求：一次只升一个 Kubespray 小版本，按 tag 顺序进行，每次升级前做 [etcd 备份](/start/etcd-backup)。

## 与 kubeadm 的关系

Kubespray 做的事基本等于在每台机器上执行 [kubeadm 手动步骤](/start/install/kubeadm)，再加上：系统参数、运行时、CNI、DNS、证书续期和插件的统一配置。手动做一次 kubeadm 再看 Kubespray 的 role，会很容易读懂。

官方文档：https://kubespray.io

## 本文清单文件

以下文件位于仓库的 [`labs/install/kubespray/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubespray)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/kubespray
```

::: details inventory.ini

````ini [inventory.ini]
# Kubespray inventory：3 控制面（堆叠 etcd）+ 2 工作节点
# 复制到 kubespray/inventory/homelab/inventory.ini 使用
[kube_control_plane]
cp-1 ansible_host=192.168.2.11 etcd_member_name=etcd1
cp-2 ansible_host=192.168.2.12 etcd_member_name=etcd2
cp-3 ansible_host=192.168.2.13 etcd_member_name=etcd3

[etcd:children]
kube_control_plane

[kube_node]
worker-1 ansible_host=192.168.2.21
worker-2 ansible_host=192.168.2.22

[all:vars]
ansible_user=root
````

:::

::: details k8s-cluster-overrides.yml

````yaml [k8s-cluster-overrides.yml]
# 覆盖 inventory/homelab/group_vars/k8s_cluster/ 下的默认值（Kubespray v2.32）
# 用法：复制为 inventory/homelab/group_vars/k8s_cluster/zz-overrides.yml（文件名靠后，最后加载）

# CNI：默认 calico，这里换成 cilium
kube_network_plugin: cilium

# 与本仓库其他文档保持一致的网段
kube_pods_subnet: 10.244.0.0/16
kube_service_addresses: 10.96.0.0/12

# kube-proxy 使用 IPVS 时，MetalLB L2 模式需要 strictARP
kube_proxy_mode: ipvs
kube_proxy_strict_arp: true

container_manager: containerd

# 以下来自 addons.yml
helm_enabled: true
metrics_server_enabled: true

# 安装后把 admin.conf 复制到控制机的 inventory/homelab/artifacts/
kubeconfig_localhost: true

# 证书到期前自动续期（每月检查一次）
auto_renew_certificates: true
````

:::
