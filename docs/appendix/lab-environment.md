---
level: "L5 · 参考"
difficulty: "全阶段"
duration: "20 分钟"
prereq: "无"
---

# 组件目录与部署路线

本仓库按「一台家用 / 实验室裸金属集群从零到可用」的思路组织。下面是每个组件的定位、依赖关系和推荐安装顺序。

> 实验环境约定：节点网段 `192.168.2.0/24`，NFS 服务器 `192.168.2.101`，MetalLB 地址池 `192.168.2.210-250`，内网域名统一用 `*.home.arpa`（RFC 8375 保留给内网，不会与公网域名冲突）（写入 `/etc/hosts` 或内网 DNS）。

---

## 一、推荐部署顺序

```mermaid
%% title: 实验环境组件依赖（推荐部署顺序）
flowchart TB
  s0("-1 建集群<br/>kubeadm · Kubespray<br/>KubeKey · k3s …"):::external --> s1("0 CNI"):::cloud --> s2("1–2 MetalLB → Traefik<br/>+ Gateway API"):::frontend --> s3("3 cert-manager"):::security --> s4[("4–5 存储 + Velero 备份")]:::database --> s5("6 Argo CD"):::cloud --> s6("7–8 Rancher · Harbor"):::backend --> s7("9 监控 + 日志<br/>Prometheus · Loki"):::backend --> s8("10 安全<br/>Kyverno · Trivy"):::security --> s9("11 业务应用"):::frontend
```

| 步骤 | 组件 | 目录 | 关键产出 |
| :-: | --- | --- | --- |
| -1 | 建集群 | [install](/start/install/) | kubeadm / Kubespray / kubeasz / KubeKey / Sealos / RKE2 / k3s / Talos 任选 |
| 0 | CNI 网络插件 | [network/README.md](/platform/network-quickref) | Pod 互通 |
| 1 | MetalLB | [network/metallb](/platform/metallb) | `Service type=LoadBalancer` 拿到外部 IP |
| 2 | Traefik | [network/traefik](/platform/traefik) | 80/443 入口、IngressRoute、Dashboard |
| 2a | Gateway API | [network/gateway-api](/tech/gateway-api-lab) | 标准化路由：权重、Header、改写 |
| 3 | cert-manager | [platform/cert-manager](/platform/cert-manager) | Let's Encrypt 或私有 CA 签发证书 |
| 4 | 存储 | [storage](/platform/storage-quickref) | local-path / NFS / Longhorn 三选一或混用 |
| 5 | 备份 | [backup/velero](/platform/velero) | 定时备份资源与 PV 数据 |
| 6 | Argo CD | [gitops/argocd](/tech/argocd-lab) | 之后的组件都可以交给 GitOps 管理 |
| 7 | Rancher | [rancher](/platform/rancher) | 图形化多集群管理 |
| 8 | Harbor | [apps/harbor](/platform/harbor) | 私有镜像仓库 |
| 9 | 监控 + 日志 | [apps/prometheus](/platform/prometheus-stack) · [observability/loki](/platform/loki-alloy) | 指标、告警、日志在同一个 Grafana |
| 10 | 安全 | [security/kyverno](/tech/kyverno-lab) · [security/trivy-operator](/tech/trivy-operator) | 准入策略、漏洞扫描 |
| 11 | 业务应用 | [MoonTV Plus](/delivery/moontvplus) 等 | 业务应用示范 |

---

## 二、分类目录

### 集群部署 Install

| 工具 | 本仓库内容 |
| --- | --- |
| kubeadm | 节点准备脚本、v1beta4 配置、kube-vip HA、升级步骤、目录结构讲解 |
| Kubespray | inventory 与变量覆盖、容器方式运行、扩缩容与升级 |
| RKE2 | server/agent 配置、HA 注册地址、etcd 快照与恢复 |
| k3s | embedded etcd HA、关闭自带 Traefik/ServiceLB |
| Talos | 配置生成、Layer2 VIP、Cilium 安装、日常 talosctl 操作 |
| kubeasz | hosts 清单与变量覆盖、ezctl 一键部署、增删节点与升级 |
| KubeKey | v4 inventory/config、kube-vip HA、离线包、增删节点与升级 |
| Sealos | Clusterfile 生成、lvscare 高可用、离线导入导出（集群镜像最高 v1.33） |
| Cluster API | kind + CAPD 本地实验、声明式扩容 |

### 运维 Ops

| 组件 | 本仓库内容 |
| --- | --- |
| etcd 备份 | kubeadm 集群定时快照 CronJob、手动快照、恢复演练、健康检查 |

### 网络 Network

