---
level: "L4 · 实战"
difficulty: "进阶"
duration: "30 分钟"
prereq: "Helm、Ingress、StorageClass 与 PVC"
---

# Homelab 自托管应用：没有机柜也能搭

> 以下命令默认在仓库根目录执行。这一组文章把 20 组常见的自托管应用装进 Kubernetes：本地大模型、自动化工作流、相册、影音、文档、监控、DNS、密码库、身份认证与日常小工具。不需要真的有一台 Homelab：kind、k3s、一台小主机，或者你现有的测试集群都能跑；差别只在资源预算和要不要接 GPU。

先看这 20 组应用在集群里的位置：

```mermaid
%% title: Homelab 应用的五个方向
flowchart TB
  user("浏览器 / 手机 / 电视"):::external --> ingress("Traefik 入口<br/>*.home.arpa"):::frontend
  ingress --> ai("AI 与自动化<br/>Ollama · Open WebUI<br/>n8n · Dify · Langfuse"):::backend
  ingress --> media("影音与文档<br/>Immich · Jellyfin<br/>Paperless 等"):::backend
  ingress --> dash("面板与监控<br/>Homepage · Uptime Kuma<br/>VictoriaMetrics · Headlamp"):::frontend
  ingress --> infra("网络与身份<br/>AdGuard · Vaultwarden<br/>Authentik · Cloudflared"):::security
  ingress --> tools("工具箱<br/>IT-Tools · Stirling-PDF<br/>FreshRSS"):::external
  ai --> storage[("PVC / NFS<br/>local-path · nfs-csi")]:::database
  media --> storage
  dash --> storage
  infra --> storage
```

> 图：入口、应用与存储是三层；每个应用都按「Deployment/StatefulSet + PVC + Service + Ingress」落到集群里。

## 你将学到

- 为 20 组自托管应用做资源预算，并在 4C/16G 的小集群上排好部署顺序
- 用 Helm values 和少量原生清单，把每个应用跑成可升级、可备份的工作负载
- 区分「单容器应用」和「自带数据库的栈」，知道哪些能用 SQLite、哪些必须上 PostgreSQL
- 给相册、影音、文档、密码库这类敏感应用补上 HTTPS、SSO 与备份
- 用 Argo CD 把这些 values 收进 Git，做到换机器也能一条命令重建

## 为什么值得做

Homelab 的价值不在「省钱」，而在于它是唯一一个你能同时扮演开发、运维、SRE 和用户的环境：

- **真实**：相册要处理几十 GB 上传，Jellyfin 要转码，Paperless 要 OCR，这些压力测试比 demo 应用真实得多。
- **可控**：可以故意删 PVC、打满磁盘、断 DNS，再观察应用如何失败、如何恢复。
- **可迁移**：把 values 放进 Git，换一台机器或换一个云厂商，重建成本从「一周」降到「一小时」。

但 Homelab 也是最容易「装完就烂」的地方：没有备份、没有证书、没有资源限制，半年后自己都不敢动。这一组文章的顺序是「先能跑，再能管，最后才谈自动化」。

## 三种底座，按手里有什么选

| 底座 | 适合 | 资源上限 | 限制 |
| --- | --- | --- | --- |
| kind / k3d | 只想验证清单和 Helm values | 单机 CPU/内存 | 没有真实负载，重启即丢，除非挂 hostPath |
| k3s / k0s 单机 | 一台小主机、迷你主机、旧笔记本 | 4–8 核 / 16–32 GB | 单点故障，存储多是 local-path |
| 现有测试集群 / 云上小集群 | 已经在学 K8s，有 Ingress 与 StorageClass | 看节点池 | 云盘和流量要钱，别把 100 GB 相册放上去 |

**没有 Homelab 也能做**：本组实验只依赖 Kubernetes API、一个默认 StorageClass 和一个 Ingress Controller。用 kind 起一个 3 节点集群、装好 MetalLB 与 Traefik，就能跑完除「硬件转码」和「GPU 推理」之外的全部步骤；这两项会在对应小节标注替代方案。

