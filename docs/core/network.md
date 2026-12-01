---
level: "L2 · 核心"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Pod、工作负载"
---

# 服务与网络

> Pod 的 IP 是临时的，Service 才是稳定的访问入口。再往上，Ingress 负责七层路由，NetworkPolicy 负责「谁能访问谁」。这一章把三层网络讲清楚。

## 你将学到

- Kubernetes 的 Pod 网络模型与 CNI 的职责
- ClusterIP、NodePort、LoadBalancer、ExternalName、Headless 的差异
- Service、Endpoints、EndpointSlice 的关系
- CoreDNS 的解析规则与常见 DNS 问题
- Ingress 的路由与 TLS
- NetworkPolicy 的默认拒绝与精确放行

## Pod 网络模型

Kubernetes 对网络有三条基本要求：

1. 每个 Pod 有独立 IP；
2. 所有 Pod 之间可以直接通信，不需要 NAT；
3. 节点上的进程可以直接访问所有 Pod。

这套「扁平网络」由 CNI 插件实现。CNI 负责：

- 给 Pod 分配 IP；
- 配置 veth、路由、网桥；
- 实现跨节点通信（VXLAN / IPIP / BGP / 原生路由）；
- 部分 CNI 还实现 NetworkPolicy。

```mermaid
%% title: 跨节点 Pod 通信
flowchart LR
  subgraph L_n1["Node 1"]
    pa("<b>Pod A</b><br/>10.244.1.10"):::frontend
    v1("<b>veth</b>"):::backend
    b1("<b>cni0 / 路由</b>"):::cloud
  end
  subgraph L_n2["Node 2"]
    b2("<b>cni0 / 路由</b>"):::cloud
    v2("<b>veth</b>"):::backend
    pb("<b>Pod B</b><br/>10.244.2.20"):::frontend
  end
  pa --> v1
  v1 --> b1
  b1 == "VXLAN / BGP / 路由" ==> b2
  b2 --> v2
  v2 --> pb
```

> 图：跨节点 Pod 通信由 CNI 负责；具体封装或路由方式取决于插件配置。

## Service

### 为什么需要 Service

Pod 会被重建，IP 会变化。Service 提供：

- 稳定的 ClusterIP 和 DNS 名称；
- 基于标签选择器自动维护后端；
- 负载均衡（iptables / IPVS / eBPF）。

```yaml [service-clusterip.yaml]
apiVersion: v1
kind: Service
metadata:
  name: demoapp-svc
spec:
  type: ClusterIP
  selector:
    app: demoapp
  ports:
    - name: http
      protocol: TCP
      port: 80
      targetPort: http
```

| 字段 | 含义 |
| --- | --- |
| `port` | Service 暴露的端口 |
| `targetPort` | 后端 Pod 的端口（可以是名字） |
| `selector` | 选中哪些 Pod |
| `type` | ClusterIP / NodePort / LoadBalancer / ExternalName |

### 四种类型

| 类型 | 访问范围 | 实现 | 适用 |
| --- | --- | --- | --- |
| ClusterIP | 集群内 | 虚拟 IP + kube-proxy | 内部服务 |
| NodePort | 集群外（节点 IP + 端口） | 每个节点开一个端口 | 实验、临时暴露 |
| LoadBalancer | 集群外 | 云 LB 或 MetalLB | 生产入口 |
| ExternalName | 集群内 | CNAME 到外部域名 | 访问外部服务 |

```yaml [service-nodeport.yaml]
apiVersion: v1
kind: Service
metadata:
  name: demoapp-nodeport
spec:
  type: NodePort
  selector:
    app: demoapp
  ports:
    - port: 80
      targetPort: 80
      nodePort: 30080
```

```yaml [service-externalname.yaml]
apiVersion: v1
kind: Service
metadata:
  name: external-db
spec:
  type: ExternalName
  externalName: db.example.com
```

### Headless Service

`clusterIP: None` 不为 Service 分配虚拟 IP，DNS 直接返回所有 Pod IP。StatefulSet 依赖它提供稳定身份。

```yaml [service-headless.yaml]
apiVersion: v1
kind: Service
metadata:
  name: demoapp-headless
spec:
  clusterIP: None
  selector:
    app: demoapp
  ports:
    - port: 80
      targetPort: 80
```

```bash
kubectl run -it --rm dns --image=busybox:1.36 --restart=Never -- \
  nslookup demoapp-headless
```

预期返回多个 Pod IP，而不是一个 ClusterIP。

### Endpoints 与 EndpointSlice

Service 通过 selector 找到 Pod，把就绪的 Pod IP 写入 EndpointSlice。kube-proxy 根据 EndpointSlice 编程转发规则。

