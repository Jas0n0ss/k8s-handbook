---
level: "L3 · 平台"
difficulty: "进阶"
duration: "90 分钟"
prereq: "Service 与网络基础"
---

# CNI 网络：Calico 与 Cilium

> kubeadm 只负责把节点拉起来，真正让 Pod 拿到地址、跨节点互通的是 CNI。本章拆开 CNI 的调用链，对比 Flannel、Calico、Cilium 三种数据平面，然后用 cilium install 部署一套无 kube-proxy 的 eBPF 网络，最后把 Calico 的 full-mesh 改造成 Route Reflector 架构。

## 你将学到

- CNI 规范的调用时机与 `/etc/cni/net.d` 的作用，Flannel、Calico、Cilium 的数据平面差异与选型指标。
- Flannel 的 VXLAN/host-gw 后端与最小可用验证。
- Calico 的 IPIP、VXLAN、BGP 三种转发模式，full-mesh 为什么会在大规模集群失效。
- 用 BGPConfiguration 与 BGPPeer 把 master 改造成 Route Reflector，并关闭 node-to-node mesh。
- Cilium 的 eBPF、kube-proxy replacement、tunnel/native 路由、Hubble，以及两种插件下 NetworkPolicy 的实现差异。

## 为什么需要它

Kubernetes 只规定 Pod 网络必须满足三条：Pod 之间可以直接用 IP 通信且不经 NAT、节点访问 Pod 不经 NAT、Pod 看到的自己的 IP 就是别人看到的 IP。至于怎么实现，全部交给 CNI 插件。没有装 CNI 时，节点会停在 `NotReady`，Reason 是 `NetworkPluginNotReady`，这是新集群最常见的第一道坎。

| 维度 | Flannel | Calico | Cilium |
| --- | --- | --- | --- |
| 数据平面 | 内核 VXLAN / host-gw | iptables 或 eBPF | eBPF（TC/XDP） |
| 封装模式 | VXLAN、host-gw | IPIP、VXLAN、BGP 无封装 | VXLAN、Geneve、native routing |
| 网络策略 | 不支持（需另装） | NetworkPolicy、GlobalNetworkPolicy | NetworkPolicy、CiliumNetworkPolicy（L7/DNS） |
| 服务代理 | 依赖 kube-proxy | 默认依赖 kube-proxy，eBPF 模式可替代 | 可完全替换 kube-proxy |
| 可观测性 | 弱 | 中等（flow log） | 强（Hubble 逐流） |
| 典型场景 | 小集群、教学 | 传统 IDC、需要 BGP 对接 | 高性能、云原生、需要 L7 策略 |

## 核心概念

### Pod 网络模型与 CNI 规范

CNI 是一个很薄的契约：容器运行时创建 network namespace 之后，按顺序执行 `/etc/cni/net.d/` 下的 `*.conflist` 中列出的插件，把网络配置以 JSON 从 stdin 传给插件二进制（位于 `/opt/cni/bin`），插件完成网卡、IP、路由配置后把结果以 JSON 从 stdout 返回。核心动作只有 `ADD`、`DEL`、`CHECK`，`VERSION` 用于协商规范版本。

一个常见的 calico conflist 会把 `calico` 与 `portmap` 串成链：前者负责分配 IP 与写路由，后者负责 hostPort 的 DNAT。Cilium 则只注册一个 `cilium-cni`，把大部分工作交给常驻的 agent，插件本身只是一次 gRPC 调用。排查 CNI 问题时，`ls /etc/cni/net.d/` 与 `crictl info` 比看 Pod 事件更快。

::: tip v1.31 的运行时前提

v1.24 起 dockershim 已移除，kubelet 通过 CRI 调用 containerd 或 CRI-O，CNI 配置由运行时读取。仓库 README 的 kubeadm 示例写的是 `v1.29.2`，而 `ansible-k8s-install/install-k8s-*.yaml` 里的变量已经到 `v1.32.8`；本书统一按 v1.31 讲，CNI 接口与这些版本完全兼容，差异只在镜像 tag。
:::

### Flannel：最简单的 VXLAN 数据平面

Flannel 的目标很单一：给每个节点分配一个 Pod 子网，并让跨节点的 Pod 网段互通。它不实现 NetworkPolicy，也不替代 kube-proxy，因此常被用作教学或小集群的最小 CNI。

