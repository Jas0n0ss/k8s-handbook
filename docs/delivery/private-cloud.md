---
level: "L4 · 实战"
difficulty: "实战"
duration: "120 分钟"
prereq: "集群部署、CNI、Ingress、存储、集群面板"
---

# 私有云环境综合案例

> 前面几章都在「已经有一个集群」的前提下工作。这一章把整本手册串起来：从六台裸机开始，一层层装出控制平面、网络、入口、存储、指标、面板和业务，每一层都有验收命令。走完一遍，你就拥有了一套能讲清楚每一层依赖的私有云，并且有一份脚本能随时证明它是健康的。

## 你将学到

- 私有云交付的七个层次，以及每层的验收标准
- 用一个脚本装齐 MetalLB、Traefik、NFS CSI、metrics-server，并固定版本
- 用一份冒烟清单同时验证网络、入口、负载均衡、存储和 DNS
- 用按层验收脚本做交付检查和日常巡检
- 故障演练：某一层坏掉时，症状会出现在哪一层

## 为什么需要它

真实环境里没有「集群已经装好了」这种好事。你要先有网络、有主机、有镜像源，再解决 CNI、入口、存储，最后才轮到业务。每一层都依赖下一层，任何一层偷懒，故障都会在业务层以「莫名其妙」的形式出现：PVC `Pending` 让数据库起不来，MetalLB 没装让入口没有 IP，CoreDNS 异常让所有服务互相找不到。

| 层 | 内容 | 本手册对应章节 | 本章验收 |
| --- | --- | --- | --- |
| 1 主机 | 6 台主机、内核参数、containerd | [实验环境](/start/environment) | 节点 Ready |
| 2 控制平面 + CNI | kubeadm、Calico | [kubeadm 部署集群](/start/cluster-install) | `/readyz`、kube-system 健康 |
| 3 网络服务 | MetalLB、Traefik | [MetalLB](/platform/metallb)、[Traefik](/platform/traefik) | Traefik 拿到 .210 |
| 4 存储 | local-path（默认）、NFS CSI | [存储扩展](/platform/storage-addons) | RWX PVC 可绑定 |
| 5 指标与观测 | metrics-server、Prometheus | [调度与弹性](/platform/scheduling)、[Prometheus](/platform/prometheus-stack) | `kubectl top` |
| 6 平台工具 | 面板、GitLab、Harbor | [集群面板](dashboards)、[GitLab](gitlab)、[Harbor](/platform/harbor) | 能登录 |
| 7 业务 | WordPress、微服务商城 | [WordPress](wordpress)、[微服务商城](microservices) | 域名可访问 |

```mermaid
%% title: 私有云的分层交付
flowchart LR
  subgraph L_infra["主机与集群"]
    h("<b>6 台主机</b><br/>prepare-node"):::external
    k("<b>kubeadm +<br/>Calico</b><br/>控制平面"):::security
  end
  subgraph L_plat["平台层"]
    lb("<b>MetalLB +<br/>Traefik</b><br/>192.168.2.210"):::messagebus
    st[("<b>存储</b><br/>local-path +<br/>NFS CSI")]:::database
    ms("<b>metrics-server</b>"):::backend
    acc("<b>acceptance.sh</b><br/>按层验收"):::security
  end
  subgraph L_biz["工具与业务"]
    tool("<b>Headlamp /<br/>GitLab</b>"):::frontend
    app("<b>WordPress / 商城</b>"):::cloud
  end
  h --> k
  k --> lb
  lb --> st
  st --> ms
  ms --> tool
  tool --> app
  ms -.-> acc
```

> 图：私有云的分层交付顺序，下层未就绪时上层不要开始。

## 核心概念

### 地址规划先于一切

私有云最难改的是地址。统一实验环境的规划：