```bash
kubectl get endpoints demoapp-svc
kubectl get endpointslice -l kubernetes.io/service-name=demoapp-svc
```

如果 Endpoints 为空：

- selector 不匹配；
- Pod 没有 Ready（readiness 失败）；
- Pod 在别的 namespace。

### kube-proxy 模式

| 模式 | 原理 | 特点 |
| --- | --- | --- |
| iptables | 规则匹配 + DNAT | 成熟，规则多时性能下降 |
| IPVS | 内核四层负载均衡 | 大规模性能好，需要 ipvs 模块 |
| eBPF | Cilium 替换 kube-proxy | 性能与可观测性强，复杂度高 |

## DNS

CoreDNS 为 Service 提供 DNS：

| 名称 | 解析结果 |
| --- | --- |
| `demoapp-svc` | 同 namespace 的 ClusterIP |
| `demoapp-svc.demo` | 指定 namespace |
| `demoapp-svc.demo.svc` | 加上 svc |
| `demoapp-svc.demo.svc.cluster.local` | FQDN |
| `demoapp-headless` | 所有 Pod IP（Headless） |
| `demoapp-0.demoapp-headless.demo.svc.cluster.local` | StatefulSet 单 Pod |

Pod 的 `/etc/resolv.conf`：

```console
nameserver 10.96.0.10
search demo.svc.cluster.local svc.cluster.local cluster.local
options ndots:5
```

`ndots:5` 意味着「名字里少于 5 个点就优先尝试 search 域」，这也是跨 namespace 访问时偶尔多一次查询的原因。

测试：

```bash
kubectl run -it --rm dns --image=busybox:1.36 --restart=Never -- sh
# 容器内
nslookup kubernetes.default
nslookup demoapp-svc.demo
cat /etc/resolv.conf
```

## Ingress

Service 是四层（TCP/UDP），Ingress 是七层（HTTP/HTTPS），提供基于域名和路径的路由。

```yaml [ingress.yaml]
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: demoapp
spec:
  ingressClassName: traefik
  tls:
    - hosts:
        - demo.home.arpa
      secretName: demo-tls
  rules:
    - host: demo.home.arpa
      http:
        paths:
          - path: /api
            pathType: Prefix
            backend:
              service:
                name: api-svc
                port:
                  number: 80
          - path: /
            pathType: Prefix
            backend:
              service:
                name: web-svc
                port:
                  number: 80
```

| pathType | 行为 |
| --- | --- |
| `Exact` | 精确匹配 |
| `Prefix` | 按路径段前缀匹配 |
| `ImplementationSpecific` | 由 Ingress Controller 决定 |

Ingress 本身只是规则，真正生效需要 Ingress Controller（如 [Traefik](../platform/traefik)；ingress-nginx 已退役）。没有 Controller 时，Ingress 对象不会产生任何流量。

## NetworkPolicy

默认情况下，Pod 之间全部互通。NetworkPolicy 用来实现「默认拒绝 + 按需放行」。

```yaml [deny-all.yaml]
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: default-deny
  namespace: demo
spec:
  podSelector: {}
  policyTypes:
    - Ingress
    - Egress
```

这条策略选中 namespace 内所有 Pod，拒绝所有入站和出站流量。然后按需放行：

```yaml [allow-web.yaml]
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-web
  namespace: demo
spec:
  podSelector:
    matchLabels:
      app: demoapp
  policyTypes:
    - Ingress
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: traefik-system
        - podSelector:
            matchLabels:
              app: frontend
      ports:
        - protocol: TCP
          port: 80
```

::: warning NetworkPolicy 需要 CNI 支持

Flannel 默认不支持 NetworkPolicy；Calico、Cilium 支持。写了策略但没有生效，先确认 CNI 是否实现了 `networking.k8s.io/v1` 的 NetworkPolicy。
:::

NetworkPolicy 是「允许列表」的叠加：一旦某个 Pod 被至少一条策略选中，未被允许的流量默认拒绝。

## 动手实验

