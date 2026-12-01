# kubeadm：手动搭建高可用集群

::: info 本文清单
所有 YAML 与脚本位于 [`labs/install/kubeadm/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubeadm)，文末「本文清单文件」一节有完整内容。
:::

kubeadm 是 Kubernetes 官方的集群引导工具，Kubespray、KubeKey 等工具底层都调用它。亲手做一次，能看清证书、etcd、静态 Pod、kubelet 之间的关系。

| 文件 | 说明 |
| --- | --- |
| `prepare-node.sh` | 每台节点执行：swap、内核参数、containerd、kubeadm/kubelet/kubectl |
| `kubeadm-config.yaml` | 集群配置：VIP、网段、证书 SAN、kubelet 资源预留 |

目标拓扑：3 个控制面（堆叠 etcd，即 etcd 和控制面组件装在同一批机器上）+ N 个工作节点，API Server 前用 kube-vip 提供 VIP `192.168.2.100`。

```mermaid
%% title: kubeadm 高可用拓扑：堆叠 etcd + kube-vip
flowchart LR
  subgraph L_entry["入口"]
    w1("<b>worker-1</b><br/>192.168.2.21"):::external
    w2("<b>worker-2</b><br/>192.168.2.22"):::external
    vip("<b>VIP :6443</b><br/>192.168.2.100 ·<br/>kube-vip"):::security
  end
  subgraph L_cp["控制平面（每台：apiserver + etcd）"]
    cp1("<b>cp-1</b><br/>192.168.2.11"):::backend
    cp2("<b>cp-2</b><br/>192.168.2.12"):::backend
    cp3("<b>cp-3</b><br/>192.168.2.13"):::backend
  end
  subgraph L_wk["工作节点"]
    e[("<b>etcd 集群</b><br/>3 成员 Raft")]:::database
  end
  w1 --> vip
  w2 --> vip
  vip --> cp1
  vip --> cp2
  vip --> cp3
  cp1 -.-> e
  cp2 -.-> e
  cp3 -.-> e
```

部署顺序：

```mermaid
%% title: kubeadm 高可用部署流程
flowchart LR
  subgraph L_node["每台节点"]
    prep("<b>准备系统</b><br/>swap / 内核 /<br/>containerd"):::external
  end
  subgraph L_cp["第一台控制面"]
    kv("<b>kube-vip（<br/>cp-1）</b><br/>init 后 VIP 生效"):::security
    init("<b>kubeadm init</b><br/>上传证书"):::backend
    cni("<b>安装 CNI</b><br/>Cilium"):::cloud
  end
  subgraph L_join["其余节点"]
    j1("<b>加入控制面</b><br/>join 后再装<br/>kube-vip"):::messagebus
    j2("<b>加入工作节点</b><br/>kubeadm join"):::messagebus
    ver("<b>验收</b><br/>Ready + CoreDNS"):::frontend
  end
  prep --> kv
  kv --> init
  init --> cni
  cni --> j1
  cni --> j2
  j1 --> ver
  j2 --> ver
```

## 前置条件

| 项 | 要求 |
| --- | --- |
| 节点 | 3 控制面 + N 工作节点；控制面 2C/4G 起，工作节点 2C/4G 起 |
| 系统 | Rocky/Alma 9（用本文 `prepare-node.sh`）；Ubuntu 22.04/24.04（用 `labs/start/environment/prepare-node-ubuntu.sh`） |
| 网络 | 节点互通；控制面放行 6443、2379、2380、10250；VIP 不能与节点 IP 冲突 |
| 镜像 | 能访问 `registry.k8s.io`，或配置 `imageRepository` 指向国内镜像 |
| 时间 | 所有节点 chrony 同步，主机名唯一，swap 关闭 |

## 0. 获取本文清单（所有节点）

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/kubeadm
```

后面的命令都在这个目录里执行。

## 1. 准备节点（所有节点）

Rocky / Alma：

```bash
sudo ./prepare-node.sh v1.37
```

Ubuntu：

```bash
sudo ../../start/environment/prepare-node-ubuntu.sh v1.37
```

脚本做的事：关 swap、加载内核模块、设置 sysctl、装 containerd 和 kubeadm/kubelet/kubectl。每一步的解释见 [实验环境](/start/environment)。

## 2. 在 cp-1 上准备 kube-vip

kube-vip 以静态 Pod（kubelet 直接读取 `/etc/kubernetes/manifests/` 里的文件运行的 Pod，不经过 API Server）运行在控制面节点上，通过 ARP 广播告诉局域网「VIP 在我这台机器上」，所以不需要额外的负载均衡器。

**这一步只在 cp-1 上做**，cp-2、cp-3 要等 join 之后再做（见第 5 步）。`INTERFACE` 改成实际网卡名（`ip -br addr` 查看）：

```bash
export VIP=192.168.2.100 INTERFACE=eth0 KVVERSION=v1.3.2
```

```bash
sudo ctr image pull ghcr.io/kube-vip/kube-vip:$KVVERSION
```

```bash
sudo ctr run --rm --net-host ghcr.io/kube-vip/kube-vip:$KVVERSION vip /kube-vip manifest pod --interface $INTERFACE --address $VIP --controlplane --arp --leaderElection | sudo tee /etc/kubernetes/manifests/kube-vip.yaml
```

kubeadm 1.29 起 `admin.conf` 在 init 完成前没有权限，cp-1 上的 kube-vip 要临时使用 `super-admin.conf`：

```bash
sudo sed -i 's#path: /etc/kubernetes/admin.conf#path: /etc/kubernetes/super-admin.conf#' /etc/kubernetes/manifests/kube-vip.yaml
```

## 3. 初始化第一台控制面

```bash
sudo kubeadm init --config kubeadm-config.yaml --upload-certs
```

VIP 什么时候生效：`kubeadm init` 启动 kubelet 后，kubelet 拉起 kube-vip 静态 Pod，VIP 才出现在 cp-1 的网卡上。init 之前 `192.168.2.100` 是 ping 不通的，这很正常。init 完成后确认：

```bash
ip -br addr | grep 192.168.2.100
```

完成后把第一台的 kube-vip 改回 `admin.conf`：

```bash
sudo sed -i 's#path: /etc/kubernetes/super-admin.conf#path: /etc/kubernetes/admin.conf#' /etc/kubernetes/manifests/kube-vip.yaml
```

配置 kubectl：

```bash
mkdir -p $HOME/.kube && sudo cp /etc/kubernetes/admin.conf $HOME/.kube/config && sudo chown $(id -u):$(id -g) $HOME/.kube/config
```

`kubeadm init` 的输出里有两条 `kubeadm join` 命令，一条带 `--control-plane --certificate-key`（加入控制面），一条不带（加入工作节点）。证书密钥 2 小时后失效，token 24 小时后失效，过期后重新生成：

```bash
sudo kubeadm init phase upload-certs --upload-certs
```

```bash
kubeadm token create --print-join-command
```

## 4. 安装 CNI

节点在安装 CNI 前处于 `NotReady`。以下在 cp-1 上执行（上一步已配置好 kubectl）；没有 Helm 先装一个：`curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-4 | bash`。以 Cilium 为例（Pod CIDR 与 `kubeadm-config.yaml` 一致）：

```bash
helm repo add cilium https://helm.cilium.io/ && helm repo update
```

```bash
helm install cilium cilium/cilium -n kube-system --set ipam.mode=kubernetes
```

其他 CNI 见 [网络指南](/platform/network-quickref)。

## 5. 加入其余节点

cp-2、cp-3：先执行带 `--control-plane` 的 join 命令，成功后再生成 kube-vip 清单（这两台不需要改 `super-admin.conf`）。join 前不要往 `/etc/kubernetes/manifests/` 放文件，kubeadm 的预检会因为目录非空而报错。

```bash
export VIP=192.168.2.100 INTERFACE=eth0 KVVERSION=v1.3.2
sudo ctr image pull ghcr.io/kube-vip/kube-vip:$KVVERSION
sudo ctr run --rm --net-host ghcr.io/kube-vip/kube-vip:$KVVERSION vip /kube-vip manifest pod --interface $INTERFACE --address $VIP --controlplane --arp --leaderElection | sudo tee /etc/kubernetes/manifests/kube-vip.yaml
```

工作节点执行不带 `--control-plane` 的那条 join。全部加入后在 cp-1 上检查：

```bash
kubectl get nodes
```

预期 5 台节点全部 `Ready`：

```text
NAME       STATUS   ROLES           AGE   VERSION
cp-1       Ready    control-plane   15m   v1.37.x
cp-2       Ready    control-plane   12m   v1.37.x
cp-3       Ready    control-plane   12m   v1.37.x
worker-1   Ready    <none>          10m   v1.37.x
worker-2   Ready    <none>          10m   v1.37.x
```

```bash
kubectl -n kube-system get pods -o wide
```

预期 `etcd-cp-1`、`kube-apiserver-cp-1`、`cilium-*`、`coredns-*` 全部 Running。如果 join 命令提示 token 过期，按第 3 节的方法重新生成即可。

## 6. 理解你刚搭好的东西

| 位置 | 内容 |
| --- | --- |
| `/etc/kubernetes/manifests/` | 控制面组件的静态 Pod 清单，kubelet 直接读取运行，改文件即生效 |
| `/etc/kubernetes/pki/` | 集群 CA、apiserver、etcd 等全部证书 |
| `/etc/kubernetes/*.conf` | admin、controller-manager、scheduler、kubelet 的 kubeconfig |
| `/var/lib/kubelet/config.yaml` | kubelet 实际生效的配置 |
| `/var/lib/etcd` | etcd 数据，务必定期备份（见 [etcd 备份](/start/etcd-backup)） |

动手验证：

```bash
sudo kubeadm certs check-expiration
```

```bash
sudo crictl ps
```

```bash
kubectl get --raw='/readyz?verbose'
```

## 7. 升级（一次一个小版本）

以从 1.37 升到 1.38 为例。先在每台节点把软件源换到目标小版本：

```bash
sudo sed -i 's#/v1.37/#/v1.38/#' /etc/yum.repos.d/kubernetes.repo
```

第一台控制面升级 kubeadm 并查看计划：

```bash
sudo dnf install -y kubeadm-1.38.* --disableexcludes=kubernetes
```

```bash
sudo kubeadm upgrade plan
```

第一台控制面：

```bash
sudo kubeadm upgrade apply v1.38.0   # 以 upgrade plan 输出的版本为准
```

其余控制面节点：

```bash
sudo kubeadm upgrade node
```

每个节点升级 kubelet 前先腾空：

```bash
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data
```

```bash
sudo dnf install -y kubelet-1.38.* kubectl-1.38.* --disableexcludes=kubernetes && sudo systemctl restart kubelet
```

```bash
kubectl uncordon <node>
```

Ubuntu 改的是 `/etc/apt/sources.list.d/kubernetes.list`，安装用 `apt-get install kubeadm=1.38.*`。`kubeadm upgrade` 会顺带续期所有控制面证书。完整流程见 [集群升级](/start/upgrade)。

## 常见问题

| 现象 | 原因 |
| --- | --- |
| `kubeadm init` 卡在等待控制面 | containerd 与 kubelet 的 cgroup 驱动不一致；`journalctl -u kubelet` 查看 |
| 节点一直 `NotReady` | 还没装 CNI，或 CNI 的 Pod CIDR 与 `podSubnet` 不一致 |
| join 报证书或 token 错误 | 证书密钥 2 小时、token 24 小时有效，按第 3 步重新生成 |
| VIP 不通 | 网卡名写错；或 init 时 kube-vip 没有临时改用 `super-admin.conf` |

官方文档：https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/high-availability/

## 本文清单文件

以下文件位于仓库的 [`labs/install/kubeadm/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/install/kubeadm)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/install/kubeadm
```

::: details kubeadm-config.yaml

````yaml [kubeadm-config.yaml]
# kubeadm 配置（API v1beta4，Kubernetes 1.31 起）
# 在第一台控制面节点执行：kubeadm init --config kubeadm-config.yaml --upload-certs
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
nodeRegistration:
  criSocket: unix:///run/containerd/containerd.sock
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
kubernetesVersion: v1.37.3
clusterName: homelab
# 所有节点和 kubeconfig 都通过 VIP 访问 API Server，后续才能扩容控制面
controlPlaneEndpoint: "192.168.2.100:6443"
networking:
  podSubnet: 10.244.0.0/16
  serviceSubnet: 10.96.0.0/12
  dnsDomain: cluster.local
apiServer:
  certSANs:
    - 192.168.2.100
    - 192.168.2.11
    - 192.168.2.12
    - 192.168.2.13
    - k8s-api.home.arpa
etcd:
  local:
    dataDir: /var/lib/etcd
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
# 必须与 containerd 的 SystemdCgroup = true 一致
cgroupDriver: systemd
# 为系统进程和 kubelet 预留资源，防止节点被 Pod 挤满后失去响应
systemReserved:
  cpu: 200m
  memory: 512Mi
kubeReserved:
  cpu: 200m
  memory: 512Mi
evictionHard:
  memory.available: "300Mi"
  nodefs.available: "10%"
# 证书到期前自动轮换 kubelet 客户端证书
rotateCertificates: true
````

:::

::: details prepare-node.sh

````bash [prepare-node.sh]
#!/usr/bin/env bash
# 在每台节点（控制面和工作节点）上执行，准备 kubeadm 所需环境。
# 适用：RHEL / Rocky / AlmaLinux 9 及以上。Debian/Ubuntu 用 labs/start/environment/prepare-node-ubuntu.sh。
# 用法：sudo ./prepare-node.sh [kubernetes 小版本，默认 v1.37]
set -euo pipefail

K8S_MINOR="${1:-v1.37}"

if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 或 sudo 运行" >&2
  exit 1
fi

echo "== 1. 关闭 swap（kubelet 默认要求；也可按官方文档开启 swap 支持）"
swapoff -a
sed -ri '/\sswap\s/s/^#?/#/' /etc/fstab

echo "== 2. 内核模块与网络参数"
cat > /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF
modprobe overlay
modprobe br_netfilter

cat > /etc/sysctl.d/99-kubernetes.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system >/dev/null

echo "== 3. SELinux 设为 permissive（kubeadm 官方文档的做法）"
if command -v setenforce >/dev/null; then
  setenforce 0 || true
  sed -i 's/^SELINUX=enforcing$/SELINUX=permissive/' /etc/selinux/config
fi

echo "== 4. 时间同步"
dnf install -y chrony
systemctl enable --now chronyd

echo "== 5. 安装 containerd（Docker 官方仓库的 containerd.io）"
dnf install -y dnf-plugins-core
dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
dnf install -y containerd.io
mkdir -p /etc/containerd
containerd config default > /etc/containerd/config.toml
# kubelet 与容器运行时必须使用同一个 cgroup 驱动（systemd）
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
systemctl enable --now containerd
systemctl restart containerd

echo "== 6. 安装 kubeadm / kubelet / kubectl（pkgs.k8s.io，${K8S_MINOR}）"
cat > /etc/yum.repos.d/kubernetes.repo <<EOF
[kubernetes]
name=Kubernetes
baseurl=https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/rpm/
enabled=1
gpgcheck=1
gpgkey=https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/rpm/repodata/repomd.xml.key
exclude=kubelet kubeadm kubectl cri-tools kubernetes-cni
EOF
dnf install -y kubelet kubeadm kubectl --disableexcludes=kubernetes
systemctl enable --now kubelet

echo "== 7. crictl 指向 containerd"
cat > /etc/crictl.yaml <<'EOF'
runtime-endpoint: unix:///run/containerd/containerd.sock
image-endpoint: unix:///run/containerd/containerd.sock
EOF

echo "== 完成。防火墙端口要求见 https://kubernetes.io/docs/reference/networking/ports-and-protocols/"
kubeadm version -o short
````

:::
