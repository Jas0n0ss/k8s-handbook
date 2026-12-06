---
level: "L3 · 平台"
difficulty: "入门"
duration: "40 分钟"
prereq: "Service 类型、二层网络基础"
---

# MetalLB

::: info 本文清单
所有 YAML 与脚本位于 [`labs/network/metallb/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/metallb)，文末「本文清单文件」一节有完整内容。
:::

裸金属集群没有云厂商的负载均衡器，`type: LoadBalancer` 的 Service 会一直处于 `<pending>`。MetalLB 从一段局域网 IP 里分配地址，并通过 ARP（L2 模式）或 BGP 把它宣告出去。

| 文件 | 说明 |
| --- | --- |
| `metallb-native.yaml` | 官方安装清单（v0.15.2 快照；最新版见下方命令） |
| `metallb.yml` | 地址池 `192.168.2.210-192.168.2.250` + L2 宣告 |
| `metallb-test.yml` | whoami 测试应用 + LoadBalancer Service（固定 `192.168.2.220`） |

先看地址分配与宣告链路：

```mermaid
%% title: MetalLB L2 模式的地址分配与宣告
flowchart TD
  client["局域网客户端<br/>访问 VIP"]:::external
  svc["Service<br/>type=LoadBalancer"]:::frontend
  ctrl["MetalLB controller<br/>分配外部 IP"]:::backend
  pool[("IPAddressPool<br/>192.168.2.210–250")]:::database
  adv["L2Advertisement<br/>宣告策略"]:::security
  speaker["MetalLB speaker<br/>ARP 应答"]:::messagebus
  nic["节点网卡"]:::cloud

  client -->|"访问 VIP"| nic
  nic -->|"转发"| svc
  svc -->|"待分配"| ctrl
  ctrl -->|"选池"| pool
  ctrl -->|"回写 IP"| svc
  adv -->|"绑定"| pool
  adv -->|"驱动"| speaker
  speaker -->|"ARP 应答"| nic
```

## 安装

使用仓库内的快照：

```bash
kubectl apply -f metallb-native.yaml
```

或直接使用最新版：

```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml
```

等待 controller 和 speaker 就绪后再配置地址池（否则 webhook 会拒绝）：

```bash
kubectl -n metallb-system wait --for=condition=Ready pod --all --timeout=120s
```

```bash
kubectl apply -f metallb.yml
```

地址池要选**路由器 DHCP 不会分配**的一段 IP，否则会出现 IP 冲突。

## 验证

```bash
kubectl apply -f metallb-test.yml
```

```bash
kubectl -n lab get svc whoami-lb
```

`EXTERNAL-IP` 应为 `192.168.2.220`，然后：

```bash
curl http://192.168.2.220
```

## 排障

| 现象 | 原因与处理 |
| --- | --- |
| `EXTERNAL-IP` 一直 `<pending>` | 没有 `IPAddressPool` 或 `L2Advertisement`；`kubectl -n metallb-system logs deploy/controller` 查看原因 |
| 拿到 IP 但访问不通 | L2 模式需要客户端和节点在同一二层网络；检查 speaker 日志，确认节点网卡没有禁用 ARP |
| 使用 kube-proxy IPVS 模式 | 需开启 `strictARP: true`：`kubectl edit configmap -n kube-system kube-proxy` |

## 参考

- 安装：https://metallb.io/installation/
- 云环境兼容性：https://metallb.io/installation/clouds/
- 与 CNI 的兼容性：https://metallb.io/installation/network-addons/
- L2 高级配置：https://metallb.io/configuration/_advanced_l2_configuration/
- BGP 高级配置：https://metallb.io/configuration/_advanced_bgp_configuration/

## 本文清单文件

以下文件位于仓库的 [`labs/network/metallb/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/network/metallb)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/network/metallb
```

### metallb-native.yaml

上游官方清单的快照（2131 行），不在此展开：[查看源文件](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/network/metallb/metallb-native.yaml)

::: details metallb-test.yml

````yaml [metallb-test.yml]
---
apiVersion: v1
kind: Namespace
metadata:
  name: lab  # 测试用命名空间
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: whoami
  namespace: lab
spec:
  replicas: 2
  selector:
    matchLabels:
      app: whoami
  template:
    metadata:
      labels:
        app: whoami
    spec:
      containers:
        - name: whoami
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
  name: whoami-lb
  namespace: lab
  annotations:
    # 可选：从地址池里固定一个 IP（spec.loadBalancerIP 已弃用，改用注解）
    metallb.io/loadBalancerIPs: 192.168.2.220
spec:
  type: LoadBalancer  # LoadBalancer 类型让 MetalLB 分配外部 IP
  selector:
    app: whoami
  ports:
    - protocol: TCP
      port: 80          # Service 端口
      targetPort: 80    # Pod 端口
````

:::

::: details metallb.yml

````yaml [metallb.yml]
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: homelab-ip-pool
  namespace: metallb-system
spec:
  addresses:
  - 192.168.2.210-192.168.2.250  # 分配给 LoadBalancer 的外部 IP

---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: l2-advertisement
  namespace: metallb-system
spec:
  ipAddressPools:
  - homelab-ip-pool
````

:::