## 实验零：没有 Homelab，用 k3d 起一个

如果手头只有一台笔记本，用 k3d 在 Docker 里起一个三节点集群，后面 90% 的实验都能跑：

```bash
k3d cluster create homelab --agents 2 \
  -p 8080:80@loadbalancer -p 8443:443@loadbalancer
kubectl get node
kubectl get ingressclass
```

版本号以实际安装的 k3s 为准。

```console
NAME                   STATUS   ROLES                  AGE   VERSION
k3d-homelab-server-0   Ready    control-plane,master   58s   v1.36.x+k3s1
k3d-homelab-agent-0    Ready    <none>                 45s   v1.36.x+k3s1
k3d-homelab-agent-1    Ready    <none>                 45s   v1.36.x+k3s1

NAME       CONTROLLER                      PARAMETERS   AGE
traefik    traefik.io/ingress-controller   <none>       55s
```

k3s 自带 Traefik 与 ServiceLB，StorageClass 也有默认的 `local-path`；缺的是 MetalLB 的固定 IP 和 cert-manager。**本组实验里的 `192.168.2.210` 是真实 Homelab 的 Traefik 地址，k3d 环境请换成 `http://localhost:8080`，`Host` 头不变**：

```bash
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: chat.home.arpa' http://localhost:8080/
```

需要 HTTPS 时再装 cert-manager，并把 Ingress 的 issuer 改成 `selfsigned` 或 `lab-ca`。kind 也能做同样的事，但要多装一个 LoadBalancer 实现；只想验证清单时，k3d 更省事。

## 统一约定

为了让 20 组应用的命令可以互相复制，本组实验统一使用下面的约定；和你自己的环境不同时，只改这几个值。

| 项 | 约定 | 说明 |
| --- | --- | --- |
| 命名空间 | 每个应用一个 | 便于删库跑路、单独做 ResourceQuota |
| 入口 | `ingressClassName: traefik` | 与[平台篇](/platform/traefik)和[cert-manager 实验](/platform/cert-manager)一致 |
| 域名 | `<app>.home.arpa` | 内网保留域名，写入 `/etc/hosts` 或内网 DNS |
| 存储 | 默认 `local-path`，媒体用 `nfs-csi` | 相册、影音、电子书建议放 NAS |
| 证书 | `cert-manager.io/cluster-issuer: lab-ca` | 没有 cert-manager 时先用 HTTP，功能不受影响 |
| 身份 | 能接 OIDC 的接 Authentik | 密码库、面板、自动化优先 |
| 镜像 | 固定版本，不用 `latest` | 升级前先看 release notes |

先确认底座齐全：

```bash
kubectl get storageclass
kubectl get ingressclass
kubectl get svc -A | grep -E 'traefik|metallb'
```

```console
NAME                   PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE
local-path (default)   rancher.io/local-path   Delete          WaitForFirstConsumer
nfs-csi                nfs.csi.k8s.io          Retain          Immediate

NAME       CONTROLLER                      PARAMETERS   AGE
traefik    traefik.io/ingress-controller   <none>       14d
```

如果 `ingressclass` 为空，先回到[负载均衡与 Ingress](/platform/loadbalancer)；如果只有 `local-path`，媒体类应用先按单节点跑，后续再迁 NFS。

## 资源预算：先算再装

20 组应用不可能一口气全塞进 8 GB 内存。按「先跑通、再加」分三档：

| 档位 | 典型配置 | 能跑什么 | 注意 |
| --- | --- | --- | --- |
| 入门 | 4C / 16 GB / 200 GB | AdGuard、Vaultwarden、IT-Tools、Stirling-PDF、FreshRSS、Uptime Kuma、Homepage | 全部用 SQLite/local-path 即可 |
| 进阶 | 8C / 32 GB / 1 TB | 加上 Immich、Jellyfin、Paperless、Calibre、Navidrome、n8n、changedetection | 媒体与备份要独立磁盘 |
| 完整 | 16C / 64 GB + GPU | 再加上 Ollama、Open WebUI、Dify、Langfuse、VictoriaMetrics | GPU 只给推理和转码，别给数据库 |