```yaml [kube-flannel.yml（核心片段）]
apiVersion: v1
kind: ConfigMap
metadata:
  name: kube-flannel-cfg
  namespace: kube-flannel
data:
  net-conf.json: |
    {
      "Network": "10.244.0.0/16",
      "Backend": {
        "Type": "vxlan"
      }
    }
```

```bash
kubectl apply -f https://raw.githubusercontent.com/flannel-io/flannel/master/Documentation/kube-flannel.yml
kubectl -n kube-flannel get pods -o wide
kubectl get nodes -o wide
```

验证跨节点 Pod 网络：

```bash
kubectl create deploy nettest --image=nginx:1.27 --replicas=2
kubectl get pods -l app=nettest -o wide
# 在一个 Pod 中访问另一个节点上的 Pod IP
kubectl exec -it <pod-a> -- curl -s http://<pod-b-ip>
```

Flannel 的两种常用后端：

| 后端 | 行为 | 适用 |
| --- | --- | --- |
| `vxlan` | UDP 4789 封装，跨子网可通 | 通用、云主机 |
| `host-gw` | 直接写对端节点路由，无封装 | 同二层网络、性能优先 |

`host-gw` 要求所有节点在同一二层网络，否则下一跳不可达。生产环境选择 Flannel 时，要接受它没有 NetworkPolicy 的事实；需要策略时改用 Calico 或 Cilium。

对应原书第 10 章的 Flannel 部分，以及 `book-repo/chapter2/kube-flannel.yml`。

### Calico 的三条数据路径

Calico 把 Pod 地址池建模成 `IPPool`，仓库里的 `default-ipv4-ippool.yaml` 同时给出了两个开关：`ipipMode: Never` 与 `vxlanMode: Always`，也就是走 VXLAN 封装；`blockSize: 24` 表示每个节点从池中切一个 /24；`natOutgoing: true` 让 Pod 访问集群外时做 SNAT。

- **IPIP**：把三层包再包一层 IP，跨网段时 `CrossSubnet` 只在不同子网间封装，同子网直接路由。开销比 VXLAN 小，但部分云网络会丢弃 IPIP 协议号 4。
- **VXLAN**：UDP 4789 封装，能穿过绝大多数网络，是跨子网最稳的选择，代价是 MTU 要减 50。
- **BGP**：不封装，节点把 Pod 网段通过 BGP 通告给交换机或其它节点，纯三层转发，性能最好，但要求底层网络可控。

默认情况下 Calico 在节点间建立 full-mesh：每个节点与其它所有节点建 iBGP 会话，ASN 默认 64512。N 个节点需要 N×(N-1)/2 条会话，100 节点就是 4950 条，会话震荡和收敛时间都不可接受。规模上去后标准做法是选几个节点做 Route Reflector（RR），普通节点只与 RR 建会话，RR 之间再互相同步。

```mermaid
%% title: Pod 报文的转发路径
flowchart LR
  subgraph L_src["源节点"]
    a("<b>Pod A 发出报文</b>"):::frontend
    v("<b>veth 进入宿主机</b>"):::backend
    same("<b>同节点？</b>"):::security
  end
  subgraph L_path["转发方式"]
    mode("<b>封装模式</b>"):::security
    tun("<b>IPIP / VXLAN<br/>隧道</b>"):::cloud
    bgp("<b>BGP 下一跳</b>"):::cloud
  end
  subgraph L_dst["目的"]
    local("<b>查路由</b><br/>直接转发"):::backend
    peer("<b>对端 veth →<br/>Pod B</b>"):::frontend
  end
  a --> v
  v --> same
  same -- "是" --> local
  same -- "否" --> mode
  mode -- "overlay" --> tun
  mode -- "BGP" --> bgp
  tun --> peer
  bgp --> peer
  local --> peer
```

> 图：一个 Pod 到另一个 Pod 的报文在 Calico 中的三条可能路径，分叉点是同节点判断与封装模式。

### Cilium 的 eBPF 数据平面

Cilium 不用 iptables，而是把 service 负载均衡、策略、NAT、可见性都编译成 eBPF 程序，挂在 socket、TC ingress/egress 或 XDP 钩子上。因为钩子点更靠前，它可以在 `connect()` 系统调用返回前就完成 Service 的 DNAT，省掉一条经过协议栈的路径。