| 组件 | 解决的问题 | 本仓库内容 | 官方文档 |
| --- | --- | --- | --- |
| CNI 对比 | Pod 网络选型 | Flannel / Calico / Cilium / Weave / Kube-router / Istio 速查（[network/README.md](/platform/network-quickref)） | — |
| MetalLB | 裸金属没有云 LB | L2 模式 IP 池 + 测试 Deployment | https://metallb.io |
| Traefik | 7 层入口、TLS | Helm values、路径路由、权重灰度、whoami 测试、自签证书 | https://doc.traefik.io/traefik/ |
| Gateway API | Ingress 的继任标准 | Traefik Gateway provider、HTTPRoute 路径/Header/权重/改写示例 | https://gateway-api.sigs.k8s.io |
| ingress-nginx | 已退役，仅存量维护 | 最终版 values、经典 Ingress 示例、迁移到 Gateway API 的注解对照 | https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/ |

### 存储 Storage

| 组件 | 访问模式 | 适用场景 | 本仓库内容 |
| --- | --- | --- | --- |
| local-path-provisioner | RWO | 单节点、开发、性能敏感 | 部署清单 + PVC/Pod 测试 |
| NFS subdir provisioner | RWX | 多副本共享、家用 NAS | NFS 服务端脚本 + Helm 安装 + 验证输出 |
| Longhorn | RWO | 有状态应用、需要多副本高可用 | Helm values、BasicAuth UI、测试 PVC、S3 备份 |
| 存储类型速查 | — | EmptyDir / HostPath / Ceph / OpenEBS 对比 | [storage/README.md](/platform/storage-quickref) |

### 备份 Backup

| 组件 | 本仓库内容 |
| --- | --- |
| Velero + SeaweedFS | 集群内 S3、Velero 文件系统备份、每日/每周定时任务、恢复演练步骤 |

### GitOps

| 组件 | 本仓库内容 |
| --- | --- |
| Argo CD | Helm values、IngressRoute、App of Apps 根应用，以本仓库为事实来源部署 podinfo 和 Kyverno 策略 |

### 集群管理 Platform

| 组件 | 本仓库内容 |
| --- | --- |
| Rancher | 公网 Let's Encrypt 与内网私有 CA 两套流程、NFS StorageClass、Traefik IngressRoute、Helm values |

### 镜像仓库 Registry

| 组件 | 本仓库内容 |
| --- | --- |
| Harbor | 自签 TLS、Helm values、IngressRoute、解除上传体积限制的 Traefik Middleware |

### 可观测性 Observability

| 组件 | 本仓库内容 |
| --- | --- |
| kube-prometheus-stack | 分步安装指南、自定义 values、告警规则示例、Grafana IngressRoute |
| Loki + Alloy | 单体 Loki、Alloy 采集 Pod 日志和集群事件、Grafana 数据源自动注册、LogQL 示例 |

### 安全 Security

| 组件 | 本仓库内容 |
| --- | --- |
| Kyverno | 4 条策略：禁止 latest、要求资源限制、禁止特权容器、自动补标签；Audit/Enforce 切换流程 |
| Trivy Operator | 漏洞、配置、密钥、RBAC、合规五类报告，ServiceMonitor 接入 Prometheus |

### 自托管应用 Self-hosted

| 组件 | 本仓库内容 |
| --- | --- |
| MoonTV Plus | 应用 + Kvrocks StatefulSet、Secret 注入账号、Ingress（`tv.home.arpa`） |
| Gitea / Ghost / Nextcloud | 自建 Git、博客与网盘，演示传统应用的数据库、PVC、Redis 与后台任务（[传统应用](/delivery/wordpress)） |
| Homelab 应用 | Immich、Jellyfin、Paperless、Vaultwarden、Authentik 等 20 组应用，见 [Homelab 自托管](/homelab/) |

### 示例应用 Samples（上游收录）

这两个目录是上游项目的完整拷贝，保留原 LICENSE，便于离线练习：

