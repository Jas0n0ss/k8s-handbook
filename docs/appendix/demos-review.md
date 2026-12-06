---
level: "L5 · 参考"
difficulty: "全阶段"
duration: "15 分钟"
prereq: "无"
---

# 原有内容审查记录

对仓库中最初手写的文档和清单做了一次逐文件审查（2026-12），并按当前上游版本修正。下表记录发现的问题和处理方式，方便回顾为什么改。

严重程度：**高** = 会导致部署失败或安全风险；**中** = 功能不符合预期；**低** = 过时或不一致。

## 安全

| 严重程度 | 文件 | 问题 | 处理 |
| --- | --- | --- | --- |
| 高 | `apps/harbor/values.yml`、`apps/lunatv/moontv-core.yml` | 同一个真实风格的密码明文提交在公开仓库 | 改为 `ChangeMe-*` 占位；LunaTV 改用 Secret 注入。**该密码仍在 Git 历史中，凡是用过它的地方都应立即更换** |
| 高 | `network/traefik/values.yaml` | 创建了 BasicAuth 中间件，但 Dashboard 的 IngressRoute 没有引用，Dashboard 实际无需登录 | 在 `ingressRoute.dashboard.middlewares` 中挂上 `dashboard-auth` |
| 中 | `rancher/values.yml`、Traefik values | 明文默认密码 | 改为 `ChangeMe-*` 占位 |
| 中 | 全仓库 | 内网域名使用 `*.k8s.io`，这是 Kubernetes 项目的真实公网域名 | 文档中注明风险；Let's Encrypt 无法为其签发证书。建议新环境使用 `home.arpa` 或自有域名 |

## 网络

| 严重程度 | 文件 | 问题 | 处理 |
| --- | --- | --- | --- |
| 高 | `network/README.md` MetalLB 节 | 使用 `config` ConfigMap 配置地址池，v0.13 起已不支持 | 改为 `IPAddressPool` + `L2Advertisement` CRD，版本更新到 v0.16.2 |
| 高 | `network/README.md` Kube-router 节 | 安装地址 `daemonset/kube-router.yaml` 已 404 | 改为 `kubeadm-kuberouter.yaml`，并更正描述（它是 BGP 路由 + 策略 + IPVS 代理，不是负载均衡器） |
| 中 | `network/README.md` Cilium 节 | 描述为 Sidecar 模式；`kubeProxyReplacement=strict` 已废弃 | 更正为 eBPF 无 Sidecar 架构；参数改为 `true` |
| 中 | `network/README.md` Weave 节 | Weave Net 已停止维护、仓库归档 | 标注停止维护，不再给出安装命令 |
| 低 | `network/README.md` | Calico 文档地址和版本过旧；Istio 使用 v1beta1；`[TOC]` 在 GitHub 不渲染 | 更新为 Operator 安装和 v3.33.1；Istio API 改为 v1；去掉 `[TOC]`；新增 CNI 选型表和标准 NetworkPolicy 示例 |
| 中 | `network/metallb/README.md` | 文档中的地址池（10.0.1.x）与 `metallb.yml`（192.168.2.210-250）不一致 | README 改为引用实际文件，补充验证和排障 |
| 低 | `network/metallb/metallb-test.yml` | 使用已弃用的 `spec.loadBalancerIP`；镜像 `latest` | 改用 `metallb.io/loadBalancerIPs` 注解；固定镜像版本 |
| 高 | `network/traefik/values.yaml`、`tls-values.yml` | `service.type`、`logs.*` 在 chart v41+ 被移除，安装直接报 schema 错误 | 改为 `service.spec.type`、`log`、`accessLog` |
| 高 | `network/traefik/tls-values.yml` | Dashboard 通过自建 Service 指向 9000 端口，而 traefik 入口点在 8000，且 Dashboard 只能经 `api@internal` 访问 | 改用 chart 自带的 `ingressRoute.dashboard` + cert-manager Certificate |
| 高 | `network/traefik/setup-traefix.sh` | `--version "^3.0"` 会去找 3.x 版本的 chart（实际为 4x.x）；提示的 30001 端口不存在 | 去掉版本约束、按 LB IP 写 hosts；文件名更正为 `setup-traefik.sh` |
| 中 | `network/traefik/issuer.yaml` | HTTP-01 使用旧字段 `class`；Traefik 未开 Ingress provider 时质询无法完成 | 改为 `ingressClassName`，并注明前置条件 |
| 中 | `network/traefik/whoami.yml` | 注解写成 `traefik.ingress.k8s.io`（应为 `kubernetes.io`）；镜像 `containous/whoami` 已更名 | 修正注解、镜像改为 `traefik/whoami:v1.11.0`，Service 改为 ClusterIP |
| 低 | `network/traefik/pv.yml` | PV 是集群级资源却写了 namespace；PVC 命名空间与 Traefik 不一致 | 删除 PV 的 namespace，PVC 改到 `traefik-system` |

