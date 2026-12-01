---
level: "L3 · 平台"
difficulty: "进阶"
duration: "75 分钟"
prereq: "Service、CNI 与 DNS"
---

# 负载均衡与 Ingress 流量入口

> 云上点一下就能拿到的 LoadBalancer，在裸金属集群里默认永远是 Pending。本章先补齐四层：用 MetalLB 分配并通告 VIP；再补齐七层：用 Traefik 做域名与路径路由，最后把一条流量按权重和请求头切给新版本。

## 你将学到

- 南北向流量路径、MetalLB 分配与通告模型，以及 `IPAddressPool`、`L2Advertisement`、`BGPPeer` 的用法。
- 用 header、header-value、header-pattern、weight、cookie 五种方式做金丝雀发布。

## 为什么需要它

`ClusterIP` 只在集群内可达，`NodePort` 把服务暴露在 30000–32767 的高端口，既不好记也没法做健康检查。`type: LoadBalancer` 本是标准答案，但 Kubernetes 自己并不实现负载均衡器，它把这件事委托给云厂商的 cloud-controller-manager。裸金属集群没有这个组件，`EXTERNAL-IP` 就一直是 `<pending>`。

MetalLB 与 OpenELB 监听 `LoadBalancer` Service，从地址池分配 IP，再通过 ARP/NDP 或 BGP 通告出去。VIP 解决四层可达性，按域名、路径分流和 TLS 终止交给 Ingress Controller；两者串起来才是完整入口。

| 方案 | 工作层次 | 额外依赖 | 典型问题 |
| --- | --- | --- | --- |
| NodePort | L4，每节点同一端口 | 无 | 端口不可控，源 IP 易丢失 |
| MetalLB L2 | L4，VIP 漂移 | 与节点同网段的地址 | 单节点承载全部流量 |
| MetalLB BGP | L4，ECMP 多节点 | 支持 BGP 的交换机 | 需要网络团队配合 |
| ingress-nginx | L7，域名/路径/TLS | 一个 LoadBalancer 或 NodePort | 配置错误表现为 404/503 |

```mermaid
%% title: 裸金属 LoadBalancer 的请求路径
flowchart LR
  subgraph L_ext["集群外"]
    c("<b>客户端</b>"):::external
    dns("<b>DNS</b><br/>*.home.arpa"):::security
    vip("<b>MetalLB VIP</b><br/>192.168.2.210"):::messagebus
  end
  subgraph L_node["节点"]
    n("<b>持有 VIP 的节点</b><br/>L2 ARP / BGP<br/>ECMP"):::cloud
    kp("<b>kube-proxy /<br/>eBPF</b>"):::backend
  end
  subgraph L_pod["Pod"]
    tr("<b>Traefik Pod</b>"):::frontend
    app("<b>业务 Pod</b>"):::backend
  end
  c --> dns
  dns -- "解析" --> vip
  vip --> n
  n --> kp
  kp -- "Service" --> tr
  tr -- "Host 路由" --> app
```

> 图：南北向流量在四层与七层各经过一次转发，MetalLB 把包送到节点，Ingress 选后端。

## 核心概念

### MetalLB 的两段式实现

MetalLB 把问题拆成「分配」和「通告」。分配由 `IPAddressPool` 描述地址范围，`autoAssign: true` 允许控制器自动取地址；通告由 `L2Advertisement` 或 `BGPAdvertisement` 描述，决定地址如何被外部看见。只建池不建通告，Service 能拿到 IP，但外部访问不通。

L2 模式通过 ARP/NDP 宣告 VIP，同一时刻只有一个节点响应，流量全落到该节点，再由 kube-proxy 转发。它零网络改造，但没有真正的负载分担，节点故障要靠成员选举重新宣告，切换期间会丢包。`interfaces` 限定从哪块网卡发包，多网卡机器必须写对。

BGP 模式把 VIP 以 /32 路由通告给上游交换机，多节点同时宣告形成 ECMP，流量真正分散。代价是需要交换机配合与 ASN 规划：`BGPPeer` 定义邻居与 `myASN`/`peerASN`，`BGPAdvertisement` 定义哪些池参与通告。