**环境**：CNI 必须支持 NetworkPolicy（Calico 或 Cilium；Flannel 不支持，实验四会「看起来不生效」）。清单位于 [`labs/core/network/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/core/network)。

```bash
cd k8s-handbook/labs/core/network
```

```bash
kubectl create namespace demo
```

```bash
kubectl apply -f backend.yaml -f clients.yaml
```

```bash
kubectl -n demo wait --for=condition=Ready pod --all --timeout=120s && kubectl -n demo get pods -o wide
```

```text
NAME                       READY   STATUS    RESTARTS   AGE   IP            NODE
demoapp-6c9f7d8b5c-2xk9p   1/1     Running   0          20s   10.244.1.44   worker-1
demoapp-6c9f7d8b5c-9m4qz   1/1     Running   0          20s   10.244.2.38   worker-2
frontend                   1/1     Running   0          20s   10.244.3.21   worker-3
other                      1/1     Running   0          20s   10.244.1.45   worker-1
```

### 实验一：四种 Service

**ClusterIP**：集群内的虚拟 IP。

```bash
kubectl apply -n demo -f service-clusterip.yaml
```

```bash
kubectl -n demo get svc demoapp-svc && kubectl -n demo get endpointslice -l kubernetes.io/service-name=demoapp-svc
```

```text
NAME          TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)   AGE
demoapp-svc   ClusterIP   10.96.45.120   <none>        80/TCP    5s
NAME                ADDRESSTYPE   PORTS   ENDPOINTS                 AGE
demoapp-svc-k2x8p   IPv4          80      10.244.1.44,10.244.2.38   5s
```

`targetPort: http` 引用的是容器端口的**名字**，所以 EndpointSlice 中的端口解析成了 80。

```bash
kubectl -n demo exec frontend -- sh -c 'for i in 1 2 3 4; do curl -s demoapp-svc | cut -d, -f2; done'
```

```text
 ServerName: demoapp-6c9f7d8b5c-2xk9p
 ServerName: demoapp-6c9f7d8b5c-9m4qz
 ServerName: demoapp-6c9f7d8b5c-9m4qz
 ServerName: demoapp-6c9f7d8b5c-2xk9p
```

DNS 名称的几种写法都能解析：

```bash
kubectl -n demo exec frontend -- sh -c 'cat /etc/resolv.conf; nslookup demoapp-svc.demo.svc.cluster.local | tail -2'
```

```text
search demo.svc.cluster.local svc.cluster.local cluster.local
nameserver 10.96.0.10
options ndots:5
Name:	demoapp-svc.demo.svc.cluster.local
Address: 10.96.45.120
```

`search` 列表解释了为什么同命名空间写 `demoapp-svc`、跨命名空间写 `demoapp-svc.demo` 都能解析。

**Headless**：不分配 IP，DNS 直接返回 Pod IP。

```bash
kubectl apply -n demo -f service-headless.yaml && kubectl -n demo exec frontend -- nslookup demoapp-headless | tail -4
```

```text
Name:	demoapp-headless.demo.svc.cluster.local
Address: 10.244.1.44
Name:	demoapp-headless.demo.svc.cluster.local
Address: 10.244.2.38
```

**NodePort**：每个节点的同一端口都能访问。

```bash
kubectl apply -n demo -f service-nodeport.yaml && kubectl -n demo get svc demoapp-nodeport
```

```text
NAME               TYPE       CLUSTER-IP     EXTERNAL-IP   PORT(S)        AGE
demoapp-nodeport   NodePort   10.96.12.200   <none>        80:30080/TCP   5s
```

从集群外（你的笔记本）访问任意节点：

```bash
curl -s http://192.168.2.21:30080/ && curl -s http://192.168.2.23:30080/
```

worker-3 上并没有 demoapp 的 Pod，访问依然成功——kube-proxy 把流量转发到了其他节点上的 Pod（并做了源地址转换，所以 `ClientIP` 是节点地址而不是你的笔记本）。

**ExternalName**：只是一个 DNS CNAME，不做任何转发。

```bash
kubectl apply -n demo -f service-externalname.yaml && kubectl -n demo exec frontend -- nslookup external-db | head -6
```

```text
Server:		10.96.0.10
Address:	10.96.0.10:53

