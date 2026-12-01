# 学习路线：部署 → 理解 → 学习 → 掌握

这份路线把仓库里的目录串成一条练习线。每个阶段都有「做什么」和「做完应该能回答的问题」，答不上来就回到对应目录再做一遍。

```mermaid
%% title: 动手路线：部署 → 理解 → 学习 → 掌握
flowchart LR
  subgraph L_stage["阶段"]
    s1("<b>阶段 1 · 部署</b>"):::external
    s2("<b>阶段 2 · 理解</b>"):::backend
    s3("<b>阶段 3 · 学习</b>"):::cloud
    s4("<b>阶段 4 · 掌握</b>"):::security
  end
  subgraph L_topic["重点内容"]
    a1("<b>kind / k3s</b><br/>kubeadm"):::frontend
    a2("<b>网络 存储</b><br/>入口"):::frontend
    a3("<b>GitOps 监控</b><br/>日志 备份 安全"):::frontend
    a4("<b>HA 升级</b><br/>故障演练 认证"):::frontend
  end
  s1 --> s2
  s2 --> s3
  s3 --> s4
  s1 -.-> a1
  s2 -.-> a2
  s3 -.-> a3
  s4 -.-> a4
```

## 阶段 1：部署 —— 先让集群跑起来

| 步骤 | 做什么 | 目录 |
| --- | --- | --- |
| 1.1 | 用 kind 或 k3s 单节点起一个集群，熟悉 `kubectl get/describe/logs/exec` | [周边大全](/appendix/ecosystem#4-本地--轻量集群)、[install/k3s](/start/install/k3s) |
| 1.2 | 用 kubeadm 在 3 台虚拟机上手动搭一个集群（先单控制面也可以） | [install/kubeadm](/start/install/kubeadm) |
| 1.3 | 装 CNI、MetalLB、Traefik，让一个 whoami 能从浏览器访问 | [network](/platform/network-quickref) |
| 1.4 | 装 local-path 和 NFS 存储，跑一个带 PVC 的 Pod | [storage](/platform/storage-quickref) |

做完应该能回答：

- `kubeadm init` 做了哪几件事？`/etc/kubernetes/manifests` 里的文件是谁在运行？
- 为什么装 CNI 之前节点是 `NotReady`？
- `type: LoadBalancer` 的 Service 在裸金属上为什么需要 MetalLB？

## 阶段 2：理解 —— 知道每一层在做什么

| 主题 | 动手练习 | 目录 |
| --- | --- | --- |
| Pod 网络 | 写一条 NetworkPolicy 只允许 frontend 访问 backend，用 `kubectl exec` + `curl` 验证 | [network/README.md](/platform/network-quickref) |
| Service | 对比 ClusterIP、NodePort、LoadBalancer；在节点上看 iptables/nftables 规则 | [network/metallb](/platform/metallb) |
| 入口 | 同一个应用分别用 Ingress、IngressRoute、HTTPRoute 暴露，比较写法 | [traefik](/platform/traefik)、[gateway-api](/tech/gateway-api-lab) |
| 存储 | 删掉 Pod 后数据还在吗？删掉 PVC 呢？观察 `reclaimPolicy` 的效果 | [storage](/platform/storage-quickref) |
| 调度 | 用 `nodeSelector`、`taints/tolerations`、`resources.requests` 控制 Pod 落点 | — |
| 控制面 | 停掉一台控制面，集群还能用吗？停掉两台呢？ | [install/kubeadm](/start/install/kubeadm) |

做完应该能回答：

- 一个 HTTP 请求从浏览器到 Pod 依次经过哪些组件？
- etcd 为什么需要奇数个成员？3 个成员能容忍几个故障？
- PV、PVC、StorageClass 三者是什么关系？

## 阶段 3：学习 —— 补齐生产需要的周边能力

| 能力 | 做什么 | 目录 |
| --- | --- | --- |
| 包管理 | 用 Helm 安装组件，读懂一个 chart 的 values 和模板 | 所有 `values.yaml` |
| GitOps | 用 Argo CD 接管至少两个组件，改 Git 而不是改集群 | [gitops/argocd](/tech/argocd-lab) |
| 监控 | 装 kube-prometheus-stack，写一条自己的告警规则并触发它 | [apps/prometheus](/platform/prometheus-stack) |
| 日志 | 装 Loki + Alloy，用 LogQL 查出某个 Pod 的错误日志 | [observability/loki](/platform/loki-alloy) |
| 备份 | 用 Velero 备份一个命名空间，删掉后再恢复 | [backup/velero](/platform/velero) |
| 安全 | 装 Kyverno，先 Audit 再 Enforce；看 Trivy 报告修复一个高危漏洞 | [security](/tech/kyverno-lab) |
| 镜像 | 搭 Harbor，推送自己构建的镜像并在集群里拉取 | [apps/harbor](/platform/harbor) |

做完应该能回答：

- 有人手动 `kubectl edit` 改了一个 Deployment，Argo CD 会怎么处理？
- Prometheus 是怎么发现要抓取哪些目标的？ServiceMonitor 起什么作用？
- Velero 备份和 etcd 快照分别适合什么恢复场景？

## 阶段 4：掌握 —— 能运维、能排障、能讲清楚

| 主题 | 演练 | 目录 |
| --- | --- | --- |
| 高可用 | 3 控制面 + kube-vip，拔掉持有 VIP 的节点网线，观察切换 | [install/kubeadm](/start/install/kubeadm) |
| 升级 | 把集群从 1.36 升级到 1.37，全程业务不中断 | [install/kubeadm](/start/install/kubeadm#7-升级一次一个小版本) |
| 灾难恢复 | 用 etcd 快照恢复一个“被误删了命名空间”的集群 | [ops/etcd-backup](/start/etcd-backup) |
| 证书 | 用 `kubeadm certs check-expiration` 找出最早过期的证书并续期 | [install/kubeadm](/start/install/kubeadm) |
| 工具对比 | 用 kubeasz、Kubespray 或 RKE2 再部署一次，说出它们比手动 kubeadm 多做了什么 | [install](/start/install/) |
| 排障 | 刻意制造故障：CNI 停止、DNS 异常、磁盘写满、镜像拉不到，逐个定位 | [周边技术栈](/appendix/ops-toolbox#排障工具箱) |

认证：CKA 覆盖阶段 1、2 和阶段 4 的大部分内容；CKS 对应安全部分；CKAD 偏应用开发。见 [认证与 Kubestronaut](/appendix/ecosystem#8-认证与-kubestronaut)。

## 推荐节奏

| 时间 | 内容 |
| --- | --- |
| 第 1–2 周 | 阶段 1，每个组件至少装两次（一次照抄，一次自己写命令） |
| 第 3–4 周 | 阶段 2，每个主题写一段自己的笔记 |
| 第 5–8 周 | 阶段 3，把组件逐个迁入 Argo CD |
| 第 9 周起 | 阶段 4，每周一次故障演练 |