::: warning ipvs 模式必须开 StrictARP

kube-proxy 使用 ipvs 时，VIP 由 ipvs 接管，节点不会替 VIP 回答 ARP，MetalLB 的 L2 宣告就失效。仓库的做法是改 kube-proxy 的 ConfigMap，把 `ipvs.strictARP` 从 `false` 改成 `true`，再重启 kube-proxy。iptables 模式不需要这一步。
:::

### OpenELB 的定位

OpenELB 来自 KubeSphere 生态，能力与 MetalLB 高度重叠：`Eip` 资源描述地址池，支持 `bgp`、`layer2`、`vip` 三种协议，默认 BGP。仓库示例用 `eip.openelb.kubesphere.io/is-default-eip: "true"` 把某个 Eip 设为默认池，并用 `interface` 指定 L2 模式的网卡。

如果 webhook 因版本不匹配报 `failed calling webhook`，README 的做法是删掉 `openelb-admission` 的两个 WebhookConfiguration；这只是绕开校验，生产应优先修 CA bundle 与 Service 端口。

### ingress-nginx 与 Ingress v1

::: warning ingress-nginx 已退役
Kubernetes 社区的 ingress-nginx 于 2025 年 11 月宣布退役，2026 年 3 月起不再发布任何版本和安全补丁。下文保留它的原理说明，因为大量存量集群仍在使用；本章实验改用 [Traefik](./traefik)，迁移方法见 [ingress-nginx 迁移指南](./ingress-nginx-migration)。
:::

ingress-nginx 由一个监听 80/443 的控制器 Deployment（通常以 `LoadBalancer` Service 暴露，正好接 MetalLB）和一组 admission webhook 组成。它默认只处理 `ingressClassName: nginx` 的对象；仓库 canary 清单里的 `kubernetes.io/ingress.class` 注解从 v1.18 起废弃，v1.31 上应改用 `ingressClassName`，照抄旧清单可能「创建成功却没有路由」。

Ingress v1 的后端结构也变了：`serviceName`/`servicePort` 被 `service.name`/`service.port.number` 取代，`pathType` 成为必填。`Prefix` 按路径段匹配，`Exact` 要求完全相等。TLS 通过 `spec.tls` 引用 `kubernetes.io/tls` 类型的 Secret，其中必须有 `tls.crt` 与 `tls.key`；实验里的 `demoapp-tls` 需提前创建，或交给 cert-manager 生成。

### 金丝雀发布的五种切流方式

下表是 ingress-nginx 的注解写法。同样的能力在 Traefik 中用 `TraefikService` 的权重和 `IngressRoute` 的 `Header()` 匹配实现（见实验三），在 Gateway API 中用 `backendRefs[].weight` 和 `matches.headers` 实现（见 [Gateway API 实战](../tech/gateway-api-lab)）。

创建一个与主 Ingress 同 host、同 path 的 canary Ingress，加 `nginx.ingress.kubernetes.io/canary: "true"`，再选一种切流条件。多个条件同时存在时，优先级从高到低是 header-value、header、cookie、weight。

| 注解 | 取值 | 行为 |
| --- | --- | --- |
| `canary-by-header` | 请求头名 | 值为 `always` 进灰度，`never` 进主版本 |
| `canary-by-header-value` | 精确值 | 请求头等于该值才进灰度 |
| `canary-by-header-pattern` | 正则 | 请求头匹配正则才进灰度 |
| `canary-by-weight` | 0–100 | 按权重随机分流，0 表示全量回滚 |
| `canary-by-cookie` | Cookie 名 | 值为 `always`/`never` 决定走向 |

一个 host 加一个 path 只能有一个 canary Ingress，多建不会叠加，行为未定义。灰度完成后应把主 Ingress 指向新 Service 再删掉 canary，而不是把权重长期挂在 100。

## 动手实验