## 存储

| 严重程度 | 文件 | 问题 | 处理 |
| --- | --- | --- | --- |
| 高 | `storage/nfs-provisioner/setup-nfs.sh` | `sudo cat > /etc/exports < EOF` 语法错误（应为 `<<`），且会覆盖整个 exports；路径和网段与文档不一致 | 重写为幂等脚本：追加导出、`exportfs -ra`、放行防火墙 |
| 中 | `storage/nfs-provisioner/README.md` | `sudo echo ... > /etc/exports` 不会以 root 写入；`helm uninstall` 参数错误 | 改用脚本；修正卸载命令；补充客户端依赖和注意事项 |
| 中 | `storage/README.md` | NFS 示例 PVC 未指定 StorageClass；Ceph 直接 apply devel 分支清单且 StorageClass 缺参数；OpenEBS 仓库地址已迁移 | 补 `storageClassName`；改为 Rook 安装；更新 OpenEBS 仓库；Local PV 补充带 nodeAffinity 的 PV 示例 |
| 低 | `storage/local-path-storage/README.md` | 只有一个链接 | 补充安装、验证和适用范围 |

## 平台与应用

| 严重程度 | 文件 | 问题 | 处理 |
| --- | --- | --- | --- |
| 高 | `rancher/values.yml` | 混入了 Traefik 的 `providers` 键和 Rancher 不存在的 `persistence`、`global.cattle.ingress` | 重写为 Rancher 实际支持的键，增加 `tls: external` |
| 中 | `rancher/02-rancher-values.yaml`、`03-traefik-ingressroute.yaml`、`01-nfs-storageclass.yaml` | 与 `values.yml`、`rancher-ingressroute.yaml` 重复；03 的命名空间写成 `rancher-system`；01 与 NFS chart 自带的同名 StorageClass 冲突 | 删除，统一为一套文件 |
| 中 | `rancher/README.md` | 私有 CA 方式缺少 `tls-ca` Secret（`cacerts.pem`）这一步；`Setup.md` 添加 latest 仓库却从 stable 安装 | 补全步骤；`Setup.md` 合并进 README |
| 高 | `apps/harbor/ingressroute-core.yaml` | 引用了不存在的 `serversTransport`；只路由到 harbor-core，Web 界面无法访问 | 改为 `expose.type: clusterIP`，IngressRoute 指向 Harbor 自带的 nginx，并加 HTTP 跳转 |
| 低 | `apps/harbor/middleware-upload.yaml` | buffering 中间件会把镜像层整体缓存，拖慢上传；Traefik 本身不限制请求体 | 删除 |
| 高 | `apps/prometheus/values.yaml` | `prometheusSpec.image` 缩进错误，`repository`/`tag` 落在错误层级；Grafana 使用 `latest` 企业版镜像 | 删除镜像覆盖，交给 chart 管理版本 |
| 高 | `apps/prometheus/alert-rules.yaml` | 缺少 `release` 标签，chart 默认配置下规则不会被加载；CPU 告警把所有节点平均；PodNotReady 会对每个完成的 Job 告警 | 设置选择器、加标签；按节点计算；改为检测 Pending/Unknown/Failed；新增磁盘告警 |
| 中 | `apps/prometheus/README.md`、`setup.md` | release 名一处 `prometheus` 一处 `my-prometheus`，与 IngressRoute 中的 Service 名不匹配 | 统一为 `prometheus`，合并为一个中文 README |
| 中 | `apps/lunatv/moontv-core.yml` | Service 同时是 LoadBalancer 又有 IngressRoute，多占一个 IP；镜像未固定版本 | 改为 ClusterIP；Kvrocks 固定 `2.17.0` |

## 仍需你决定的事项

- **Git 历史中的密码**：已从当前文件移除，但历史提交仍可查到。请更换所有用过该密码的系统。如需彻底清除，可用 `git filter-repo` 重写历史并强制推送。
- **私钥文件**：`rancher/rootCA.key`、`network/traefik/tls.key`、`apps/harbor/harbor.key` 仍在仓库中，如果其中任何一个被真实设备信任，应重新生成。
- **根目录 `cattle-system.json`**：是 Rancher 命名空间的导出快照，与其他内容无关，可以删除。
- **`*.k8s.io` 域名**：合并进手册时已统一替换为 `*.home.arpa`。