| 用途 | 地址 |
| --- | --- |
| 节点网段 | 192.168.2.0/24，cp-1..3 为 .11–.13，worker-1..3 为 .21–.23 |
| API Server | `k8s-api.home.arpa:6443`，单控制面时指向 cp-1，HA 时指向 VIP .100 |
| NFS 服务器 | 192.168.2.101，导出 `/nfs` |
| MetalLB 地址池 | 192.168.2.210–.250 |
| Traefik 入口 | 固定 192.168.2.210，`*.home.arpa` 都解析到这里 |
| Pod / Service 网段 | 10.244.0.0/16 / 10.96.0.0/12 |

三个网段（节点、Pod、Service）绝不能重叠，MetalLB 地址池必须在节点网段内且不被 DHCP 分配出去。kubeadm 初始化时写进 `controlPlaneEndpoint` 的是域名而不是 IP，以后从单控制面扩到三控制面时只改 DNS，证书不用重签。

### 版本固定

交付脚本里的每个组件都写死版本：

| 组件 | 版本 |
| --- | --- |
| Kubernetes | v1.37.3 |
| containerd | 2.4.2 |
| Calico | v3.33.1 |
| MetalLB chart | 0.16.2 |
| Traefik chart | 43.0.0（Traefik v3.8） |
| csi-driver-nfs chart | 4.13.6 |
| metrics-server chart | 3.14.0 |

`helm install` 不写 `--version` 等于每次装最新版，两周后重建的集群就和今天不一样了。升级时改脚本里的版本号，走一遍验收脚本，再合并。

### 冒烟测试为什么要跨节点

很多问题只在跨节点时出现：CNI 的跨节点隧道不通、NFS 在某个节点没装客户端、kube-proxy 规则不同步。冒烟清单用 `topologySpreadConstraints` 强制两个副本落在不同节点，每个副本的 initContainer 往同一个 RWX 卷写一行「我是谁、在哪个节点」，nginx 再把这个文件提供出来。一个 `curl` 就能同时证明：

- 两个节点都能挂载 NFS（存储层）
- Service 能把流量分到两个节点的 Pod（网络层）
- Traefik 能按域名路由（入口层）
- MetalLB 能分配并宣告地址（负载均衡层）

### 验收脚本的写法

验收脚本只做只读检查，每一项要么 PASS 要么 FAIL，退出码等于失败项数。这样它既能在交付时人工跑，也能放进 CronJob 或 CI 里做巡检，失败时非零退出触发告警。

## 动手实验

### 实验：从裸机到业务，逐层交付与验收

**目标**：`acceptance.sh` 全部 PASS，`smoke.home.arpa`、`blog.home.arpa`、`shop.home.arpa` 都能打开。

