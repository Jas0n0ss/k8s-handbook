# Kubernetes 网络指南

本指南涵盖 Kubernetes 网络方案、官方文档、安装步骤、使用场景以及快速部署 YAML 示例。

## Kubernetes 网络基础模型

| 层次 | 解决的问题 | 本仓库对应 |
| --- | --- | --- |
| Pod 网络（CNI） | Pod 之间互通、NetworkPolicy | 本文第 1–5 节 |
| Service 网络 | ClusterIP / NodePort / LoadBalancer | [MetalLB](/platform/metallb) |
| 入口（Ingress / Gateway API） | HTTP/HTTPS 外部入口 | [Traefik](/platform/traefik)、[Gateway API](/tech/gateway-api-lab) |
| Service Mesh | 应用层治理、mTLS、可观测性 | 本文第 6 节 |

## CNI 选型速查

| CNI | NetworkPolicy | 数据面 | 适合 | 状态 |
| --- | --- | --- | --- | --- |
| Flannel | 不支持（需搭配其他组件） | VXLAN overlay | 学习、小集群、k3s 默认 | 维护中 |
| Calico | 支持，另有更强的 Calico 策略 | BGP / VXLAN / eBPF | 需要网络策略的通用生产集群 | 维护中 |
| Cilium | 支持，另有 L7 策略 | eBPF | 高性能、可观测性（Hubble）、替代 kube-proxy | 维护中 |
| Kube-router | 支持 | BGP 路由 + IPVS | 想要一个组件同时做路由、策略、Service 代理 | 维护中 |
| Weave Net | 支持 | overlay | — | **已停止维护**，仓库已归档，新集群不要再用 |

---

## 1. Flannel

> Pod 之间通过 Flannel 提供的 Overlay 网络直接通信。Flannel 只负责连通，不实现 NetworkPolicy。

```mermaid
%% title: 默认网络：Pod 之间全通
flowchart LR
  a("<b>Pod A</b>"):::frontend
  b("<b>Pod B</b>"):::frontend
  c("<b>Pod C</b>"):::frontend
  a --> b
  b --> c
```

- 官方文档: https://github.com/flannel-io/flannel
- 使用场景: 轻量级集群，简单网络通信，适合学习和小型环境
- 快速安装（要求集群 Pod CIDR 为 `10.244.0.0/16`，或修改 manifest 中的 `net-conf.json`）:

```bash
kubectl apply -f https://github.com/flannel-io/flannel/releases/latest/download/kube-flannel.yml
```

## 2. Calico

```mermaid
%% title: NetworkPolicy：只放行指定来源
flowchart LR
  subgraph L_net["Cluster Network"]
    fe("<b>frontend Pod</b>"):::frontend
    be("<b>backend Pod</b>"):::backend
    db[("<b>Database Pod</b>")]:::database
  end
  subgraph L_deny["被拒绝"]
    r("<b>rogue Pod</b>"):::external
  end
  class L_deny exceptionLane
  fe -- "允许" --> be
  be --> db
  r -- "拒绝" --> be
  linkStyle 2 stroke:#e11d48,color:#e11d48
```

> Calico 可以阻止不符合策略的 Pod 访问后端。

- 官方文档: https://docs.tigera.io/calico/latest/about/
- 使用场景: 网络策略、企业级安全隔离、BGP 直连物理网络
- 快速安装（官方推荐的 Operator 方式，版本以发布页为准）:

```bash
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/tigera-operator.yaml
```

```bash
kubectl create -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/custom-resources.yaml
```

`custom-resources.yaml` 中的默认 Pod CIDR 为 `192.168.0.0/16`，如果与你的节点网段（本仓库为 `192.168.2.0/24`）冲突，先下载修改再 apply。

- 标准 NetworkPolicy 示例（任何支持策略的 CNI 都能用，只允许 frontend 访问 backend 的 80 端口）:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: backend-allow-frontend
  namespace: default
spec:
  podSelector:
    matchLabels:
      app: backend
  policyTypes:
    - Ingress
  ingress:
    - from:
        - podSelector:
            matchLabels:
              app: frontend
      ports:
        - protocol: TCP
          port: 80