几个容易低估的占用：

- **Immich**：机器学习容器首次启动会下载模型，CPU 推理时 `machine-learning` 可能吃满 2–4 核；缩略图生成期间内存也会上涨。
- **Jellyfin**：不转码时很轻；一旦软件转码 4K，CPU 直接打满，优先用 Intel QSV 或 NVIDIA NVENC。
- **Dify**：Web、API、Worker、沙箱、插件守护进程、PostgreSQL、Redis、向量库是 8 个以上工作负载，起步按 4C/8G 预留。
- **Langfuse**：ClickHouse 本身就要 2–4 GB，加上 PostgreSQL、Valkey、SeaweedFS，整栈按 8 GB 起步。
- **VictoriaMetrics**：单机版很省，但 `k8s-stack` 会带 Grafana、Alertmanager、node-exporter、kube-state-metrics，按 2 GB 预留。

## 部署顺序

按依赖关系分四批，前一批没验收就不要开下一批：

| 批次 | 应用 | 验收标准 |
| --- | --- | --- |
| 1 底座 | AdGuard、Vaultwarden、IT-Tools、Stirling-PDF | DNS 能解析、密码库能登录、PDF 能上传 |
| 2 数据 | Immich、Paperless、Calibre、Navidrome、Jellyfin | 上传/扫描/播放各成功一次，PVC 能备份 |
| 3 观测与自动化 | Homepage、Uptime Kuma、VictoriaMetrics、n8n、changedetection | 面板能发现服务，告警能发出来，工作流能跑通 |
| 4 重负载 | Ollama、Open WebUI、Dify、Langfuse | 模型能推理，工作流能编排，Trace 能查到 |

```mermaid
%% title: 建议的部署批次
flowchart TB
  a("1 底座<br/>DNS · 密码库 · 小工具"):::security --> b("2 数据<br/>相册 · 文档 · 影音"):::database
  b --> c("3 观测与自动化<br/>面板 · 监控 · 工作流"):::frontend
  c --> d("4 重负载<br/>本地模型 · LLM 应用"):::backend
  d --> e("5 GitOps 收口<br/>Argo CD 管理全部 values"):::cloud
```

> 图：先让身份、DNS、证书可用，再放数据，最后才是吃资源的 AI 栈；GitOps 是收口而不是起点。

::: details 版本基线（2026-12）
下表是写稿时各仓库中的最新稳定版本；升级前先看对应项目的 release notes，不要把版本号当成长期承诺。