**环境**：6 台主机（或最少 1 控制面 + 2 worker），按[实验环境](/start/environment)规划好地址；一台 NFS 服务器 192.168.2.101。清单在 [`labs/delivery/private-cloud/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/private-cloud)。

**步骤 1 · 第 1 层：主机准备**

在**每台节点**上执行 L1 的准备脚本（关 swap、加载内核模块、sysctl、装 containerd 与 kubeadm）：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/start/environment
sudo ./prepare-node-ubuntu.sh v1.37
```

具体每一步做了什么，见[实验环境](/start/environment)。完成后检查：

```bash
swapon --show                 # 无输出
lsmod | grep -E 'overlay|br_netfilter'
sysctl net.ipv4.ip_forward    # = 1
systemctl is-active containerd kubelet
```

kubelet 此时是 `activating` 并不断重启，这是正常的——还没有 `kubeadm init`。

NFS 服务器上：

```bash
sudo dnf install -y nfs-utils          # Debian/Ubuntu 用 apt install nfs-kernel-server
sudo mkdir -p /nfs && sudo chmod 777 /nfs
echo "/nfs 192.168.2.0/24(rw,sync,no_subtree_check,no_root_squash)" | sudo tee /etc/exports
sudo systemctl enable --now nfs-server
sudo exportfs -rav
```

每台 worker 都要有 NFS 客户端（`nfs-utils` 或 `nfs-common`），否则 Pod 调度到该节点时挂载失败。

**步骤 2 · 第 2 层：控制平面与 CNI**

在 cp-1 上：

```bash
cd ~/k8s-handbook/labs/start/cluster-install
sudo kubeadm init --config kubeadm-init.yaml --upload-certs
mkdir -p ~/.kube && sudo cp /etc/kubernetes/admin.conf ~/.kube/config && sudo chown "$(id -u):$(id -g)" ~/.kube/config
```

装 Calico：

```bash
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/tigera-operator.yaml
kubectl create -f calico-custom-resources.yaml
kubectl -n calico-system rollout status ds/calico-node --timeout=5m
```

把 `kubeadm init` 输出的 `kubeadm join ...` 命令在每个 worker 上执行，然后：

```bash
kubectl get nodes -o wide
```

```console
NAME       STATUS   ROLES           VERSION   INTERNAL-IP
cp-1       Ready    control-plane   v1.37.3   192.168.2.11
worker-1   Ready    <none>          v1.37.3   192.168.2.21
worker-2   Ready    <none>          v1.37.3   192.168.2.22
worker-3   Ready    <none>          v1.37.3   192.168.2.23
```

每个参数的解释和 8 项验收见 [kubeadm 部署集群](/start/cluster-install)。

**步骤 3 · 第 3~5 层：一键安装附加组件**

以下在你的工作机（已配置 kubeconfig、装了 helm）上，于仓库根目录执行。先看脚本做了什么：

```bash [labs/delivery/private-cloud/install-addons.sh（节选）]
METALLB_VERSION=0.16.2
TRAEFIK_VERSION=43.0.0
NFS_CSI_VERSION=4.13.6
METRICS_SERVER_VERSION=3.14.0

step "第 3 层：MetalLB ${METALLB_VERSION}"
helm upgrade --install metallb metallb/metallb --version "$METALLB_VERSION" \
  -n metallb-system --create-namespace --wait --timeout 5m
kubectl -n metallb-system wait --for=condition=available deploy/metallb-controller --timeout=180s
kubectl apply -f "$ROOT/labs/network/metallb/metallb.yml"

step "第 3 层：Traefik chart ${TRAEFIK_VERSION}（入口 192.168.2.210）"
helm upgrade --install traefik traefik/traefik --version "$TRAEFIK_VERSION" \
  -n traefik-system --create-namespace -f "$ROOT/labs/network/traefik/values.yaml" \
  --wait --timeout 5m

step "第 4 层：csi-driver-nfs ${NFS_CSI_VERSION} + StorageClass nfs-csi"
helm upgrade --install csi-driver-nfs csi-driver-nfs/csi-driver-nfs --version "$NFS_CSI_VERSION" \
  -n kube-system --wait --timeout 5m
kubectl apply -f "$ROOT/labs/delivery/private-cloud/nfs-csi-storageclass.yaml"

step "第 5 层：metrics-server chart ${METRICS_SERVER_VERSION}"
helm upgrade --install metrics-server metrics-server/metrics-server --version "$METRICS_SERVER_VERSION" \
  -n kube-system --set 'args={--kubelet-insecure-tls}' --wait --timeout 5m
```

几个细节：

- MetalLB 的 `IPAddressPool` 依赖 webhook，controller 就绪前 apply 会报 `failed calling webhook`，所以中间多一次 `wait`。
- Traefik 的 values 启用了 Ingress provider，创建默认 IngressClass `traefik`，并用 `metallb.io/loadBalancerIPs` 注解固定入口 IP 为 .210。
- `--kubelet-insecure-tls`：kubeadm 默认的 kubelet 服务证书是自签的，metrics-server 校验不过。生产应开启 kubelet 证书轮换并签发正式证书，然后去掉这个参数。

再装 local-path 作为默认 StorageClass（单节点卷，给数据库这类 RWO 场景用）：

```bash
kubectl apply -f labs/storage/local-path/local-path-storage.yaml
kubectl patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
```

然后执行脚本：

```bash
bash labs/delivery/private-cloud/install-addons.sh
```

```console
==> 第 3 层：MetalLB 0.16.2
Release "metallb" does not exist. Installing it now.
...
==> 第 3 层：Traefik chart 43.0.0（入口 192.168.2.210）
NAME      TYPE           CLUSTER-IP     EXTERNAL-IP     PORT(S)
traefik   LoadBalancer   10.96.12.180   192.168.2.210   80:31080/TCP,443:31443/TCP
...
==> 完成
NAME                   PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE
local-path (default)   rancher.io/local-path   Delete          WaitForFirstConsumer
nfs-csi                nfs.csi.k8s.io          Delete          Immediate
NAME      CONTROLLER                      PARAMETERS   AGE
traefik   traefik.io/ingress-controller   <none>       1m
```

脚本可重复执行：`helm upgrade --install` 是幂等的，中途失败修好后直接重跑。

**步骤 4 · 端到端冒烟**

```yaml [labs/delivery/private-cloud/smoke-test.yaml（节选）]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: smoke
spec:
  replicas: 2
  template:
    spec:
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: DoNotSchedule
          labelSelector:
            matchLabels:
              app: web
      initContainers:
        - name: writer
          image: busybox:1.38
          env:
            - name: NODE
              valueFrom:
                fieldRef:
                  fieldPath: spec.nodeName
            - name: POD
              valueFrom:
                fieldRef:
                  fieldPath: metadata.name
          command: ["sh", "-c", "echo \"$(date +%T) $POD on $NODE\" >> /share/index.html"]
          volumeMounts:
            - name: share
              mountPath: /share
      containers:
        - name: nginx
          image: nginxinc/nginx-unprivileged:1.29
          volumeMounts:
            - name: share
              mountPath: /usr/share/nginx/html
              readOnly: true
      volumes:
        - name: share
          persistentVolumeClaim:
            claimName: shared        # nfs-csi, ReadWriteMany
```

```bash
kubectl apply -f labs/delivery/private-cloud/smoke-test.yaml
kubectl -n smoke rollout status deploy/web
kubectl -n smoke get pods -o wide
kubectl -n smoke get svc web-lb
echo "192.168.2.210 smoke.home.arpa" | sudo tee -a /etc/hosts
curl -s http://smoke.home.arpa/
```

```console
NAME                   READY   STATUS    NODE
web-6c9f8d7b5d-4kx2p   1/1     Running   worker-1
web-6c9f8d7b5d-q8m7z   1/1     Running   worker-3

NAME     TYPE           CLUSTER-IP     EXTERNAL-IP     PORT(S)
web-lb   LoadBalancer   10.96.201.44   192.168.2.211   80:30917/TCP

10:31:05 web-6c9f8d7b5d-4kx2p on worker-1
10:31:06 web-6c9f8d7b5d-q8m7z on worker-3
```

两行来自两个节点，写进了同一个文件——NFS 在两个节点都能挂载。再直接访问 MetalLB 分配的地址：

```bash
curl -s http://192.168.2.211/
```

内容相同，说明 L4 负载均衡独立工作，不依赖 Traefik。

**步骤 5 · 按层验收**

```bash
bash labs/delivery/private-cloud/acceptance.sh
```

```console
[第 1-2 层] 节点与控制平面
  PASS  所有节点 Ready
  PASS  所有节点 kubelet 版本一致
  PASS  API Server /readyz
  PASS  kube-system 无异常 Pod
[第 3 层] 网络、负载均衡、入口
  PASS  CoreDNS 能解析 kubernetes.default
  PASS  MetalLB 地址池存在
  PASS  Traefik 拿到 192.168.2.210
  PASS  默认 IngressClass 为 traefik
[第 4 层] 存储
  PASS  存在默认 StorageClass
  PASS  StorageClass nfs-csi 存在
  PASS  集群内无 Pending PVC
[第 5 层] 指标
  PASS  metrics.k8s.io 可用
  PASS  kubectl top nodes
[端到端] smoke 命名空间（先 kubectl apply -f smoke-test.yaml）
  PASS  web 两个副本就绪
  PASS  两个副本在不同节点
  PASS  共享卷里有两行记录
  PASS  Ingress smoke.home.arpa 返回 200
  PASS  LoadBalancer 192.168.2.211 返回 200

全部通过
```

脚本的核心只有一个函数：

```bash
check() {
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then
    printf '  PASS  %s\n' "$name"
  else
    printf '  FAIL  %s\n' "$name"
    fail=$((fail + 1))
  fi
}
```

想加检查项，就加一行 `check "描述" 命令`。

**步骤 6 · 第 6 层：平台工具**

按顺序部署面板和代码平台，每装一个都回来跑一次验收：

```bash
# 面板
helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm install headlamp headlamp/headlamp --version 0.46.0 -n headlamp --create-namespace \
  -f labs/delivery/dashboards/headlamp-values.yaml
kubectl apply -f labs/delivery/dashboards/rbac-readonly.yaml

# GitLab（需要 4Gi 以上空闲内存）
kubectl apply -k labs/delivery/gitlab
kubectl -n gitlab rollout status statefulset/gitlab --timeout=20m

bash labs/delivery/private-cloud/acceptance.sh
```

详细步骤见[集群面板](dashboards)与 [GitLab 平台部署](gitlab)。

**步骤 7 · 第 7 层：业务上线**

```bash
kubectl apply -k labs/delivery/wordpress
kubectl -n blog rollout status deploy/wordpress

kubectl apply -k labs/delivery/microservices/tracing
kubectl apply -k labs/delivery/microservices/shop
kubectl -n shop wait --for=condition=available deploy --all --timeout=10m

echo "192.168.2.210 blog.home.arpa shop.home.arpa jaeger.home.arpa headlamp.home.arpa gitlab.home.arpa" | sudo tee -a /etc/hosts
for h in blog shop jaeger headlamp gitlab; do
  printf '%-10s %s\n' "$h" "$(curl -s -o /dev/null -w '%{http_code}' http://$h.home.arpa/)"
done
```

```console
blog       302
shop       200
jaeger     200
headlamp   200
gitlab     302
```

`302` 是 WordPress 跳安装页、GitLab 跳登录页，都是正常的。

**步骤 8 · 故障演练：一层坏掉，症状在哪**

每个演练做完都要恢复，再跑一次验收确认回到全绿。

*演练 A：存储层*

```bash
# 在 NFS 服务器上
sudo systemctl stop nfs-server
```

```bash
kubectl -n smoke rollout restart deploy/web
kubectl -n smoke get pods -w
kubectl -n smoke describe pod -l app=web | grep -A3 Events
```

新 Pod 卡在 `ContainerCreating`，Events 里是 `MountVolume.SetUp failed ... mount.nfs: Connection timed out`。注意旧 Pod 还在跑（`maxUnavailable` 默认 25%），所以业务可能看起来「还好」——这正是存储故障容易被忽视的原因。恢复：`sudo systemctl start nfs-server`。

*演练 B：负载均衡层*

```bash
kubectl -n metallb-system scale deploy metallb-controller --replicas=0
kubectl -n smoke delete svc web-lb && kubectl apply -f labs/delivery/private-cloud/smoke-test.yaml
kubectl -n smoke get svc web-lb
```

新 Service 的 `EXTERNAL-IP` 一直 `<pending>`，但已经分配了的 Traefik .210 不受影响（speaker 仍在宣告）。恢复：`kubectl -n metallb-system scale deploy metallb-controller --replicas=1`。

*演练 C：DNS*

```bash
kubectl -n kube-system scale deploy coredns --replicas=0
kubectl -n shop logs deploy/frontend --tail=3
bash labs/delivery/private-cloud/acceptance.sh | grep FAIL
```

商城前端开始报 `name resolver error`，验收脚本的 DNS 项 FAIL。一个 DNS 故障就能让所有微服务同时报错，而每个服务看起来都「没问题」。恢复：`kubectl -n kube-system scale deploy coredns --replicas=2`。

**步骤 9 · 清理**

只清理冒烟测试，保留集群继续做其他章节：

```bash
kubectl delete -f labs/delivery/private-cloud/smoke-test.yaml
```

整套推倒重来，在每个节点上（先 worker 后控制面）执行：

```bash
sudo bash labs/start/cluster-install/reset-node.sh
```

### 验证清单

- [ ] `acceptance.sh` 退出码为 0
- [ ] 冒烟页面显示来自两个不同节点的两行记录
- [ ] Traefik 固定在 192.168.2.210，冒烟 LoadBalancer 拿到池内地址
- [ ] `blog`、`shop`、`jaeger`、`headlamp`、`gitlab` 五个域名均可访问
- [ ] 三个故障演练都能复现症状并恢复到全绿

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| 节点 `NotReady` | CNI 未装好或 Pod CIDR 不一致 | `kubectl -n calico-system get pods`；核对 `podSubnet` 与 Calico `cidr` |
| MetalLB 地址池 apply 报 webhook 错误 | controller 未就绪 | 等 `metallb-controller` available 后重试 |
| Traefik `EXTERNAL-IP` 不是 .210 | 注解未生效或地址被占用 | `kubectl -n traefik-system describe svc traefik` 看 Events |
| `nfs-csi` PVC `Pending` | NFS 服务器不可达或未导出 | 在节点上 `showmount -e 192.168.2.101` |
| Pod 挂载 NFS 失败，只发生在某个节点 | 该节点没装 NFS 客户端 | 装 `nfs-utils` / `nfs-common` |
| `kubectl top` 报 `Metrics API not available` | metrics-server 未就绪或 x509 错误 | 看 metrics-server 日志，确认 `--kubelet-insecure-tls` |
| 冒烟 Deployment 只有一个副本就绪 | 可调度的 worker 少于 2 个 | `DoNotSchedule` 的预期行为，加节点或改 `ScheduleAnyway` |

## 进阶挑战

1. 扩到 3 控制面：用 kube-vip 提供 VIP 192.168.2.100，把 `k8s-api.home.arpa` 改解析到 VIP，验证关掉 cp-1 后 `kubectl` 仍可用（参考[集群升级](/start/upgrade)中的控制面操作）。
2. 把 `acceptance.sh` 做成镜像，用 CronJob 每 10 分钟跑一次，失败时通过 Alertmanager 发通知。
3. 用 Argo CD 管理第 3~7 层的所有组件（参考 [Argo CD 实战](/tech/argocd-lab)），让「重建集群」变成 `kubeadm init` + 一个 Application。
4. 把所有镜像同步到 Harbor，切断外网后重建一次，记录还缺哪些镜像。

## 小结

- 私有云交付是分层工程：主机 → 控制平面 → 网络服务 → 存储 → 指标 → 平台 → 业务，跳层就会在业务层还债。
- 地址规划和版本固定是两件最先做、最难改的事。
- 一份跨节点的冒烟清单能同时验证四层，一份按层验收脚本能把「集群健康」变成可重复的结论。
- 故障演练的意义是建立「症状 → 所在层」的直觉。

## 延伸阅读

- [kubeadm 配置 API 参考（v1beta4）](https://kubernetes.io/docs/reference/config-api/kubeadm-config.v1beta4/)
- [MetalLB 配置](https://metallb.io/configuration/)
- [csi-driver-nfs](https://github.com/kubernetes-csi/csi-driver-nfs)
- 相关章节：[微服务商城实战](microservices)、[集群面板](dashboards)
