# 周边技术栈

Kubernetes 本身只是编排层。真正把一个集群用起来，需要下面这些上下游技术。每一项列出它在整体中的位置、需要掌握到什么程度，以及在本仓库里的对应内容。

```mermaid
%% title: 运维工具全景
flowchart LR
  subgraph L_dev["开发与交付"]
    iac("<b>IaC</b><br/>Terraform /<br/>Ansible"):::external
    git("<b>Git</b>"):::frontend
    ci("<b>CI 构建</b><br/>BuildKit /<br/>Kaniko"):::backend
    go("<b>GitOps</b><br/>Argo CD"):::cloud
    reg[("<b>镜像仓库</b><br/>Harbor")]:::database
  end
  subgraph L_k8s["Kubernetes 集群"]
    etcd[("<b>etcd</b>")]:::database
    api("<b>API Server</b>"):::security
    kl("<b>kubelet</b>"):::backend
    cri("<b>containerd</b><br/>CRI"):::backend
    cni("<b>CNI / CSI</b><br/>网络与存储"):::cloud
  end
  subgraph L_ops["运维与安全"]
    obs("<b>可观测性</b><br/>Prometheus /<br/>Loki / Grafana"):::backend
    sec("<b>安全</b><br/>Kyverno / Trivy<br/>/ RBAC"):::security
    bak[("<b>备份</b><br/>Velero / etcd 快照")]:::database
  end
  git --> ci
  ci --> reg
  git --> go
  go -- "同步" --> api
  iac -. "建集群" .-> etcd
  api --> etcd
  api --> kl
  kl --> cri
  kl --> cni
  reg -. "拉镜像" .-> cri
  kl -.-> obs
  api -.-> sec
  api -.-> bak
```

## Linux 与网络基础

| 技术 | 为什么需要 | 掌握程度 |
| --- | --- | --- |
| systemd / journalctl | kubelet、containerd 都是 systemd 服务，排障第一步是看日志 | 能看日志、改 unit、重启服务 |
| cgroup v2 | 资源限制的底层实现，kubelet 和运行时的 cgroup 驱动必须一致 | 知道 requests/limits 如何落到 cgroup |
| namespace | 容器隔离的底层（pid、net、mnt） | 能用 `nsenter` 进入容器网络排障 |
| iptables / nftables / IPVS | kube-proxy 实现 Service 的方式 | 能看懂 Service 对应的规则 |
| 路由、ARP、VXLAN、BGP | CNI 和 MetalLB 的工作原理 | 能解释 overlay 和 BGP 路由的区别 |
| DNS | CoreDNS 负责集群内服务发现 | 能用 `dig` 排查 `svc.cluster.local` 解析 |
| TLS / PKI | 集群内所有组件通过证书互相认证 | 能用 `openssl x509 -text` 查看证书 |

## 容器运行时

| 技术 | 说明 | 本仓库 |
| --- | --- | --- |
| containerd | Kubernetes 最常用的 CRI 运行时，Docker 也基于它 | [install/kubeadm/prepare-node.sh](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/install/kubeadm/prepare-node.sh) |
| CRI / crictl | kubelet 与运行时之间的接口；`crictl` 是节点上的排障工具 | `crictl ps`、`crictl logs`、`crictl images` |
| nerdctl | 与 Docker 命令兼容的 containerd 客户端 | 需要在节点上构建或调试镜像时使用 |
| OCI 镜像 | 镜像格式标准，多架构镜像（amd64/arm64）用 manifest list | [apps/harbor](/platform/harbor) |

## 集群核心组件

| 组件 | 职责 | 出问题时的表现 |
| --- | --- | --- |
| kube-apiserver | 所有读写的唯一入口，认证、鉴权、准入 | `kubectl` 全部超时 |
| etcd | 存储全部集群状态 | API Server 报错，控制面整体不可用 |
| kube-scheduler | 决定 Pod 放到哪个节点 | 新 Pod 一直 `Pending`，事件中无调度记录 |
| kube-controller-manager | Deployment、ReplicaSet、Node 等控制循环 | 改了副本数但 Pod 数量不变 |
| kubelet | 在节点上启动容器、上报状态 | 节点 `NotReady` |
| kube-proxy | 实现 Service 转发（可由 Cilium 替代） | Service IP 不通但 Pod IP 通 |
| CoreDNS | 集群 DNS | 服务名解析失败 |