`kubeProxyReplacement=strict` 表示把所有 Service 处理都交给 Cilium，此时集群里不应再有 kube-proxy，kubeadm init 必须加 `--skip-phases=addon/kube-proxy`。`routingMode=tunnel` 是默认值，用 VXLAN 封装；`routingMode=native` 关闭隧道，要求底层网络能路由 Pod 网段，因此要同时设置 `ipv4NativeRoutingCIDR`，并常用 `autoDirectNodeRoutes=true` 自动写对端路由。

IPAM 有两种：`ipam.mode=kubernetes` 直接使用 kube-controller-manager 分配给节点的 PodCIDR；`cluster-pool` 由 operator 从 `clusterPoolIPv4PodCIDRList` 里给每个节点切块。仓库示例统一用前者，因为 `kubeadm init --pod-network-cidr=10.244.0.0/16` 已经分配好了。

::: warning 仓库里的大小写坑

`Cilium/README.md` 的示例写的是 `--set ipam.Operator.ClusterPoolIPv4MaskSize=24`，Helm values 的键名实际是小写的 `ipam.operator.clusterPoolIPv4MaskSize`。Helm 对大小写敏感，照抄不会报错但不会生效，按本节命令写。
:::

### NetworkPolicy 的实现差异

Calico 的 Felix 把策略翻译成 iptables 或 eBPF 规则，挂在 veth 的主机侧，除 Kubernetes NetworkPolicy 外还支持 GlobalNetworkPolicy 与 order 排序。Cilium 基于 identity 匹配，在 eBPF 里执行，除 L3/L4 外还能写 L7 HTTP/gRPC 与 DNS 规则。两者默认都是全放通，只有被策略选中的 Pod 才受限。

## 动手实验

### 实验一：用 cilium install 部署无 kube-proxy 的集群

**目标**：以 VXLAN + Kubernetes IPAM 部署 Cilium，开启 kube-proxy replacement 与 Hubble，并能逐流观察。