```

- Calico 扩展策略示例（`projectcalico.org/v3`，需要 calicoctl 或 Calico API Server）:

```yaml
apiVersion: projectcalico.org/v3
kind: NetworkPolicy
metadata:
  name: allow-nginx
  namespace: default
spec:
  selector: app == 'nginx'
  ingress:
    - action: Allow
      protocol: TCP
      destination:
        ports: [80]
```

## 3. Cilium

> Cilium 用 eBPF 在内核里完成转发和策略，不需要 Sidecar；L7 策略由每个节点上共享的 Envoy 处理。

```mermaid
%% title: Cilium：eBPF 数据面
flowchart LR
  subgraph L_node["节点（eBPF 数据面）"]
    fe("<b>frontend Pod</b>"):::frontend
    be("<b>backend Pod</b>"):::backend
    db[("<b>Database Pod</b>")]:::database
  end
  subgraph L_obs["可观测性"]
    h("<b>Hubble</b><br/>流量可视化"):::messagebus
  end
  fe -- "eBPF 转发 + 策略" --> be
  be --> db
  be -. "流日志" .-> h
```

- 官方文档: https://docs.cilium.io/
- 使用场景: 高性能网络、替代 kube-proxy、L3–L7 安全策略、Hubble 流量观测
- 快速安装（替换 kube-proxy 时需指定 API Server 地址）:

```bash
helm repo add cilium https://helm.cilium.io/ && helm repo update
```

```bash
helm install cilium cilium/cilium -n kube-system --set kubeProxyReplacement=true --set k8sServiceHost=<API_SERVER_IP> --set k8sServicePort=6443
```

`kubeProxyReplacement=strict` 是旧写法，Cilium 1.14 起改为 `true`。

- 网络策略示例:

```yaml
apiVersion: cilium.io/v2
kind: CiliumNetworkPolicy
metadata:
  name: allow-http
spec:
  endpointSelector:
    matchLabels:
      app: web
  ingress:
    - fromEndpoints:
        - matchLabels:
            role: frontend
      toPorts:
        - ports:
            - port: "80"
              protocol: TCP
```

## 4. Weave Net（已停止维护）

Weaveworks 公司已于 2024 年关闭，Weave Net 仓库已归档，不再有安全更新。存量集群建议迁移到 Calico 或 Cilium，新集群不要再选用。

- 归档仓库: https://github.com/weaveworks/weave

## 5. Kube-router

> Kube-router 一个组件同时提供三件事：BGP 路由打通 Pod 网络、基于 iptables/ipset 的 NetworkPolicy、基于 IPVS 的 Service 代理（可替代 kube-proxy）。

```mermaid
%% title: Calico：BGP 路由 + Service
flowchart LR
  subgraph L_net["Cluster Network"]
    fe("<b>frontend Pod</b>"):::frontend
    svc("<b>Service</b><br/>IPVS 代理"):::messagebus
    be("<b>backend Pod</b>"):::backend
    db[("<b>Database Pod</b>")]:::database
  end
  subgraph L_route["节点路由"]
    bgp("<b>BGP</b><br/>节点间 Pod 网段<br/>互通"):::cloud
  end
  fe --> svc
  svc --> be
  be --> db
  bgp -.-> svc
```

- 官方文档: https://www.kube-router.io/
- 使用场景: 不想要 overlay、希望 Pod 网段直接通过 BGP 路由，同时需要网络策略
- 快速安装（kubeadm 集群，仅 Pod 网络 + 策略）:

```bash
kubectl apply -f https://raw.githubusercontent.com/cloudnativelabs/kube-router/master/daemonset/kubeadm-kuberouter.yaml
```

要连 Service 代理一起替换 kube-proxy，使用 `kubeadm-kuberouter-all-features.yaml`，并按官方文档清理 kube-proxy 的规则。

## 6. Istio — Service Mesh

> Istio 通过 Ingress Gateway 和代理控制流量。经典模式每个 Pod 注入 Sidecar；Ambient 模式改为节点级 ztunnel，无需 Sidecar。

```mermaid
%% title: Istio Sidecar 模式
flowchart LR
  ig("<b>Ingress<br/>Gateway</b>"):::security
  fe("<b>frontend Pod</b>"):::frontend
  e1("<b>Sidecar Proxy</b>"):::messagebus
  be("<b>backend Pod</b>"):::backend
  e2("<b>Sidecar Proxy</b>"):::messagebus
  db[("<b>Database Pod</b>")]:::database
  ig --> fe
  fe --> e1
  e1 -- "mTLS" --> be
  be --> e2
  e2 -- "mTLS" --> db