| 应用 | 部署 | 版本 | 资料 |
| --- | --- | --- | --- |
| Ollama | Helm | 1.96.0 / 0.40.17 | [ollama.com](https://ollama.com/) |
| Open WebUI | Helm | 18.5.0 / 0.13.5 | [openwebui.com](https://openwebui.com/) |
| n8n | Helm | 1.24.44 / 2.49.8 | [n8n.io](https://n8n.io/) |
| changedetection.io | Helm | 0.12.0 / 0.71.1 | [changedetection.io](https://changedetection.io/) |
| Dify | Helm | 0.41.0 / 1.20.0 | [dify.ai](https://dify.ai/) |
| Langfuse | Helm | 2.3.2 / 4.88.0 | [langfuse.com](https://langfuse.com/) |
| Immich | Helm (OCI) | 0.13.4 / v3.2.0 | [immich.app](https://immich.app/) |
| Jellyfin | Helm | 3.7.0 / 12.4 | [jellyfin.org](https://jellyfin.org/) |
| Paperless-ngx | Helm | 0.24.1 / 3.5.1 | [paperless-ngx.com](https://docs.paperless-ngx.com/) |
| Calibre-Web Automated | Helm (OCI) | 1.2.4 / v4.0.8 | [CWA](https://github.com/crocodilestick/calibre-web-automated) |
| Navidrome | Helm | 6.8.8 / 0.65.0 | [navidrome.org](https://www.navidrome.org/) |
| Homepage | Helm | 2.1.0 / v1.2.0 | [gethomepage.dev](https://gethomepage.dev/) |
| Uptime Kuma | Helm | 4.2.0 / 2.5.0 | [uptime-kuma](https://github.com/louislam/uptime-kuma) |
| VictoriaMetrics | Helm | 0.99.1 / v1.157.0 | [victoriametrics.com](https://victoriametrics.com/) |
| Kubevious | Helm | 1.2.2 | [kubevious.io](https://kubevious.io/) |
| AdGuard Home | 原生清单 | v1.0.1 | [adguard.com](https://adguard.com/) |
| Vaultwarden | Helm | 0.46.4 / 1.37.5 | [vaultwarden](https://github.com/dani-garcia/vaultwarden) |
| Authentik | Helm | 2026.11.0 | [goauthentik.io](https://goauthentik.io/) |
| Cloudflared | 原生清单 | 2026.11.2 | [Cloudflare Tunnel](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/) |
| IT-Tools | 原生清单 | 2024.10.22 | [it-tools](https://github.com/CorentinTh/it-tools) |
| Stirling-PDF | Helm | 4.0.0 / 3.2.0 | [stirlingpdf.com](https://stirlingpdf.com/) |
| FreshRSS | Helm | 3.1.0 / 1.31.0 | [freshrss.org](https://freshrss.org/) |
:::

## 这组文章怎么安排

| 文章 | 内容 | 建议时间 |
| --- | --- | --- |
| [AI 与自动化](ai) | Ollama + Open WebUI、n8n、changedetection、Dify、Langfuse | 1–2 个周末 |
| [影音、相册与文档](media) | Immich、Jellyfin、Paperless、Calibre-Web Automated、Navidrome | 1 个周末 |
| [面板与监控](observability) | Homepage、Uptime Kuma、VictoriaMetrics + Grafana、Headlamp / Kubevious | 半天 |
| [网络、安全与身份](network) | AdGuard Home、Vaultwarden、Authentik、Cloudflared | 半天 |
| [工具箱](toolbox) | IT-Tools、Stirling-PDF、FreshRSS | 2 小时 |
| [用 GitOps 管住它们](gitops) | Argo CD、values 分层、密钥、备份与升级 | 半天 |

## 安全底线

Homelab 应用一旦暴露到公网，风险比公司内网高：它们大多是单用户设计，默认没有审计、没有限流、没有 MFA。

- **不要直接把管理端口暴露到公网**。远程访问优先 Cloudflared 或 VPN；必须公网时，先加 Authentik/OIDC 与 Fail2ban 一类的限流。
- **密码库、相册、文档必须 HTTPS**。Vaultwarden 的 Web 端在不安全上下文中无法使用加密 API。
- **备份要覆盖 PVC**。Velero 文件系统备份或应用自带的导出功能，至少选一个，并做过一次恢复。
- **给每个命名空间设 ResourceQuota 和 LimitRange**。一个失控的 ML 容器就能把节点打爆。
- **保留一个「离线恢复」路径**：Git 仓库 + values + 数据备份，三样缺一不可。

## 小结

- 20 组应用不是 20 次 `helm install`，而是「入口、存储、身份、备份」四件公共设施加多种工作负载。
- 没有 Homelab 也能用 kind/k3s 跑完大部分实验；资源不够时按批次裁剪，不要一次全装。
- 先跑通单应用，再补 HTTPS 与 SSO，最后交给 GitOps；顺序反了会在排错上浪费更多时间。

## 延伸阅读

- [实验环境约定](/appendix/lab-environment)
- [Helm 与包管理](/delivery/helm)
- [Kustomize 声明式应用管理](/delivery/kustomize)
- [Argo CD：用 Git 管理集群](/tech/argocd-lab)
- [cert-manager](/platform/cert-manager)
- [Traefik](/platform/traefik)
