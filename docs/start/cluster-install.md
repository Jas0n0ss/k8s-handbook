---
level: "L1 · 入门"
difficulty: "入门"
duration: "60 分钟"
prereq: "环境与工具"
---

# 集群部署

> 这一章用 kubeadm 搭一个「1 控制面 + 3 工作节点」的集群，拆成可验证的五步：初始化控制面、配置 kubectl、安装 CNI、加入工作节点、逐项验收。每一步都给出命令、预期输出和这一步在节点上改了什么。

先看部署的五步主线：

```mermaid
%% title: kubeadm 部署五步
flowchart TD
  init["1 kubeadm init<br/>cp-1 控制面"]:::backend
  api["kube-apiserver<br/>静态 Pod"]:::backend
  etcd[("etcd 数据")]:::database
  kubeconfig["2 admin.conf"]:::frontend
  cni["3 CNI 插件"]:::messagebus
  workers["4 worker-1～3"]:::cloud
  verify["5 八项验收"]:::security

  init -->|"静态 Pod"| api
  init -->|"写入清单"| etcd
  api -->|"读写"| etcd
  init -->|"生成"| kubeconfig
  kubeconfig -->|"安装"| cni
  cni -->|"节点 Ready"| workers
  workers -->|"逐项确认"| verify
```

## 你将学到

- 用配置文件（而不是一长串参数）初始化控制面，以及每个字段的含义
- `kubeadm init` 的各个阶段分别做了什么
- Calico、Cilium、Flannel 三种 CNI 的安装方式，以及 Pod CIDR 为什么必须一致
- 加入工作节点，token 过期后怎么办
- 部署完成后的 8 项验收和一键重置

## 部署方式