**环境**：裸金属或虚拟机集群（kind 拿不到局域网 IP），节点在 `192.168.2.0/24`，且 `192.168.2.210-250` 未被 DHCP 占用；清单位于 [`labs/platform/loadbalancer/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/loadbalancer)。

```bash
cd k8s-handbook/labs/platform/loadbalancer
```

### 实验一：部署 MetalLB 并拿到 EXTERNAL-IP

**步骤 1 · 没有 MetalLB 时**

```bash
kubectl create deployment lbtest --image=ikubernetes/demoapp:v1.0 && kubectl expose deployment lbtest --type=LoadBalancer --port=80
```

```bash
kubectl get svc lbtest
```

```text
NAME     TYPE           CLUSTER-IP      EXTERNAL-IP   PORT(S)        AGE
lbtest   LoadBalancer   10.96.201.33    <pending>     80:31224/TCP   10s
```

`<pending>` 会一直持续：没有任何组件负责分配外部 IP。

**步骤 2 · kube-proxy 为 IPVS 模式时开启 strictARP**

```bash
kubectl -n kube-system get cm kube-proxy -o jsonpath='{.data.config\.conf}' | grep -E '^mode|strictARP'
```

```text
mode: ""
  strictARP: false
```

`mode` 为空或 `iptables`（kubeadm 默认）时不需要处理；为 `ipvs` 时执行：

```bash
kubectl get configmap kube-proxy -n kube-system -o yaml | sed -e "s/strictARP: false/strictARP: true/" | kubectl apply -f - -n kube-system && kubectl rollout restart ds/kube-proxy -n kube-system
```

**步骤 3 · 安装 MetalLB**

```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml
```

```bash
kubectl -n metallb-system wait --for=condition=Ready pod --all --timeout=180s
```

```text
pod/controller-7d8c9b6f5d-x2k8p condition met
pod/speaker-4xk2p condition met
pod/speaker-8wqzl condition met
pod/speaker-q4r7m condition met
pod/speaker-z6n2c condition met
```

`controller` 负责从地址池**分配** IP，每个节点上的 `speaker` 负责**通告**（L2 模式下回答 ARP）。

**步骤 4 · 创建地址池与 L2 通告**

```yaml [metallb-pool-l2.yaml]
# MetalLB 地址池与 L2 通告（地址段与手册的实验环境一致）
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: lab-pool
  namespace: metallb-system
spec:
  addresses:
    - 192.168.2.210-192.168.2.250
  autoAssign: true
  avoidBuggyIPs: true
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: lab-pool-l2
  namespace: metallb-system
spec:
  ipAddressPools:
    - lab-pool
  # 多网卡节点时取消注释并写上与 192.168.2.0/24 同网段的网卡名
  # interfaces:
  #   - eth0
```

```bash
kubectl apply -f metallb-pool-l2.yaml
```

```bash
kubectl get svc lbtest
```

```text
NAME     TYPE           CLUSTER-IP     EXTERNAL-IP     PORT(S)        AGE
lbtest   LoadBalancer   10.96.201.33   192.168.2.211   80:31224/TCP   2m
```

`<pending>` 立刻变成了池里的地址。从集群外（笔记本）访问：

```bash
curl -s http://192.168.2.211/
```

```text
iKubernetes demoapp v1.0 !! ClientIP: 192.168.2.22, ServerName: lbtest-6c9f7d8b5c-2xk9p, ServerIP: 10.244.2.40!
```

**步骤 5 · 看清 L2 模式由哪个节点应答**

```bash
kubectl get events --field-selector involvedObject.name=lbtest | grep nodeAssigned
```

```text
Normal   nodeAssigned   service/lbtest   announcing from node "worker-2" with protocol "layer2"
```

在笔记本上看 ARP 表，VIP 对应的 MAC 就是 worker-2 的网卡：

```bash
arp -n 192.168.2.211
```

```text
? (192.168.2.211) at 52:54:00:ab:cd:22 on en0 ifscope [ethernet]
```

L2 模式下所有流量先到 worker-2，再由 kube-proxy 转发到各 Pod——这是单点瓶颈，worker-2 宕机时 MetalLB 会在其他节点重新通告（几秒内恢复）。上面 `ClientIP` 是节点地址而非笔记本地址，因为默认 `externalTrafficPolicy: Cluster` 会做源地址转换。

```bash
kubectl delete deploy,svc lbtest
```

### 实验二：用 Helm 部署 Traefik 作为 Ingress Controller

```yaml [traefik-values.yaml]
# Traefik 作为 Ingress Controller：同时支持标准 Ingress 和 IngressRoute CRD
# helm upgrade --install traefik traefik/traefik -n traefik-system --create-namespace -f traefik-values.yaml
service:
  spec:
    type: LoadBalancer
  annotations:
    metallb.io/loadBalancerIPs: 192.168.2.210   # 从 MetalLB 地址池固定一个入口 IP
ingressClass:
  enabled: true
  isDefaultClass: true
  name: traefik
providers:
  kubernetesIngress:
    enabled: true
  kubernetesCRD:
    enabled: true
    allowCrossNamespace: true
accessLog:
  enabled: true
```

```bash
helm repo add traefik https://traefik.github.io/charts && helm repo update
```

```bash
helm upgrade --install traefik traefik/traefik -n traefik-system --create-namespace -f traefik-values.yaml
```

```bash
kubectl -n traefik-system get svc traefik && kubectl get ingressclass
```

```text
NAME      TYPE           CLUSTER-IP     EXTERNAL-IP     PORT(S)                      AGE
traefik   LoadBalancer   10.96.88.120   192.168.2.210   80:31080/TCP,443:31443/TCP   30s
NAME      CONTROLLER                      PARAMETERS   AGE
traefik   traefik.io/ingress-controller   <none>       30s
```

入口拿到了固定的 `192.168.2.210`（来自 Service 上的 `metallb.io/loadBalancerIPs` 注解）。这就是四层与七层的衔接：MetalLB 把包送到节点，Traefik 按域名和路径选后端。

部署两个版本的应用和一个普通 Ingress：

```bash
kubectl apply -f demoapp-versions.yaml -f demoapp-ingress.yaml && kubectl rollout status deploy/demoapp-v10 && kubectl rollout status deploy/demoapp-v11
```

```bash
curl -s -H 'Host: demoapp.home.arpa' http://192.168.2.210/
```

```text
iKubernetes demoapp v1.0 !! ClientIP: 10.244.1.70, ServerName: demoapp-v10-7c9d8b6f5d-q4r7m, ServerIP: 10.244.2.42!
```

不带 Host 头访问会得到 Traefik 的 `404 page not found`：Ingress 规则按域名匹配，没有匹配到任何规则。

### 实验三：按权重与 Header 灰度

**步骤 1 · 按权重：90% 到 v1.0，10% 到 v1.1**

```yaml [canary-weighted.yaml]
# 按权重灰度：90% 到 v1.0，10% 到 v1.1
apiVersion: traefik.io/v1alpha1
kind: TraefikService
metadata:
  name: demoapp-weighted
spec:
  weighted:
    services:
      - name: demoapp-v10
        port: 80
        weight: 90
      - name: demoapp-v11
        port: 80
        weight: 10
---
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: demoapp-canary
spec:
  entryPoints: [web]
  routes:
    - match: Host(`canary.home.arpa`)
      kind: Rule
      services:
        - name: demoapp-weighted
          kind: TraefikService
```

```bash
kubectl apply -f canary-weighted.yaml
```

```bash
for i in $(seq 1 100); do curl -s -H 'Host: canary.home.arpa' http://192.168.2.210/ | cut -d' ' -f3; done | sort | uniq -c
```

```text
     90 v1.0
     10 v1.1
```

Traefik 的加权轮询是确定性的，100 次请求正好 90:10。逐步放量只需修改权重并重新 apply：

```bash
kubectl patch traefikservice demoapp-weighted --type=json -p '[{"op":"replace","path":"/spec/weighted/services/0/weight","value":50},{"op":"replace","path":"/spec/weighted/services/1/weight","value":50}]'
```

**步骤 2 · 按请求头：内部测试人员先用新版本**

```yaml [canary-header.yaml]
# 按请求头灰度：带 X-Canary: always 的请求进 v1.1，其余进 v1.0
# 两条规则 Host 相同，Traefik 按规则长度决定优先级：带 Header 的规则更长，先匹配
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: demoapp-by-header
spec:
  entryPoints: [web]
  routes:
    - match: Host(`header.home.arpa`) && Header(`X-Canary`, `always`)
      kind: Rule
      services:
        - name: demoapp-v11
          port: 80
    - match: Host(`header.home.arpa`)
      kind: Rule
      services:
        - name: demoapp-v10
          port: 80
```

```bash
kubectl apply -f canary-header.yaml
```

```bash
curl -s -H 'Host: header.home.arpa' -H 'X-Canary: always' http://192.168.2.210/ | cut -d' ' -f3
```

```text
v1.1
```

```bash
curl -s -H 'Host: header.home.arpa' http://192.168.2.210/ | cut -d' ' -f3
```

```text
v1.0
```

在 Traefik Dashboard 或访问日志里能看到两条路由各自的命中情况：

```bash
kubectl -n traefik-system logs deploy/traefik --tail=3
```

**步骤 3 · 完成发布**

灰度验证通过后，把普通 Ingress 指向 v1.1，再删除灰度规则：

```bash
kubectl patch ingress demoapp --type=json -p '[{"op":"replace","path":"/spec/rules/0/http/paths/0/backend/service/name","value":"demoapp-v11"}]'
```

```bash
kubectl delete -f canary-weighted.yaml -f canary-header.yaml
```

### 清理

```bash
kubectl delete -f demoapp-ingress.yaml -f demoapp-versions.yaml
```

MetalLB 和 Traefik 是后续章节（Harbor、Rancher、Grafana 入口等）的基础，建议保留。

### 验证清单

- [ ] `EXTERNAL-IP` 是池中地址且集群外能 curl 通，`arp -n` 能看到对应节点 MAC。
- [ ] Traefik 的 Service 拿到固定的 `192.168.2.210`，`kubectl get ingressclass` 有 `traefik`。
- [ ] 权重 90:10 时 100 次请求约 10 次命中 v1.1；带 `X-Canary: always` 的请求 100% 命中 v1.1。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| `EXTERNAL-IP` 一直 `<pending>` | 没有可用地址池，或池未 `autoAssign` | 看 controller 日志；检查池容量与 `autoAssign` |
| BGP 会话建立不起来 | ASN 不匹配、179 被拦、邻居地址写错 | 看 MetalLB 的 FRR 日志；核对 `myASN`/`peerASN` |
| Ingress 返回 404 | 没有匹配的 host/path，或 class 不匹配 | `kubectl describe ingress`；确认控制器 `--ingress-class=nginx` |

## 进阶挑战

1. 把 L2 换成 BGP：用 `BGPPeer` 与 `BGPAdvertisement` 通告同一个池，在交换机侧确认看到等价路由。
2. 用 `canary-by-cookie` 让测试账号保持一整天的灰度会话，并验证 cookie 与 weight 同时存在时的优先级。

## 小结

- `type: LoadBalancer` 只是声明，裸金属上必须有控制器分配并通告地址，两者缺一不可。
- Ingress v1 的关键字段是 `ingressClassName`、`pathType` 和嵌套的 `service`，旧注解不再生效。
- canary 的优先级是 header-value > header > cookie > weight，一个 host/path 只保留一个 canary。

## 延伸阅读

- [MetalLB 官方文档](https://metallb.universe.tf/)
- [原仓库 MetalLB 与 ingress-canary-demo](https://github.com/iKubernetes/learning-k8s/tree/master/ingress-canary-demo)
- 证书怎么自动签发给 Ingress？继续读[证书管理与 cert-manager](cert-manager)。
