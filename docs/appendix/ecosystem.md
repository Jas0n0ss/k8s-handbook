---
level: "L5 · 参考"
difficulty: "全阶段"
duration: "30 分钟"
prereq: "无"
---

# Kubernetes 好玩周边大全

把集群搭起来只是开始。这里收集了让 K8s 更好用、更好学、更好玩的工具、游戏、学习资源和周边文化，按类别整理。

- [1. 命令行神器](#1-命令行神器)
- [2. kubectl 插件（krew）](#2-kubectl-插件krew)
- [3. 图形界面与可视化](#3-图形界面与可视化)
- [4. 本地 / 轻量集群](#4-本地--轻量集群)
- [5. 在集群里玩游戏](#5-在集群里玩游戏)
- [6. 体检与安全扫描](#6-体检与安全扫描)
- [7. 学习与练手](#7-学习与练手)
- [8. 认证与 Kubestronaut](#8-认证与-kubestronaut)
- [9. 冷知识与社区文化](#9-冷知识与社区文化)
- [10. 周边好物](#10-周边好物)
- [11. kubectl 小彩蛋](#11-kubectl-小彩蛋)

---

先看这些工具怎么配合：

```mermaid
%% title: 本地集群周围的常用工具
flowchart TD
  demo["2048 / EmojiVoto<br/>示例应用"]:::external
  kubectl["kubectl<br/>apply / exec"]:::frontend
  krew["krew<br/>插件管理器"]:::cloud
  plugins["tree / who-can<br/>images"]:::backend
  k9s["k9s<br/>终端 UI"]:::frontend
  scan["Popeye<br/>集群打分"]:::security
  local["kind / k3d<br/>本地集群"]:::cloud

  demo -->|"apply -k"| kubectl
  kubectl -->|"krew install"| krew
  krew -->|"安装"| plugins
  kubectl -->|"apply"| local
  plugins -->|"查资源"| local
  k9s -->|"浏览"| local
  scan -->|"体检"| local
```

## 1. 命令行神器

| 工具 | 一句话 | 安装（macOS） |
| --- | --- | --- |
| [k9s](https://k9scli.io) | 终端里的全功能集群 UI，`:pod`、`:svc` 直接跳转，`l` 看日志、`s` 进 shell | `brew install k9s` |
| [kubectx / kubens](https://github.com/ahmetb/kubectx) | 秒切 context 与 namespace，配合 fzf 可模糊搜索 | `brew install kubectx` |
| [stern](https://github.com/stern/stern) | 多 Pod 日志聚合 tail，按颜色区分 Pod | `brew install stern` |
| [kubecolor](https://github.com/kubecolor/kubecolor) | 给 kubectl 输出上色，`alias kubectl=kubecolor` | `brew install kubecolor` |
| [Helm](https://helm.sh) | K8s 包管理器，本仓库大部分组件都靠它装 | `brew install helm` |
| [krew](https://krew.sigs.k8s.io) | kubectl 插件管理器，见下一节 | `brew install krew` |

```bash
# 推荐别名
alias k=kubectl
alias kgp='kubectl get pods -o wide'
alias kns=kubens
alias kctx=kubectx
source <(kubectl completion zsh) && compdef k=kubectl
```

## 2. kubectl 插件（krew）

```bash
kubectl krew install tree neat view-secret who-can resource-capacity images
```

| 插件 | 用途 | 示例 |
| --- | --- | --- |
| `tree` | 按 ownerReferences 画出资源树 | `kubectl tree deploy traefik -n kube-system` |
| `neat` | 去掉 managedFields 等噪音，导出干净 YAML | `kubectl get deploy x -o yaml \| kubectl neat` |
| `view-secret` | 直接解码查看 Secret | `kubectl view-secret harbor-tls -n harbor` |
| `who-can` | 查谁有某个 RBAC 权限 | `kubectl who-can delete pods -n apps` |
| `resource-capacity` | 节点资源请求 / 限制 / 使用量一览 | `kubectl resource-capacity --util` |
| `images` | 列出集群里所有在用镜像 | `kubectl images -A` |

## 3. 图形界面与可视化

| 工具 | 特点 |
| --- | --- |
| [Headlamp](https://headlamp.dev) | Kubernetes SIG 下的开源 UI，桌面版或集群内部署，支持插件 |
| [Rancher](/platform/rancher) | 本仓库已有，多集群管理 + 应用商店 |
| [Lens](https://k8slens.dev) / [OpenLens](https://github.com/MuhammedKalkan/OpenLens) | 桌面 IDE 风格的集群管理器 |
| [kube-ops-view](https://codeberg.org/hjacobs/kube-ops-view) | 把节点和 Pod 画成“机房大屏”，适合挂在显示器上 |
| [Grafana](/platform/prometheus-stack) | 本仓库已有，导入 Dashboard ID `15757`–`15762` 系列即可获得 K8s 全景看板 |
| [CNCF Landscape](https://landscape.cncf.io) | 云原生全景图，上千个项目一张图看完 |

## 4. 本地 / 轻量集群

| 方案 | 适合 | 一行启动 |
| --- | --- | --- |
| [kind](https://kind.sigs.k8s.io) | CI、快速复现，Docker 里跑节点 | `kind create cluster` |
| [k3d](https://k3d.io) | 在 Docker 里跑 k3s，秒级启动 | `k3d cluster create demo` |
| [minikube](https://minikube.sigs.k8s.io) | 新手友好，插件丰富 | `minikube start` |
| [k3s](https://k3s.io) | 树莓派、边缘、家用小主机 | `curl -sfL https://get.k3s.io \| sh -` |
| [vcluster](https://www.vcluster.com) | 在现有集群里套一个虚拟集群，适合多租户实验 | `vcluster create demo` |

> 小技巧：用 k3d/kind 起一个集群后，本仓库的 MetalLB 换成 `cloud-provider-kind` 或 k3s 自带的 ServiceLB 即可。

## 5. 在集群里玩游戏

| 项目 | 玩法 |
| --- | --- |
| [2048](https://github.com/Jas0n0ss/k8s-demos/tree/main/apps/kubernetes-sample-apps/game-2048-example) | **本仓库已有**，`kubectl apply -k` 一键部署，最适合测试 Ingress |
| [KubeDoom](https://github.com/storax/kubedoom) | 在 DOOM 里打怪兽，每只怪兽都是一个 Pod，打死就真删了 |
| [KubeInvaders](https://github.com/lucky-sideburn/kubeinvaders) | 太空侵略者版混沌工程，射击外星人 = 杀 Pod，可观察应用自愈 |
| [Emojivoto](https://github.com/Jas0n0ss/k8s-demos/tree/main/apps/kubernetes-sample-apps/emojivoto-example) | **本仓库已有**，给 emoji 投票的微服务，配 Service Mesh 演示很直观 |
| [Kubernetes Goat](https://github.com/madhuakula/kubernetes-goat) | 故意留洞的“靶场”集群，练习容器逃逸、RBAC 提权等攻防 |
| [Chaos Mesh](https://chaos-mesh.org) | 正经的混沌工程平台，注入网络延迟、Pod 故障、时间偏移 |

> 注意：KubeDoom / KubeInvaders / Kubernetes Goat 都会真实破坏资源或开放漏洞，只在专门的实验集群里玩。

## 6. 体检与安全扫描

| 工具 | 检查什么 |
| --- | --- |
| [Popeye](https://github.com/derailed/popeye) | k9s 作者出品，给集群打分，找出无用 / 配错的资源 |
| [Polaris](https://github.com/FairwindsOps/polaris) | 工作负载最佳实践（资源限制、探针、非 root） |
| [kube-score](https://github.com/zegl/kube-score) | 对 YAML 做静态检查，适合放进 CI |
| [Kubescape](https://kubescape.io) | NSA/CISA、MITRE 等框架的合规扫描 |
| [kube-bench](https://github.com/aquasecurity/kube-bench) | 对照 CIS Kubernetes Benchmark 检查节点配置 |
| [Trivy](https://trivy.dev) | 镜像、IaC、集群漏洞扫描，Harbor 内置集成 |

```bash
# 用 kube-score 扫描本仓库原创清单
kube-score score network/**/*.yaml storage/**/*.yaml apps/harbor/*.yaml
```

## 7. 学习与练手

| 资源 | 说明 |
| --- | --- |
| [Kubernetes 官方教程](https://kubernetes.io/zh-cn/docs/tutorials/) | 中文文档完善，从 Pod 到 StatefulSet |
| [Kubernetes the Hard Way](https://github.com/kelseyhightower/kubernetes-the-hard-way) | Kelsey Hightower 的手搓集群教程，不用任何安装器 |
| [Killercoda](https://killercoda.com) | 浏览器内免费交互实验环境，含大量 CKA/CKS 场景 |
| [Play with Kubernetes](https://labs.play-with-k8s.com) | 免费临时集群，4 小时有效 |
| [The Illustrated Children's Guide to Kubernetes](https://www.cncf.io/phippy/) | 童话绘本讲 K8s，主角是 PHP 应用长颈鹿 Phippy |
| [Kubernetes Failure Stories](https://k8s.af) | 各大公司踩坑复盘合集，读完少走弯路 |
| Kubernetes 纪录片 | Honeypot 2022 年出品，两集讲述 K8s 从 Google 内部到开源的历程，YouTube 可看 |

## 8. 认证与 Kubestronaut

CNCF 和 Linux Foundation 提供 5 门 Kubernetes 相关认证：

| 认证 | 类型 | 侧重 |
| --- | --- | --- |
| KCNA | 选择题 | 云原生入门概念 |
| KCSA | 选择题 | 云原生安全入门 |
| CKAD | 实操 | 应用开发与部署 |
| CKA | 实操 | 集群管理与排障 |
| CKS | 实操 | 集群安全（需先持有 CKA） |

- **Kubestronaut**：同时持有以上 5 门有效认证即可获得称号，CNCF 会寄出专属 Kubestronaut 夹克，还有活动折扣等福利。
- **Golden Kubestronaut**：在此基础上拿下 CNCF 全部认证外加 LFCS，属于终极成就。
- 详情：https://www.cncf.io/training/kubestronaut/

> 本仓库的 Traefik / MetalLB / NFS / RBAC 实践正好覆盖 CKA 的网络、存储、排障考点。

## 9. 冷知识与社区文化

- **名字**：Kubernetes 来自希腊语 κυβερνήτης，意为“舵手 / 领航员”，所以 logo 是船舵。
- **K8s**：K 和 s 之间正好 8 个字母，属于 numeronym（同类还有 i18n、a11y）。
- **七根辐条**：项目早期内部代号 *Project Seven*，致敬《星际迷航》里从博格（Borg）中解放的角色 Seven of Nine；而 Borg 正是 Google 内部的集群管理系统，K8s 的思想前身。
- **生日**：2014 年 6 月首次在 GitHub 提交，2015 年 7 月发布 v1.0 并捐给新成立的 CNCF；2024 年社区以 “KuberTENes” 庆祝十周年。
- **kubectl 怎么读**：kube-control、kube-C-T-L、kube-cuddle……社区争论至今没有定论。
- **版本代号与 Logo**：每个小版本都有主题名和专属 Logo，可在 [kubernetes.io/blog](https://kubernetes.io/blog/) 的发布公告里找到。
- **Phippy and Friends**：Phippy（长颈鹿）、Captain Kube、Goldie（地鼠）、Zee 等角色由 Deis/Microsoft 创作，后来捐赠给 CNCF，成为社区吉祥物。

## 10. 周边好物

| 周边 | 哪里有 |
| --- | --- |
| K8s / CNCF 贴纸、T 恤、马克杯 | [CNCF Store](https://store.cncf.io) |
| Phippy 系列毛绒玩具与绘本 | CNCF Store、KubeCon 现场 |
| Kubestronaut 夹克 | 集齐 5 门认证后由 CNCF 寄送 |
| KubeCon 限定 T 恤、项目贴纸墙 | KubeCon + CloudNativeCon（北美 / 欧洲 / 中国 / 日本 / 印度） |
| 本地 Meetup 周边 | [Kubernetes Community Days](https://community.cncf.io/kubernetes-community-days/about-kcd/)、CNCF 社区活动 |

> 小建议：给自己的家用集群节点贴上对应项目贴纸（MetalLB、Traefik、Harbor、Prometheus 都有官方贴纸），机柜颜值立刻提升。

## 11. kubectl 小彩蛋

```bash
kubectl explain deployment.spec.strategy --recursive   # 不用查文档也能看字段
kubectl api-resources --verbs=list -o name             # 列出集群支持的所有资源
kubectl get --raw /readyz?verbose                      # 直接看 API Server 健康检查
kubectl debug -it pod/x --image=busybox --target=app   # 临时容器调试，不重启 Pod
kubectl get events -A --sort-by=.lastTimestamp         # 按时间看全集群事件
kubectl get pods -A --field-selector=status.phase!=Running   # 找出所有不健康 Pod
kubectl top pod -A --sort-by=memory | head             # 内存大户排行（需 metrics-server）
```