| 方式 | 适合 | 本手册 |
| --- | --- | --- |
| 手工 kubeadm（本章） | 第一次学习、排错 | 本章 |
| kubeadm 高可用（3 控制面 + VIP） | 长期使用的实验或生产环境 | [kubeadm 高可用](./install/kubeadm) |
| Ansible / Kubespray | 重复搭建、多节点 | [Kubespray](./install/kubespray) |
| RKE2 / k3s / Talos | 发行版方式，内置更多运维能力 | [部署工具对比](./install/) |
| kind | 本地体验 | [学习路线](./index#本地最快路径kind) |

第一次建议手工做一遍。理解了 kubeadm 的每一步，其他工具都只是把这些步骤自动化。

## 实验准备

| 项 | 要求 |
| --- | --- |
| 节点 | cp-1（192.168.2.11）、worker-1～3（192.168.2.21～23），规划见 [环境与工具](./environment#节点规划) |
| 节点状态 | 每台都完成 [环境与工具](./environment) 并且 `preflight.sh` 全部通过 |
| 解析 | 每台节点的 `/etc/hosts` 中 `k8s-api.home.arpa` 指向 cp-1（192.168.2.11） |
| 清单 | 仓库 [`labs/start/cluster-install/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/start/cluster-install) |

在 cp-1 上：

```bash
cd k8s-handbook/labs/start/cluster-install
```

```bash
echo "192.168.2.11 k8s-api.home.arpa" | sudo tee -a /etc/hosts
```

工作节点上同样执行这一行（`k8s-api.home.arpa` 指向 cp-1）。

## 步骤 1 · 初始化控制面（cp-1）

### 1.1 读懂配置文件

```yaml [kubeadm-init.yaml]
apiVersion: kubeadm.k8s.io/v1beta4
kind: InitConfiguration
localAPIEndpoint:
  # 多网卡时必须写对：API Server 对外通告的地址
  advertiseAddress: 192.168.2.11
  bindPort: 6443
nodeRegistration:
  name: cp-1
  criSocket: unix:///run/containerd/containerd.sock
---
apiVersion: kubeadm.k8s.io/v1beta4
kind: ClusterConfiguration
kubernetesVersion: v1.37.3
clusterName: homelab
# 控制面统一入口。用域名而不是 IP：现在解析到 cp-1，
# 以后扩成 3 控制面时改为解析到 VIP，证书和 kubeconfig 都不用重建。
controlPlaneEndpoint: "k8s-api.home.arpa:6443"
networking:
  podSubnet: 10.244.0.0/16
  serviceSubnet: 10.96.0.0/12
  dnsDomain: cluster.local
apiServer:
  certSANs:
    - k8s-api.home.arpa
    - 192.168.2.11
    - 192.168.2.100
# 国内网络无法访问 registry.k8s.io 时，取消下一行注释
# imageRepository: registry.aliyuncs.com/google_containers
---
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
cgroupDriver: systemd
rotateCertificates: true
```

| 字段 | 作用 | 注意 |
| --- | --- | --- |
| `advertiseAddress` | API Server 通告给其他组件的 IP | 多网卡时不写会选默认路由的网卡 |
| `controlPlaneEndpoint` | 所有节点和 kubeconfig 访问 API Server 的地址 | **初始化后不能修改**，单控制面也建议设置 |
| `podSubnet` | Pod IP 网段 | 必须与 CNI 配置一致，不能与节点网段重叠 |
| `serviceSubnet` | Service ClusterIP 网段 | 不能与节点网段、Pod 网段重叠 |
| `certSANs` | API Server 证书额外包含的地址 | 预留 VIP，以后扩容不用重签证书 |
| `cgroupDriver` | kubelet 的 cgroup 驱动 | 与 containerd 的 `SystemdCgroup = true` 一致 |

先校验配置文件，再看看 kubeadm 会用到哪些默认值：

```bash
kubeadm config validate --config kubeadm-init.yaml
```

```text
ok
```

```bash
kubeadm config print init-defaults | head -20
```

### 1.2 执行初始化

```bash
sudo kubeadm init --config kubeadm-init.yaml --upload-certs | tee kubeadm-init.log
```

整个过程 1～3 分钟。输出按阶段（phase）打印，理解它们就理解了 kubeadm：

```text
[init] Using Kubernetes version: v1.37.3
[preflight] Running pre-flight checks
[preflight] Pulling images required for setting up a Kubernetes cluster
[certs] Using certificateDir folder "/etc/kubernetes/pki"
[certs] Generating "ca" certificate and key
[certs] Generating "apiserver" certificate and key
[certs] apiserver serving cert is signed for DNS names [cp-1 k8s-api.home.arpa kubernetes kubernetes.default ...] and IPs [10.96.0.1 192.168.2.11 192.168.2.100]
...
[kubeconfig] Writing "admin.conf" kubeconfig file
[kubeconfig] Writing "super-admin.conf" kubeconfig file
...
[control-plane] Creating static Pod manifest for "kube-apiserver"
[control-plane] Creating static Pod manifest for "kube-controller-manager"
[control-plane] Creating static Pod manifest for "kube-scheduler"
[etcd] Creating static Pod manifest for local etcd in "/etc/kubernetes/manifests"
[kubelet-start] Starting the kubelet
[wait-control-plane] Waiting for the kubelet to boot up the control plane as static Pods
[api-check] The API server is healthy after 9.5s
[upload-certs] Using certificate key:
4f2c1b...e9a0
[mark-control-plane] Marking the node cp-1 as control-plane by adding the taints [node-role.kubernetes.io/control-plane:NoSchedule]
[bootstrap-token] Using token: abcdef.0123456789abcdef
[addons] Applied essential addon: CoreDNS
[addons] Applied essential addon: kube-proxy

Your Kubernetes control-plane has initialized successfully!
...
You can now join any number of control-plane nodes running the following command on each as root:

  kubeadm join k8s-api.home.arpa:6443 --token abcdef.0123456789abcdef \
	--discovery-token-ca-cert-hash sha256:1a2b...9f \
	--control-plane --certificate-key 4f2c1b...e9a0

Then you can join any number of worker nodes by running the following on each as root:

kubeadm join k8s-api.home.arpa:6443 --token abcdef.0123456789abcdef \
	--discovery-token-ca-cert-hash sha256:1a2b...9f
```

| 阶段 | 做了什么 | 产物 |
| --- | --- | --- |
| `preflight` | 检查 swap、端口、内核参数，拉取镜像 | — |
| `certs` | 生成集群 CA 及各组件证书 | `/etc/kubernetes/pki/` |
| `kubeconfig` | 生成管理员和各组件的 kubeconfig | `/etc/kubernetes/*.conf` |
| `control-plane` / `etcd` | 写出静态 Pod 清单，kubelet 读取后启动 | `/etc/kubernetes/manifests/` |
| `upload-certs` | 把证书加密上传到集群，供其他控制面加入时下载 | Secret `kubeadm-certs`（2 小时后删除） |
| `mark-control-plane` | 给控制面打污点，普通 Pod 不会调度上去 | 污点 `node-role.kubernetes.io/control-plane` |
| `bootstrap-token` | 创建 24 小时有效的加入 token | — |
| `addons` | 部署 CoreDNS 和 kube-proxy | `kube-system` 中的 Deployment / DaemonSet |

`kubeadm-init.log` 里保存了两条 join 命令，后面要用。

### 1.3 看看节点上多了什么

```bash
ls /etc/kubernetes/manifests/
```

```text
etcd.yaml  kube-apiserver.yaml  kube-controller-manager.yaml  kube-scheduler.yaml
```

```bash
sudo crictl ps --name 'kube-|etcd' -o table | awk '{print $1, $7, $4}' | column -t
```

```text
CONTAINER      NAME                     STATE
a1b2c3d4e5f6   kube-apiserver           Running
b2c3d4e5f6a7   etcd                     Running
c3d4e5f6a7b8   kube-controller-manager  Running
d4e5f6a7b8c9   kube-scheduler           Running
```

这四个组件由 kubelet 直接读取 `/etc/kubernetes/manifests/` 作为**静态 Pod** 运行，并不是 Deployment。修改这里的文件，kubelet 会自动重建对应组件。

## 步骤 2 · 配置 kubectl

```bash
mkdir -p "$HOME/.kube"
```

```bash
sudo cp /etc/kubernetes/admin.conf "$HOME/.kube/config" && sudo chown "$(id -u):$(id -g)" "$HOME/.kube/config"
```

```bash
kubectl get nodes
```

```text
NAME   STATUS     ROLES           AGE   VERSION
cp-1   NotReady   control-plane   2m    v1.37.3
```

`NotReady` 是正常的：还没有安装 CNI，kubelet 报告网络插件未就绪。确认原因：

```bash
kubectl describe node cp-1 | grep -i 'NetworkReady'
```

```text
  Ready   False   ...   KubeletNotReady   container runtime network not ready: NetworkReady=false reason:NetworkPluginNotReady message:Network plugin returns error: cni plugin not initialized
```

CoreDNS 也会停在 `Pending`，同样等待 CNI：

```bash
kubectl get pods -n kube-system
```

```text
NAME                           READY   STATUS    RESTARTS   AGE
coredns-7c65d6cfc9-4xk2p       0/1     Pending   0          2m
coredns-7c65d6cfc9-8wqzl       0/1     Pending   0          2m
etcd-cp-1                      1/1     Running   0          2m
kube-apiserver-cp-1            1/1     Running   0          2m
kube-controller-manager-cp-1   1/1     Running   0          2m
kube-proxy-9tmzv               1/1     Running   0          2m
kube-scheduler-cp-1            1/1     Running   0          2m
```

想在本机笔记本上操作集群，把 `admin.conf` 复制过去：

```bash
scp cp-1:.kube/config ~/.kube/config
```

笔记本的 `/etc/hosts` 也要能解析 `k8s-api.home.arpa`。

## 步骤 3 · 安装 CNI（三选一）

CNI 负责给 Pod 分配 IP 并打通跨节点网络。三种方案对比见 [CNI 网络](../platform/cni)，这里**只装一个**。无论选哪个，Pod 网段都必须是 `kubeadm-init.yaml` 中的 `10.244.0.0/16`。

### 方案 A：Calico（推荐，支持 NetworkPolicy）

官方推荐的 Operator 方式。先装 Operator：

```bash
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/tigera-operator.yaml
```

再装集群配置。官方 `custom-resources.yaml` 默认 Pod 网段是 `192.168.0.0/16`，与本手册的节点网段冲突，所以使用仓库里改好的版本：

```yaml [calico-custom-resources.yaml]
apiVersion: operator.tigera.io/v1
kind: Installation
metadata:
  name: default
spec:
  calicoNetwork:
    ipPools:
      - name: default-ipv4-ippool
        blockSize: 26
        cidr: 10.244.0.0/16          # 与 kubeadm 的 podSubnet 一致
        encapsulation: VXLANCrossSubnet
        natOutgoing: Enabled
        nodeSelector: all()
---
apiVersion: operator.tigera.io/v1
kind: APIServer
metadata:
  name: default
spec: {}
---
apiVersion: operator.tigera.io/v1
kind: Goldmane
metadata:
  name: default
---
apiVersion: operator.tigera.io/v1
kind: Whisker
metadata:
  name: default
```

```bash
kubectl create -f calico-custom-resources.yaml
```

等待所有组件可用（约 2～3 分钟）：

```bash
kubectl wait --for=condition=Available tigerastatus --all --timeout=300s
```

```bash
kubectl get tigerastatus
```

```text
NAME        AVAILABLE   PROGRESSING   DEGRADED   SINCE
apiserver   True        False         False      30s
calico      True        False         False      45s
goldmane    True        False         False      40s
ippools     True        False         False      90s
whisker     True        False         False      35s
```

### 方案 B：Cilium（eBPF，可观测性强）

```bash
helm repo add cilium https://helm.cilium.io/ && helm repo update
```

```bash
helm install cilium cilium/cilium --version 1.20.5 -n kube-system --set ipam.mode=kubernetes
```

`ipam.mode=kubernetes` 让 Cilium 使用 kubeadm 分配给每个节点的 Pod 网段（来自 `podSubnet`）。等待就绪：

```bash
kubectl -n kube-system rollout status ds/cilium --timeout=300s
```

想替换掉 kube-proxy、启用 Hubble 等高级用法，见 [CNI 网络](../platform/cni)。

### 方案 C：Flannel（最简单，不支持 NetworkPolicy）

Flannel 默认 Pod 网段正好是 `10.244.0.0/16`：

```bash
kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
```

```bash
kubectl -n kube-flannel rollout status ds/kube-flannel-ds --timeout=180s
```

### 确认节点变为 Ready

```bash
kubectl get nodes
```

```text
NAME   STATUS   ROLES           AGE   VERSION
cp-1   Ready    control-plane   8m    v1.37.3
```

```bash
kubectl get pods -n kube-system -l k8s-app=kube-dns
```

```text
NAME                       READY   STATUS    RESTARTS   AGE
coredns-7c65d6cfc9-4xk2p   1/1     Running   0          8m
coredns-7c65d6cfc9-8wqzl   1/1     Running   0          8m
```

## 步骤 4 · 加入工作节点

在每台 worker 上，执行 `kubeadm-init.log` 中**不带** `--control-plane` 的那条命令：

```bash
sudo kubeadm join k8s-api.home.arpa:6443 --token abcdef.0123456789abcdef --discovery-token-ca-cert-hash sha256:1a2b...9f
```

```text
[preflight] Running pre-flight checks
[preflight] Reading configuration from the "kubeadm-config" ConfigMap in namespace "kube-system"...
[kubelet-start] Writing kubelet configuration to file "/var/lib/kubelet/config.yaml"
[kubelet-start] Starting the kubelet
[kubelet-start] Waiting for the kubelet to perform the TLS Bootstrap

This node has joined the cluster:
* Certificate signing request was sent to apiserver and a response was received.
* The Kubelet was informed of the new secure connection details.
```

`--discovery-token-ca-cert-hash` 让新节点校验它连上的确实是这个集群的 API Server，防止中间人攻击，不要省略。

token 24 小时后过期。过期或者找不到日志时，在 cp-1 上重新生成完整的 join 命令：

```bash
kubeadm token create --print-join-command
```

回到 cp-1 观察节点加入：

```bash
kubectl get nodes -o wide -w
```

```text
NAME       STATUS   ROLES           AGE   VERSION   INTERNAL-IP    OS-IMAGE             CONTAINER-RUNTIME
cp-1       Ready    control-plane   15m   v1.37.3   192.168.2.11   Ubuntu 24.04.1 LTS   containerd://2.4.2
worker-1   Ready    <none>          90s   v1.37.3   192.168.2.21   Ubuntu 24.04.1 LTS   containerd://2.4.2
worker-2   Ready    <none>          80s   v1.37.3   192.168.2.22   Ubuntu 24.04.1 LTS   containerd://2.4.2
worker-3   Ready    <none>          70s   v1.37.3   192.168.2.23   Ubuntu 24.04.1 LTS   containerd://2.4.2
```

`ROLES` 为 `<none>` 只是缺少角色标签，不影响使用。想显示 `worker`：

```bash
for n in worker-1 worker-2 worker-3; do kubectl label node $n node-role.kubernetes.io/worker=; done
```

## 步骤 5 · 8 项验收

`kubectl get nodes` 全是 Ready 只说明 kubelet 在汇报，不代表集群可用。逐项确认：

**1. 节点全部 Ready，版本一致**

```bash
kubectl get nodes -o custom-columns=NAME:.metadata.name,READY:.status.conditions[-1].type,VERSION:.status.nodeInfo.kubeletVersion,POD_CIDR:.spec.podCIDR
```

```text
NAME       READY   VERSION   POD_CIDR
cp-1       Ready   v1.37.3   10.244.0.0/24
worker-1   Ready   v1.37.3   10.244.1.0/24
worker-2   Ready   v1.37.3   10.244.2.0/24
worker-3   Ready   v1.37.3   10.244.3.0/24
```

每个节点从 `podSubnet` 中分到一个 `/24`，这就是该节点上 Pod 的 IP 范围。

**2. 系统组件全部 Running**

```bash
kubectl get pods -A --field-selector=status.phase!=Running
```

```text
No resources found
```

**3. API Server 健康检查**

```bash
kubectl get --raw='/readyz?verbose' | tail -3
```

```text
[+]poststarthook/apiservice-discovery-controller ok
[+]shutdown ok
readyz check passed
```

**4. etcd 健康**

```bash
kubectl -n kube-system exec etcd-cp-1 -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key endpoint health
```

```text
https://127.0.0.1:2379 is healthy: successfully committed proposal: took = 8.1ms
```

**5. 集群内 DNS**

```bash
kubectl run dnstest --image=busybox:1.36 --rm -it --restart=Never -- nslookup kubernetes.default.svc.cluster.local
```

```text
Server:    10.96.0.10
Address:   10.96.0.10:53

Name:   kubernetes.default.svc.cluster.local
Address: 10.96.0.1
```

`10.96.0.10` 是 CoreDNS 的 Service IP，`10.96.0.1` 是 `kubernetes` Service，都来自 `serviceSubnet`。

**6. 跨节点 Pod 网络**

用 DaemonSet 在每个节点上各放一个 Pod：

```yaml [nettest.yaml]
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: nettest
  namespace: default
spec:
  selector:
    matchLabels:
      app: nettest
  template:
    metadata:
      labels:
        app: nettest
    spec:
      containers:
        - name: web
          image: traefik/whoami:v1.11.0
          ports:
            - containerPort: 80
          resources:
            requests: {cpu: 10m, memory: 16Mi}
            limits: {memory: 32Mi}
---
apiVersion: v1
kind: Service
metadata:
  name: nettest
  namespace: default
spec:
  selector:
    app: nettest
  ports:
    - port: 80
```

```bash
kubectl apply -f nettest.yaml && kubectl rollout status ds/nettest
```

```bash
kubectl get pods -l app=nettest -o wide
```

```text
NAME            READY   STATUS    RESTARTS   AGE   IP           NODE
nettest-6xk2p   1/1     Running   0          20s   10.244.1.5   worker-1
nettest-b8wqz   1/1     Running   0          20s   10.244.2.4   worker-2
nettest-q4r7m   1/1     Running   0          20s   10.244.3.3   worker-3
```

控制面有污点，所以没有 Pod 调度到 cp-1。从 worker-1 上的 Pod 逐个访问其他节点的 Pod IP：

```bash
SRC=$(kubectl get pods -l app=nettest --field-selector spec.nodeName=worker-1 -o name)
```

```bash
for ip in $(kubectl get pods -l app=nettest -o jsonpath='{.items[*].status.podIP}'); do kubectl exec $SRC -- wget -qO- --timeout=3 http://$ip/ | grep -E '^(Hostname|IP: 10)'; done
```

```text
Hostname: nettest-6xk2p
IP: 10.244.1.5
Hostname: nettest-b8wqz
IP: 10.244.2.4
Hostname: nettest-q4r7m
IP: 10.244.3.3
```

三个节点都能访问到，说明 CNI 的跨节点转发正常。

**7. Service 负载均衡**

```bash
kubectl run client --image=busybox:1.36 --rm -it --restart=Never -- sh -c 'for i in $(seq 6); do wget -qO- http://nettest/ | grep Hostname; done'
```

`Hostname` 在三个 Pod 之间轮换，说明 kube-proxy 的 Service 规则工作正常。

**8. 证书有效期**

```bash
sudo kubeadm certs check-expiration | head -8
```

```text
CERTIFICATE                EXPIRES                  RESIDUAL TIME   CERTIFICATE AUTHORITY   EXTERNALLY MANAGED
admin.conf                 Dec 01, 2027 10:00 UTC   364d            ca                      no
apiserver                  Dec 01, 2027 10:00 UTC   364d            ca                      no
apiserver-etcd-client      Dec 01, 2027 10:00 UTC   364d            etcd-ca                 no
...
```

组件证书默认 1 年，CA 证书 10 年。按 [升级与维护](./upgrade) 定期升级会自动续期。

验收完成后清理测试资源：

```bash
kubectl delete -f nettest.yaml
```

## 部署后的必要附件

集群可用后，按需安装：

| 组件 | 作用 | 文章 |
| --- | --- | --- |
| MetalLB | 给 LoadBalancer Service 分配外部 IP | [MetalLB](../platform/metallb) |
| Traefik | 七层入口，Ingress / IngressRoute / Gateway API | [Traefik](../platform/traefik) |
| StorageClass | 动态创建 PV | [local-path](../platform/local-path)、[NFS](../platform/nfs-provisioner) |
| metrics-server | `kubectl top` 与 HPA | [调度与弹性](../platform/scheduling) |
| Prometheus | 监控与告警 | [kube-prometheus-stack](../platform/prometheus-stack) |
| etcd 备份 | 定时快照 | [etcd 备份与恢复](./etcd-backup) |

## 重置集群

实验环境要能随时推倒重来。在**每个节点**上执行仓库里的重置脚本（先 worker 后控制面）：

```bash
sudo ./reset-node.sh
```

脚本做了这些事：`kubeadm reset -f`，删除 CNI 配置和 etcd 数据，删除 CNI 创建的虚拟网卡，清空 iptables 规则，删除 kubeconfig。之后从步骤 1 重新开始即可。

只移除一个工作节点而不是整个集群：

```bash
kubectl drain worker-3 --ignore-daemonsets --delete-emptydir-data
```

```bash
kubectl delete node worker-3
```

然后在 worker-3 上执行 `reset-node.sh`。

::: danger reset 会删除数据
`kubeadm reset` 会移除本地 etcd 数据与 kubelet 状态。生产环境执行前必须确认 etcd 已备份（见 [etcd 备份与恢复](./etcd-backup)），且节点已从负载均衡中摘除。
:::

## 另一种方式：Ansible 自动化

想把上面的步骤一次跑完，可以用 Ansible：

- 原书配套的 playbook：[iKubernetes/learning-k8s/ansible-k8s-install](https://github.com/iKubernetes/learning-k8s/tree/master/ansible-k8s-install)，按 README 修改 IP 后执行 `cluster-install.sh`，再选择 Flannel / Calico / Cilium 对应的 playbook。它会执行 `kubeadm reset -f`，不要在已有集群上运行。
- 社区标准方案 Kubespray：见 [Kubespray](./install/kubespray)，支持扩缩容和升级。

## 常见问题

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `init` 卡在 `wait-control-plane` | kubelet 起不来 / cgroup 驱动不一致 | `journalctl -u kubelet -n 100`，检查 `SystemdCgroup` |
| `init` 报 `port 6443 is in use` | 上次失败的残留 | 执行 `reset-node.sh` 后重试 |
| 节点 `NotReady` | CNI 未装，或 CNI 的 Pod 网段与 `podSubnet` 不一致 | 看 CNI Pod 日志与 `kubectl get node -o yaml` 中的 `podCIDR` |
| CoreDNS `Pending` | CNI 未就绪 | 等 CNI 就绪 |
| CoreDNS `CrashLoopBackOff` | 节点 `/etc/resolv.conf` 指向 127.0.0.53 造成循环 | kubelet 的 `resolvConf` 指向 `/run/systemd/resolve/resolv.conf`（Ubuntu 默认已处理） |
| `join` 报 token 无效 | token 过期（24 小时） | `kubeadm token create --print-join-command` |
| `join` 报 `could not resolve k8s-api.home.arpa` | worker 的 hosts 没写 | 补上 `/etc/hosts` |
| 跨节点 Pod 不通 | 防火墙拦截 VXLAN 端口 | 放行 4789/udp（Calico）或 8472/udp（Flannel/Cilium） |
| 多网卡选错地址 | kubelet 用了错误的 IP | `InitConfiguration`/`JoinConfiguration` 的 `nodeRegistration.kubeletExtraArgs` 设置 `node-ip` |

## 进阶挑战

1. 不用配置文件，只用命令行参数完成一次初始化，对比两者能表达的内容差异。
2. 用 `kubeadm init phase` 单独执行某个阶段，例如 `sudo kubeadm init phase certs all --config kubeadm-init.yaml`，观察生成了什么。
3. 按 [kubeadm 高可用](./install/kubeadm) 再加入两个控制面，把 `k8s-api.home.arpa` 改为指向 VIP。
4. 把 CNI 从 Flannel 换成 Calico，记录需要清理哪些残留（CNI 配置、虚拟网卡、iptables 规则）。

## 小结

- 用配置文件初始化，`controlPlaneEndpoint` 用域名，为以后扩容留出余地。
- 控制面组件是静态 Pod，配置在 `/etc/kubernetes/manifests/`，证书在 `/etc/kubernetes/pki/`。
- CNI 的 Pod 网段必须与 `podSubnet` 一致，这是「节点 NotReady」最常见的原因。
- 部署完成不等于可用，8 项验收至少跑一遍。

## 延伸阅读

- [kubeadm 官方文档](https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/)
- [kubeadm 配置 API v1beta4](https://kubernetes.io/docs/reference/config-api/kubeadm-config.v1beta4/)
- [Calico 安装](https://docs.tigera.io/calico/latest/getting-started/kubernetes/self-managed-onprem/onpremises)
- [Cilium 安装](https://docs.cilium.io/en/stable/gettingstarted/k8s-install-default/)
- 下一步：[升级与维护](./upgrade) · [第一个应用](./first-app)