```

- 官方文档: https://istio.io/
- 使用场景: 微服务流量管理、mTLS、可观测性、服务治理
- 快速安装:

```bash
istioctl install --set profile=demo -y
```

- 入口推荐直接使用 Gateway API（Istio 原生支持），见 [gateway-api](/tech/gateway-api-lab)。仍使用 Istio 自有 API 时，`networking.istio.io/v1` 已 GA:

```yaml
apiVersion: networking.istio.io/v1
kind: Gateway
metadata:
  name: istio-demo-gateway
spec:
  selector:
    istio: ingressgateway
  servers:
    - port:
        number: 80
        name: http
        protocol: HTTP
      hosts:
        - "*"
```

## 7. 入口：Ingress 与 Gateway API

> 外部客户端通过入口控制器访问后端 Pod 服务。

```mermaid
%% title: Ingress / Gateway 七层入口
flowchart LR
  u("<b>外部客户端</b>"):::external
  i("<b>Traefik /<br/>Gateway</b>"):::frontend
  s("<b>ClusterIP<br/>Service</b>"):::messagebus
  p("<b>后端 Pod</b>"):::backend
  u -- "HTTP" --> i
  i -- "Host / Path" --> s
  s --> p
```

| 方案 | 状态 | 本仓库 |
| --- | --- | --- |
| Traefik（IngressRoute / Ingress） | 维护中，本仓库默认入口 | [traefik](/platform/traefik) |
| Gateway API | Kubernetes 官方的下一代入口标准 | [gateway-api](/tech/gateway-api-lab) |
| ingress-nginx | **已退役**（2026 年 3 月起不再发布任何更新） | [ingress-nginx](/platform/ingress-nginx-migration) |

- 标准 Ingress 示例（`ingressClassName` 要与控制器一致；本仓库的 Traefik 默认只开启 CRD provider，使用 Ingress 需开启 `providers.kubernetesIngress`）:

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: example-ingress
spec:
  ingressClassName: traefik
  rules:
    - host: example.k8s.io
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: my-service
                port:
                  number: 80
```

## 8. MetalLB

> 外部客户端通过 MetalLB 分配的 LoadBalancer IP 访问集群内服务。

```mermaid
%% title: LoadBalancer 四层入口
flowchart LR
  u("<b>外部客户端</b>"):::external
  lb("<b>MetalLB IP</b>"):::cloud
  s("<b>LoadBalancer<br/>Service</b>"):::messagebus
  p("<b>后端 Pod</b>"):::backend
  u -- "TCP" --> lb
  lb --> s
  s --> p
```

- 官方文档: https://metallb.io/
- 使用场景: 为裸金属 Kubernetes 提供 LoadBalancer 类型服务，支持 L2 或 BGP
- 本仓库完整示例: [metallb](/platform/metallb)
- 快速安装 L2 模式:

```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml
```

```bash
kubectl apply -f metallb/metallb.yml
```

- 地址池配置（v0.13 起使用 CRD，旧的 `config` ConfigMap 写法已不再支持）:

```yaml
apiVersion: metallb.io/v1beta1
kind: IPAddressPool
metadata:
  name: homelab-ip-pool
  namespace: metallb-system
spec:
  addresses:
    - 192.168.2.210-192.168.2.250
---
apiVersion: metallb.io/v1beta1
kind: L2Advertisement
metadata:
  name: l2-advertisement
  namespace: metallb-system
spec:
  ipAddressPools:
    - homelab-ip-pool
```

- Service 示例（固定 IP 用注解，`spec.loadBalancerIP` 已在 Kubernetes 中弃用）:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: metallb-demo
  annotations:
    metallb.io/loadBalancerIPs: 192.168.2.220
spec:
  type: LoadBalancer
  selector:
    app: my-app
  ports:
    - protocol: TCP
      port: 80
      targetPort: 80
```