**环境**：按 [集群部署](../start/cluster-install) 准备好的节点（尚未初始化，或已用 `reset-node.sh` 重置）；清单位于 [`labs/platform/cni/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/cni)。

**步骤 1 · 初始化时跳过 kube-proxy**

沿用 [集群部署](../start/cluster-install) 的 `kubeadm-init.yaml`，只多加一个参数：

```bash
sudo kubeadm init --config ../../start/cluster-install/kubeadm-init.yaml --upload-certs --skip-phases=addon/kube-proxy
```

```bash
kubectl -n kube-system get ds kube-proxy
```

```text
Error from server (NotFound): daemonsets.apps "kube-proxy" not found
```

没有 kube-proxy，Service 的转发将完全由 Cilium 的 eBPF 程序完成。加入工作节点后先不要安装任何 CNI，此时节点是 `NotReady`，符合预期。

安装 cilium 命令行工具（在管理机上）：

```bash
brew install cilium-cli hubble
```

Linux 管理机从 [cilium-cli 发布页](https://github.com/cilium/cilium-cli/releases) 下载对应架构的二进制。

**步骤 2 · 安装 Cilium**

```bash
cilium install \
  --version 1.20.5 \
  --namespace kube-system \
  --set k8sServiceHost=k8s-api.home.arpa \
  --set k8sServicePort=6443 \
  --set kubeProxyReplacement=true \
  --set ipam.mode=kubernetes \
  --set routingMode=tunnel \
  --set tunnelProtocol=vxlan \
  --set hubble.enabled=true \
  --set hubble.relay.enabled=true \
  --set hubble.ui.enabled=true
```

`kubeProxyReplacement=strict` 是 1.14 之前的写法，现在用 `true`。`k8sServiceHost` 必须填控制面可达的地址：没有 kube-proxy 时 `kubernetes` 这个 Service 的 ClusterIP 还无法转发，Cilium agent 只能直接连 API Server，填错 agent 就起不来。若用 `routingMode=native`，追加 `--set ipv4NativeRoutingCIDR=10.244.0.0/16 --set autoDirectNodeRoutes=true`，并确认节点间能直路由该网段。`ipam.mode=kubernetes` 表示每个节点的 Pod 网段由 kubeadm（`podSubnet`）分配，Cilium 直接使用。

**步骤 3 · 检查状态**

```bash
cilium status --wait
kubectl -n kube-system get pods -l k8s-app=cilium -o wide
```

预期输出（版本与 Pod 哈希随环境变化）：

```text
    /¯¯\
 /¯¯\__/¯¯\    Cilium:             OK
 \__/¯¯\__/    Operator:           OK
 /¯¯\__/¯¯\    Envoy DaemonSet:    OK
 \__/¯¯\__/    Hubble Relay:       OK
    \__/       ClusterMesh:        disabled

DaemonSet              cilium             Desired: 4, Ready: 4/4, Available: 4/4
Deployment             cilium-operator    Desired: 1, Ready: 1/1, Available: 1/1
Deployment             hubble-relay       Desired: 1, Ready: 1/1, Available: 1/1
```

确认 kube-proxy 替代已生效：

```bash
kubectl -n kube-system exec ds/cilium -- cilium-dbg status | grep KubeProxyReplacement
```

```text
KubeProxyReplacement:    True   [eth0   192.168.2.11 (Direct Routing)]
```

查看 Cilium 为 Service 生成的 eBPF 负载均衡表：

```bash
kubectl -n kube-system exec ds/cilium -- cilium-dbg service list | head -5
```

```text
ID   Frontend               Service Type   Backend
1    10.96.0.1:443/TCP      ClusterIP      1 => 192.168.2.11:6443/TCP (active)
2    10.96.0.10:53/UDP      ClusterIP      1 => 10.244.1.12:53/UDP (active)
                                           2 => 10.244.2.7:53/UDP (active)
```

节点上 `iptables-save | grep KUBE-SVC` 不再有输出——Service 不再依赖 iptables 规则。

**步骤 3b · 连通性测试（可选，约 5 分钟）**

```bash
cilium connectivity test --test '!/pod-to-world'
```

它会部署一组测试 Pod，覆盖 Pod 到 Pod、Pod 到 Service、NodePort、网络策略等场景，最后输出 `✅ All N tests successful`。离线环境用 `--test '!/pod-to-world'` 跳过访问公网的用例。完成后删除测试命名空间：`kubectl delete ns cilium-test-1`。

**步骤 4 · 用 Hubble 看流量**

```bash
cilium hubble port-forward &
hubble observe --namespace default --last 20
```

预期输出类似：

```console
default   demoapp-6f9c8b7d4-abcde   10.244.1.7:41234 -> 10.244.2.9:80   http-request  FORWARDED
default   demoapp-6f9c8b7d4-abcde   10.244.2.9:80    -> 10.244.1.7:41234 http-response FORWARDED
```

`--last` 只回看最近若干条，持续观察用 `--follow`；只看被拒绝的流用 `hubble observe --verdict DROPPED`，UI 用 `cilium hubble ui` 打开。

### 实验二：把 Calico master 改造成 Route Reflector

**目标**：在 4 节点 Calico 集群上关闭 full-mesh，让普通节点只与 cp-1 建 BGP 会话。

**环境**：按 [集群部署](../start/cluster-install) 方案 A 安装的 Calico（Operator 方式，已启用 Calico API Server，所以可以直接用 `kubectl` 管理 `projectcalico.org/v3` 资源）。查看 BGP 状态需要 `calicoctl`：

```bash
curl -fsSL -o calicoctl https://github.com/projectcalico/calico/releases/download/v3.33.1/calicoctl-linux-amd64 && chmod +x calicoctl && sudo mv calicoctl /usr/local/bin/
```

**步骤 1 · 给 RR 节点打 Cluster ID 与标签**

```bash
kubectl annotate node cp-1 \
  projectcalico.org/RouteReflectorClusterID=224.0.99.1
kubectl label node cp-1 route-reflector=true
```

Cluster ID 只需是集群内唯一、所有 RR 一致的标识（Calico 官方示例用 `224.0.0.1`）。仓库正文写 `224.0.99.1`、命令却写成 `244.0.99.1`；本实验统一用 `224.0.99.1`，多 RR 时必须完全相同。

**步骤 2 · 创建指向 RR 的 BGPPeer**

```yaml [bgppeer-with-rr.yaml]
apiVersion: projectcalico.org/v3
kind: BGPPeer
metadata:
  name: peer-with-route-reflector
spec:
  nodeSelector: all()
  peerSelector: route-reflector == 'true'
```
```bash
kubectl apply -f bgppeer-with-rr.yaml
```

`nodeSelector` 决定这条 peer 配置作用在哪些节点上，`peerSelector` 决定它们去找谁建会话。两条选择器配合，就能表达「所有节点都连 RR」。

**步骤 3 · 关闭 full-mesh 并统一 ASN**

```yaml [bgpconfiguration-default.yaml]
apiVersion: projectcalico.org/v3
kind: BGPConfiguration
metadata:
  name: default
spec:
  logSeverityScreen: Info
  nodeToNodeMeshEnabled: false
  nodeMeshMaxRestartTime: 120s
  asNumber: 65009
  serviceClusterIPs:
    - cidr: 10.96.0.0/12
```

```bash
kubectl apply -f bgpconfiguration-default.yaml
```

在 RR（cp-1）上：

```bash
sudo calicoctl node status
```

在 RR 上应看到与所有节点均为 `node specific / Established`，普通节点上只剩指向 RR 的一条：

```console
+--------------+---------------+-------+-------------+
| PEER ADDRESS |   PEER TYPE   | STATE |    INFO     |
+--------------+---------------+-------+-------------+
| 192.168.2.11 | node specific | up    | Established |
+--------------+---------------+-------+-------------+
```

需要冗余时，再给第二个节点打同样的注解和标签即可，普通节点会自动与两个 RR 各建一条会话。配置过程中 BGP 会短暂中断，生产环境放在维护窗口做。

### 验证清单

- [ ] `kubectl get nodes` 全部 `Ready`，且 `kubectl -n kube-system get pods -l k8s-app=kube-proxy` 为空。
- [ ] `cilium status` 全 OK，跨节点 Pod 互 ping 通，`hubble observe` 能看到 FORWARDED。
- [ ] Calico 集群 `calicoctl node status` 不再出现 `node-to-node mesh`，普通节点只连 RR。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| 节点 `NotReady`，事件 `NetworkPluginNotReady` | 未安装 CNI 或 conflist 不在 `/etc/cni/net.d` | 安装插件；`ls /etc/cni/net.d`、`crictl info` 确认运行时已识别 |
| Pod 跨节点不通、同节点正常 | VXLAN/IPIP 被防火墙拦截，或 MTU 过大 | 放行 UDP 4789 或 IPIP 协议号 4；按封装开销下调 MTU |
| Cilium 装完 `cilium status` 报 kube-proxy 仍存在 | init 时没加 `--skip-phases=addon/kube-proxy` | 删除 kube-proxy DaemonSet 与 ConfigMap 后重启 cilium agent |
| `calicoctl node status` 会话一直 `Idle` | 两端 ASN 不一致、179 端口不通、RR 标签没生效 | 核对 `asNumber`、防火墙放行 TCP 179、`kubectl get node --show-labels` |
| native routing 下跨节点丢包 | 底层网络没有 Pod 网段路由 | 加 `ipv4NativeRoutingCIDR` 与 `autoDirectNodeRoutes`，或在交换机上配静态路由 |

## 进阶挑战

1. 在同一集群对比 Calico 的 iptables 与 eBPF dataplane：切换 `linuxDataplane` 后用 `calicoctl node status` 和延迟测试说明差异。
2. 给 Cilium 加一条 `CiliumNetworkPolicy`，只允许带特定标签的 Pod 访问 `demoapp` 的 `/api` 路径，并用 `hubble observe --verdict DROPPED` 验证。

## 小结

- CNI 只负责 IP 与路由；Flannel 解决连通性，Calico 用 BGP 把网络变成可编程路由，Cilium 用 eBPF 收敛转发、策略与 Service。
- Calico 上百节点通常要把 full-mesh 换成 RR，核心是三件事：Cluster ID 注解、RR 标签与 BGPPeer、`nodeToNodeMeshEnabled: false`。
- Cilium 的 `kubeProxyReplacement` 与 `routingMode` 是两个独立维度，前者决定谁做 Service，后者决定报文是否封装；选型还要看是否需要 L7 策略与现有 BGP 网络。

## 延伸阅读

- [Calico BGP 配置文档](https://docs.tigera.io/calico/latest/networking/configuring/bgp)
- [Cilium 官方文档](https://docs.cilium.io/en/stable/)
- [原仓库 Calico 示例](https://github.com/iKubernetes/learning-k8s/tree/master/ProjectCalico)
- [原仓库 Cilium 示例](https://github.com/iKubernetes/learning-k8s/tree/master/Cilium)
- 下一步：阅读[负载均衡与 Ingress 流量入口](loadbalancer)，把集群南北向流量接进来。