## 部署与配置管理

| 技术 | 用途 | 本仓库 |
| --- | --- | --- |
| Helm | 打包和参数化部署 | 几乎所有组件的 `values.yaml` |
| Kustomize | 无模板地叠加修改 YAML（`kubectl apply -k`） | [podinfo 示例](https://github.com/Jas0n0ss/k8s-demos/tree/main/apps/kubernetes-sample-apps/podinfo-example) |
| Argo CD / Flux | GitOps 持续同步 | [gitops/argocd](/tech/argocd-lab) |
| Ansible | 节点初始化、批量操作，Kubespray 的底层 | [install/kubespray](/start/install/kubespray) |
| Terraform / OpenTofu | 创建虚拟机、网络、负载均衡等基础设施 | 搭配 Proxmox、vSphere、云厂商 provider |
| Cluster API | 声明式管理集群生命周期 | [install/cluster-api](/start/install/cluster-api) |

## 镜像构建与交付

| 技术 | 说明 |
| --- | --- |
| Dockerfile 多阶段构建 | 构建环境和运行环境分离，减小镜像体积 |
| BuildKit / buildx | 并行构建、缓存、多架构镜像 |
| Kaniko / Buildah | 在 Kubernetes Pod 里无 Docker 守护进程地构建镜像 |
| GitHub Actions / GitLab CI / Tekton | 流水线：构建 → 扫描 → 推送 → 更新 Git 中的镜像版本 |
| cosign | 镜像签名与验证，可配合 Kyverno 只允许已签名镜像运行 |

## 可观测性

| 技术 | 回答的问题 | 本仓库 |
| --- | --- | --- |
| Prometheus + Alertmanager | 指标：现在 CPU 多高？错误率是多少？ | [apps/prometheus](/platform/prometheus-stack) |
| Loki + Alloy | 日志：刚才那个请求为什么报错？ | [observability/loki](/platform/loki-alloy) |
| Grafana | 统一看板 | 同上 |
| OpenTelemetry + Tempo/Jaeger | 链路追踪：一个请求经过了哪些服务、慢在哪？ | 进阶内容 |
| metrics-server | `kubectl top` 和 HPA 的数据来源 | Kubespray 示例中已开启 |

## 安全

| 层面 | 技术 | 本仓库 |
| --- | --- | --- |
| 身份与权限 | RBAC、ServiceAccount、OIDC 登录 | [Rancher](/platform/rancher) 可接入 OIDC |
| 准入控制 | Pod Security Admission（内置）、Kyverno | [security/kyverno](/tech/kyverno-lab) |
| 镜像与漏洞 | Trivy、Harbor 扫描、cosign 签名 | [security/trivy-operator](/tech/trivy-operator) |
| 网络隔离 | NetworkPolicy、Cilium L7 策略 | [network/README.md](/platform/network-quickref) |
| 密钥管理 | Sealed Secrets、External Secrets + Vault | Roadmap |
| 运行时检测 | Falco、Tetragon | 进阶内容 |
| 基线检查 | kube-bench（CIS）、Kubescape | [周边大全](/appendix/ecosystem#6-体检与安全扫描) |

## 排障工具箱

| 场景 | 命令 |
| --- | --- |
| Pod 起不来 | `kubectl describe pod <pod>` 看 Events；`kubectl logs <pod> --previous` 看上次崩溃日志 |
| 镜像拉不到 | 节点上 `crictl pull <image>`，看是网络、认证还是证书问题 |
| 节点 NotReady | `journalctl -u kubelet -f`；检查 CNI Pod、磁盘、内存压力 |
| Service 不通 | `kubectl get endpointslices -l kubernetes.io/service-name=<svc>`，确认后端 Pod 已就绪 |
| DNS 失败 | `kubectl run -it --rm dns --image=busybox:1.36 -- nslookup kubernetes.default` |
| 网络抓包 | `kubectl debug node/<node> -it --image=nicolaka/netshoot`，在节点网络命名空间里 `tcpdump` |
| 控制面异常 | `kubectl get --raw='/readyz?verbose'`；控制面节点上 `crictl ps -a` 看静态 Pod |
| 证书过期 | `kubeadm certs check-expiration` |
| etcd 异常 | `etcdctl endpoint status --cluster -w table`，见 [ops/etcd-backup](/start/etcd-backup) |