external-db.demo.svc.cluster.local	canonical name = db.example.com
```

适合把集群外的数据库包装成集群内的名字，以后迁入集群时只改 Service，不改应用配置。

### 实验二：EndpointSlice 跟随 Pod 变化

一个终端观察：

```bash
kubectl -n demo get endpointslice -l kubernetes.io/service-name=demoapp-svc -w
```

另一个终端删掉一个后端 Pod：

```bash
kubectl -n demo delete pod -l app=demoapp --wait=false --field-selector=status.podIP=$(kubectl -n demo get pod -l app=demoapp -o jsonpath='{.items[0].status.podIP}')
```

```text
NAME                ADDRESSTYPE   PORTS   ENDPOINTS                 AGE
demoapp-svc-k2x8p   IPv4          80      10.244.1.44,10.244.2.38   3m
demoapp-svc-k2x8p   IPv4          80      10.244.2.38               3m
demoapp-svc-k2x8p   IPv4          80      10.244.2.38,10.244.3.22   3m
```

被删的 Pod 进入 `Terminating` 时立刻被摘掉，新 Pod 就绪后加入。Service 的 IP 自始至终没有变。

### 实验三：NetworkPolicy 从默认拒绝到精确放行

**步骤 1 · 基线：所有人都能访问**

```bash
for c in frontend other; do echo -n "$c: "; kubectl -n demo exec $c -- curl -s -m 3 -o /dev/null -w '%{http_code}\n' demoapp-svc || echo blocked; done
```

```text
frontend: 200
other: 200
```

**步骤 2 · 默认拒绝（入站和出站）**

```bash
kubectl apply -f deny-all.yaml
```

```bash
for c in frontend other; do echo -n "$c: "; kubectl -n demo exec $c -- curl -s -m 3 -o /dev/null -w '%{http_code}\n' demoapp-svc || echo blocked; done
```

```text
frontend: 000
blocked
other: 000
blocked
```

连 DNS 都被拦住了（出站到 CoreDNS 也属于 Egress），curl 甚至解析不出 `demoapp-svc`：

```bash
kubectl -n demo exec frontend -- nslookup -timeout=2 demoapp-svc
```

```text
;; connection timed out; no servers could be reached
```

**步骤 3 · 放行 DNS**

```bash
kubectl apply -f allow-dns.yaml
```

```bash
kubectl -n demo exec frontend -- nslookup demoapp-svc | tail -1
```

```text
Address: 10.96.45.120
```

能解析了，但仍然访问不了 demoapp：出站和入站两个方向都还关着。

**步骤 4 · 放行 frontend → demoapp**

一次通信要两边都同意：frontend 的**出站**和 demoapp 的**入站**。

```bash
kubectl apply -f allow-frontend-egress.yaml -f allow-web.yaml
```

```bash
for c in frontend other; do echo -n "$c: "; kubectl -n demo exec $c -- curl -s -m 3 -o /dev/null -w '%{http_code}\n' demoapp-svc || echo blocked; done
```

```text
frontend: 200
other: 000
blocked
```

只有 `frontend` 能访问。`allow-web.yaml` 还放行了来自 `traefik-system` 命名空间的流量，入口控制器装好后外部流量同样能进来。

```bash
kubectl -n demo get networkpolicy
```

```text
NAME                    POD-SELECTOR   AGE
allow-dns               <none>         2m
allow-frontend-egress   app=frontend   1m
allow-web               app=demoapp    1m
default-deny            <none>         3m
```

NetworkPolicy 是**叠加放行**的：没有「拒绝」规则，`default-deny` 只是选中所有 Pod 但不放行任何流量；后面每条策略都是在它之上打开一个口子。

### 清理

```bash
kubectl delete namespace demo
```

## 排错表

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Service 访问超时 | 没有 Endpoints / 网络策略 / CNI 异常 | `get endpoints`、`describe svc` |
| `curl` 返回 503 | 后端未 Ready | `get pods`、readiness 探针 |
| DNS 解析失败 | CoreDNS 异常 / 网络策略阻断 | `kubectl get pods -n kube-system` |
| 跨 namespace 解析失败 | 用了短名 | 用 `svc.ns` 或 FQDN |
| NodePort 访问不通 | 防火墙 / `externalTrafficPolicy` | 检查节点端口与安全组 |
| Ingress 404 | host/path 不匹配 | `curl -H 'Host: ...'`，检查 pathType |
| Ingress 502 | 后端端口错 / 未 Ready | `get endpoints`，检查 targetPort |
| NetworkPolicy 不生效 | CNI 不支持 | 换 Calico/Cilium |
| 源 IP 丢失 | SNAT / `externalTrafficPolicy: Cluster` | 改 `Local` 或用 X-Forwarded-For |

## 进阶挑战

1. 用 `externalTrafficPolicy: Local` 部署 NodePort，观察源 IP 变化。
2. 给 StatefulSet 配置 Headless Service，验证 `pod-0.svc` 的 DNS。
3. 写一条只允许 `frontend` 访问 `api` 的 NetworkPolicy，并用 `kubectl exec` 验证。
4. 用 `kubectl get endpointslice -o yaml` 观察 `endpoints` 与 `ports` 结构。
5. 把 CoreDNS 的 ConfigMap 改错，观察集群 DNS 故障，再恢复。

## 小结

- Pod 网络由 CNI 实现，Service 提供稳定入口，Ingress 提供七层路由。
- Service 的 selector 与 Pod 标签不匹配，Endpoints 就为空。
- DNS 名称有固定格式：`svc.namespace.svc.cluster.local`。
- NetworkPolicy 必须由支持的 CNI 实现，默认拒绝要配合精确放行。

## 延伸阅读

- [Service](https://kubernetes.io/docs/concepts/services-networking/service/)
- [Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/)
- [NetworkPolicy](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
- 原仓库示例：[examples/services](https://github.com/iKubernetes/learning-k8s/tree/master/examples/services)
- 下一章：[认证与安全](security)