| 目录 | 包含的示例 | 上游 |
| --- | --- | --- |
| [apps/kubernetes-sample-apps](https://github.com/Jas0n0ss/k8s-demos/tree/main/apps/kubernetes-sample-apps) | Bookinfo、Emojivoto、Podinfo、2048 小游戏、Online Boutique | https://github.com/digitalocean/kubernetes-sample-apps |
| [apps/alibabacloud-microservice-demo](https://github.com/Jas0n0ss/k8s-demos/tree/main/apps/alibabacloud-microservice-demo) | Dubbo、Spring Cloud Alibaba、Nacos、MSE、ARMS、GraalVM | https://github.com/aliyun/alibabacloud-microservice-demo |

---

## 三、内网域名一览

| 域名 | 服务 | 定义位置 |
| --- | --- | --- |
| `traefik.home.arpa` | Traefik Dashboard | [network/traefik](/platform/traefik) |
| `gw.home.arpa` | Gateway API 示例 | [network/gateway-api](/tech/gateway-api-lab) |
| `nginx.home.arpa` | ingress-nginx 示例（独立 IP `192.168.2.211`） | [network/ingress-nginx](/platform/ingress-nginx-migration) |
| `argocd.home.arpa` | Argo CD | [gitops/argocd](/tech/argocd-lab) |
| `rancher.home.arpa` | Rancher | [rancher](/platform/rancher) |
| `harbor.home.arpa` | Harbor | [apps/harbor](/platform/harbor) |
| `grafana.home.arpa` | Grafana（指标 + 日志） | [apps/prometheus](/platform/prometheus-stack) |
| `longhorn.home.arpa` | Longhorn UI | [storage/longhorn](/platform/longhorn) |
| `tv.home.arpa` | MoonTV Plus | [delivery/moontvplus](/delivery/moontvplus) |

::: details Homelab 应用域名
| 域名 | 服务 | 定义位置 |
| --- | --- | --- |
| `chat.home.arpa` | Open WebUI | [homelab/ai](/homelab/ai) |
| `n8n.home.arpa` | n8n | [homelab/ai](/homelab/ai) |
| `watch.home.arpa` | changedetection.io | [homelab/ai](/homelab/ai) |
| `dify.home.arpa` | Dify | [homelab/ai](/homelab/ai) |
| `langfuse.home.arpa` | Langfuse | [homelab/ai](/homelab/ai) |
| `immich.home.arpa` | Immich | [homelab/media](/homelab/media) |
| `jellyfin.home.arpa` | Jellyfin | [homelab/media](/homelab/media) |
| `paperless.home.arpa` | Paperless-ngx | [homelab/media](/homelab/media) |
| `books.home.arpa` | Calibre-Web Automated | [homelab/media](/homelab/media) |
| `music.home.arpa` | Navidrome | [homelab/media](/homelab/media) |
| `home.home.arpa` | Homepage | [homelab/observability](/homelab/observability) |
| `status.home.arpa` | Uptime Kuma | [homelab/observability](/homelab/observability) |
| `kubevious.home.arpa` | Kubevious | [homelab/observability](/homelab/observability) |
| `adguard.home.arpa` | AdGuard Home | [homelab/network](/homelab/network) |
| `vault.home.arpa` | Vaultwarden | [homelab/network](/homelab/network) |
| `auth.home.arpa` | Authentik | [homelab/network](/homelab/network) |
| `tools.home.arpa` | IT-Tools | [homelab/toolbox](/homelab/toolbox) |
| `pdf.home.arpa` | Stirling-PDF | [homelab/toolbox](/homelab/toolbox) |
| `rss.home.arpa` | FreshRSS | [homelab/toolbox](/homelab/toolbox) |
| `gitea.home.arpa` | Gitea HTTP | [delivery/gitea](/delivery/gitea) |
| `git.home.arpa` | Gitea SSH（`:2222`） | [delivery/gitea](/delivery/gitea) |
| `ghost.home.arpa` | Ghost | [delivery/ghost](/delivery/ghost) |
| `cloud.home.arpa` | Nextcloud | [delivery/nextcloud](/delivery/nextcloud) |
:::

```bash
# 把所有域名指向 Traefik 的 LoadBalancer IP（示例 192.168.2.210）
echo "192.168.2.210 traefik.home.arpa gw.home.arpa argocd.home.arpa rancher.home.arpa harbor.home.arpa grafana.home.arpa longhorn.home.arpa tv.home.arpa" | sudo tee -a /etc/hosts
```

---

## 四、Roadmap

已完成：

- [x] GitOps：Argo CD 管理本仓库清单
- [x] 日志：Loki + Alloy（Promtail 已 EOL）
- [x] 备份：Velero + SeaweedFS（MinIO 社区镜像已停止发布）
- [x] 策略与安全：Kyverno、Trivy Operator
- [x] 分布式存储：Longhorn
- [x] Gateway API 版本的 Traefik 路由示例
- [x] ingress-nginx：退役说明、存量清单与迁移指南

下一步：

- [x] 生产级集群部署：kubeadm、Kubespray、RKE2、k3s、Talos、Cluster API
- [x] etcd 备份与恢复
- [ ] cert-manager 独立目录，Gateway API 上自动签发 HTTPS 证书
- [ ] Sealed Secrets / External Secrets，替换仓库里的明文演示密钥
- [ ] 把现有组件逐个迁入 Argo CD 管理
