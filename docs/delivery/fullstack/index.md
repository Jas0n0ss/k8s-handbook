---
level: "L4 · 实战"
difficulty: "实战"
duration: "120 分钟"
prereq: "Helm、Kustomize、Ingress、Prometheus、Git 基础"
---

# 生产级全链路实战：从 Git Push 到告警闭环

> 前面每一章都在解决一个点：怎么装 Harbor、怎么配 Istio、怎么让 Argo CD 同步。这一章把它们接成一条线——代码提交后自动构建、扫描、推镜像、更新部署仓库，Argo CD 同步到集群，流量经 MetalLB 和 Higress 进来，Istio 管住东西向，Nacos 管配置与注册，最后指标、日志、链路汇到 Grafana，异常经 Alertmanager 推到飞书。四个服务分别用 Java、Go、Rust 写，任何一环断掉，你都能从本文找到定位命令。

## 你将学到

- 一套可落地的目录与仓库拆分：代码仓库、部署仓库、镜像仓库各自负责什么
- Tekton 流水线如何做到「构建一次、按 digest/tag 晋级」，以及为什么镜像 tag 要用 commit SHA
- Argo CD 的 App of Apps、Kustomize overlay、sync wave，以及和 Argo Rollouts 共存时的 `ignoreDifferences`
- Higress 做南北向、Istio 做东西向时，鉴权、限流、灰度分别该落在哪一层
- Nacos 与 Kubernetes Service 双发现并存的边界，避免「网关绕过网格」这类常见架构坑
- OTel → Tempo/Prometheus/Loki → Grafana → Alertmanager → 飞书的完整采集与告警链路
- 五类故障演练：库存不足、支付拒绝、Pod 被杀、灰度指标不达标、入口限流

## 为什么需要它

单点组件的教程有一个共同问题：**每一步都对，连起来就不通**。最常见的是三类断裂：

1. **制品断裂**：CI 构建了 `latest`，部署仓库写的却是另一个 tag，回滚时找不到对应镜像。
2. **网络断裂**：Ingress 直接打到 Pod IP，绕过了 Istio；灰度规则写了却完全不生效。
3. **观测断裂**：应用开了 OTLP，Collector 却没配导出；Grafana 有面板，告警却没人收到。

这套实战用一条固定的请求链路把这些断裂点暴露出来，并要求每一步都有可验证的输出，而不是「看起来跑起来了」。

## 目标架构

一条请求要经过交付、请求、数据、观测四段。下面四张图分别看一段，最后再拼起来。

### 交付链

```mermaid
%% title: 交付链：从 git push 到集群
flowchart TD
  dev(["开发者<br/>git push"]):::external
  gitlab["GitLab<br/>代码仓库"]:::backend
  tekton["Tekton<br/>测试 · Sonar · 构建"]:::cloud
  trivy["Trivy<br/>漏洞 / SBOM"]:::security
  harbor[("Harbor<br/>镜像 + digest")]:::database
  deploy[("shop-deploy<br/>GitOps 仓库")]:::database
  argo["Argo CD<br/>App of Apps"]:::cloud
  k8s["Kubernetes<br/>shop 命名空间"]:::cloud

  dev -->|"git push"| gitlab
  gitlab -->|"webhook"| tekton
  tekton --> trivy
  tekton --> harbor
  tekton -->|"更新 tag"| deploy
  deploy --> argo
  argo --> k8s
```

### 运行态：请求链

```mermaid
%% title: 运行态：外部请求到订单
flowchart TD
  user(["外部流量"]):::external
  metallb["MetalLB<br/>192.168.2.220"]:::frontend
  higress["Higress<br/>TLS · 鉴权 · 限流"]:::security
  web["web · Go BFF"]:::frontend
  order["order · Java"]:::backend
  pay["payment · Go"]:::backend
  inv["inventory · Rust"]:::backend

  user --> metallb
  metallb --> higress
  higress --> web
  web -->|"mTLS"| order
  order --> pay
  order --> inv
```

### 运行态：数据依赖

```mermaid
%% title: 运行态：订单的数据与注册依赖
flowchart TD
  order["order · Java"]:::backend
  pay["payment · Go"]:::backend
  inv["inventory · Rust"]:::backend
  mysql[("MySQL")]:::database
  kafka[("Kafka")]:::messagebus
  redis[("Redis")]:::database
  nacos["Nacos 集群"]:::cloud

  order --> mysql
  order -->|"事件"| kafka
  pay --> redis
  inv --> redis
  order -.->|"注册 / 配置"| nacos
  pay -.->|"注册 / 配置"| nacos
  inv -.->|"注册 / 配置"| nacos
```

### 观测链

```mermaid
%% title: 观测链：三条数据流汇到 Grafana
flowchart TD
  app["四个服务<br/>OTLP + /metrics"]:::backend
  pods["Pod 日志<br/>/var/log/pods"]:::cloud
  col["OTel Collector<br/>4317/4318"]:::messagebus
  ds["OTel Collector<br/>DaemonSet"]:::messagebus
  prom["Prometheus"]:::backend
  tempo["Tempo"]:::backend
  loki["Loki"]:::backend
  graf["Grafana"]:::frontend
  am["Alertmanager"]:::security
  bridge["feishu-bridge"]:::security
  feishu(["飞书 / 钉钉 / 邮件"]):::external

  app -->|"traces"| col
  app -.->|"scrape"| prom
  col -->|"traces"| tempo
  col -->|"metrics"| prom
  pods --> ds
  ds --> loki
  prom --> graf
  tempo --> graf
  loki --> graf
  prom --> am
  am --> bridge
  bridge --> feishu
```

> 图：四张图拼起来就是全链路。注意 Higress 与 Istio 的分工：Higress 在网格外负责北向，istiod 只管 `shop` 内的 sidecar。

## 组件与版本

| 层 | 组件 | 本文版本 | 作用 |
| --- | --- | --- | --- |
| 代码 | GitLab CE（Omnibus） | 19.5 | 仓库、Webhook、评审 |
| CI | Tekton Pipelines / Triggers | v1（latest） | 任务编排、事件触发 |
| 质量 | SonarQube Community | 25.x | 质量门禁 |
| 安全 | Trivy | 0.77.0 | 镜像漏洞与 SBOM |
| 镜像 | Harbor | 2.15.x | 私有仓库、机器人账号 |
| CD | Argo CD / Rollouts | 3.6.x / 1.9.x | GitOps 与渐进式发布 |
| 入口 | MetalLB | 0.16.2 | 裸金属 LoadBalancer |
| 网关 | Higress | 2.2.x | TLS、鉴权、限流、边缘灰度 |
| 网格 | Istio | 1.32.x | mTLS、重试、熔断、按权重灰度 |
| 注册/配置 | Nacos | 2.5.5 | 服务注册、动态配置 |
| 数据 | MySQL 8.4 / Redis 7.4 / Kafka 4.0 / RabbitMQ 4.x | — | 事务、缓存、事件、队列 |
| 存储 | Longhorn | 1.13.x | 分布式块存储 |
| 观测 | OTel Collector / Prometheus / Loki / Tempo / Grafana | 0.166 / 94.x / 3.7 / 3.1 / 12.x | 指标、日志、链路、告警 |

版本会变，清单里尽量只依赖稳定 API；升级前先看对应项目的 release notes，尤其是 Tekton 与 Istio 的 CRD 版本。

## 四个服务

| 服务 | 语言 | 端口 | 职责 | 依赖 |
| --- | --- | --- | --- | --- |
| `web` | Go | 8080 | 静态页面 + `/api` 反向代理，保证同源 | order-service |
| `order-service` | Java 21 / Spring Boot 3.3 | 8080 | 下单编排、补偿、幂等落库、发事件 | MySQL、Kafka、Nacos、payment、inventory |
| `payment-service` | Go 1.26 | 8080 | 幂等扣款、随机失败注入 | Redis、Nacos |
| `inventory-service` | Rust 1.97 / axum | 8080 | 库存预占与释放（Redis 原子扣减） | Nacos、Redis |

统一接口：`GET /healthz`、`GET /readyz`、`GET /metrics`。下单接口：

```bash
curl -X POST http://shop.home.arpa/api/orders \
  -H 'Content-Type: application/json' \
  -d '{"sku":"SKU-001","qty":1,"amount":299.00}'
```

预期：

```json
{"id":"6f1c...","sku":"SKU-001","qty":1,"amount":299.00,"currency":"CNY","status":"CONFIRMED","paymentTxId":"tx-9a3f..."}
```

## 资源预算

完整链路对资源并不客气。按三节点估算：

| 组件 | 请求 | 说明 |
| --- | --- | --- |
| Harbor + Tekton + Sonar | 4C / 8G | 构建时峰值更高 |
| GitLab | 4C / 8G | Omnibus 自带 PostgreSQL、Redis，建议独立节点 |
| Argo CD + Rollouts | 1C / 2G | 单副本即可 |
| Istio + Higress | 2C / 3G | 两个控制面，注意别混淆 |
| Nacos 3 副本 | 1.5C / 3G | JVM 堆 768M |
| MySQL 3 副本 + Router | 3C / 6G | 数据盘 20G×3 |
| Redis / Kafka / RabbitMQ | 3C / 6G | Kafka 3 节点最吃盘 |
| 可观测性 | 4C / 8G | Prometheus 50G 盘 |
| 应用 4 服务 | 2C / 3G | 含 sidecar |

**最小可跑**：3 节点 × 8C/32G、Longhorn 每节点 100G。**只体验业务链路**：单节点 8C/16G 用 [kind 精简轨道](#两条轨道) 即可。

## 两条轨道

| 轨道 | 包含 | 启动方式 | 适合 |
| --- | --- | --- | --- |
| 完整平台 | 全部组件（含 Sonar、metrics-server、首次镜像） | `./scripts/bootstrap.sh all` | 三节点实验集群 |
| 本地精简 | MySQL、Redis、Nacos standalone、四个服务 | `./scripts/local-kind.sh up` | 单机验证代码与接口 |

精简轨道没有 GitOps、网格和观测，但能跑通下单、库存不足、支付拒绝三种业务路径：

```bash
cd labs/delivery/fullstack
./scripts/local-kind.sh up
./scripts/local-kind.sh test   # 含幂等重放
```

## 关键取舍

写之前先把几个容易踩的架构选择说清楚，后面的章节会反复引用：

1. **Higress 不做 Istio 的上游发现**。网关按 Kubernetes Service 路由，不直接按 Nacos 实例路由。否则网关拿到 Pod IP 直连，绕过 sidecar，mTLS 和灰度都会失效。Nacos 只负责注册与配置，东西向寻址仍用 Service DNS。
2. **`web` 的 mTLS 是 PERMISSIVE**。Higress 不在网格内，STRICT 会直接拒绝它的明文请求。其余三个服务 STRICT。想要全链路 STRICT，就在 Higress 和 web 之间加 Istio ingress gateway，或给 Higress 配 Istio CA 签发的证书——两种方案的代价在[网格章节](mesh)里算过。
3. **CI 里只有一个特权步骤**：Buildah。它需要 mount 和 chroot。生产应放到专用节点池或集群外 runner，并用 NetworkPolicy 限制出网。
4. **镜像 tag 用 commit SHA，不用 `latest`**。`latest` 让「回滚到上一版」变成猜谜；SHA 可以和 Git 提交一一对应。
5. **Nacos 配置只在启动时读取**（本文的 Go/Rust 实现）。改配置要重启 Pod，这是有意的取舍：动态刷新需要监听长连接和合并策略，属于下一层复杂度。
6. **库存是有状态服务**。库存放在 Redis，用 Lua 脚本做「检查 + 扣减」的原子操作，多副本共享同一份库存；没有配置 `REDIS_ADDR` 时才退回进程内 map，那种模式只能跑单副本。
7. **下单必须幂等**。同一个 `Idempotency-Key` 重复请求返回同一张订单，数据库唯一索引兜住并发。没有它，客户端超时重试会生成新订单并重复扣款，payment 的幂等键救不了服务端换 ID 的情况。
8. **事件用事务性 outbox**。订单确认与事件入队在同一个 MySQL 事务里提交，relay 用 `FOR UPDATE SKIP LOCKED` 抢占、失败指数退避。Kafka 挂掉只会让 `shop_outbox_pending` 上涨，不会让事件消失；代价是至少一次投递，消费端必须幂等。

## 目录与约定

```text
labs/delivery/fullstack/
├── services/       四个服务源码与 Dockerfile
├── ci/             Tekton / GitLab CI / Sonar / 更新部署仓库脚本
├── gitops/         Argo CD 应用与 shop-deploy（Kustomize）
├── platform/       MetalLB / Higress / Istio / Nacos / GitLab / Harbor
├── data/           MySQL / Redis / Kafka / RabbitMQ / Longhorn
├── observability/  OTel / Prometheus / Loki / Tempo / Grafana / 告警
├── local/          kind 精简栈
└── scripts/        bootstrap / verify / smoke / local-kind
```

| 约定 | 值 |
| --- | --- |
| 节点 | `192.168.2.11-13`，Kubernetes 1.30+ |
| MetalLB | `192.168.2.220-230`，Higress 固定 `.220` |
| 域名 | `shop`、`argocd`、`grafana`、`nacos`、`harbor`、`gitlab`、`sonar`.home.arpa |
| 镜像 | `harbor.home.arpa/shop/<service>:<git-sha>` |
| 命名空间 | `shop`、`nacos`、`data`、`observability`、`argocd`、`tekton-pipelines`（Tekton 控制器）、`shop-pipelines`（流水线）等 |

域名先写进 `/etc/hosts`：

```bash
echo "192.168.2.220 shop.home.arpa argocd.home.arpa grafana.home.arpa nacos.home.arpa harbor.home.arpa gitlab.home.arpa sonar.home.arpa" | sudo tee -a /etc/hosts
```

## 章节地图

| 章节 | 解决的问题 | 验收信号 |
| --- | --- | --- |
| [代码仓库与 Webhook](repos) | 代码放哪、提交如何触发流水线 | push 后自动出现 PipelineRun |
| [CI 流水线](ci) | 测试、扫描、构建、推送、更新部署仓库 | Harbor 出现 SHA tag，部署仓库多一个 commit |
| [GitOps 与渐进式发布](gitops) | 集群状态如何只从 Git 收敛 | Argo CD 显示 Synced/Healthy，手工改动被纠正 |
| [入口网关](gateway) | 外部流量如何进来，鉴权限流放哪 | `curl shop.home.arpa` 返回页面，超频返回 429 |
| [服务网格与 Nacos](mesh) | mTLS、灰度、熔断、注册配置 | `istioctl` 显示 STRICT，Rollout 按权重推进 |
| [数据与存储](data) | 有状态组件如何部署与验证 | MySQL/Redis/Kafka 可读写，Pod 重建不丢数据 |
| [可观测与告警](observability) | 指标、日志、链路如何闭环 | Grafana 有曲线，飞书收到告警卡片 |
| [部署与故障演练](runbook) | 从零到验收、五类故障怎么复现 | 五条演练全部通过 |
| [密钥与身份](secrets-oidc) | Secret 不进 Git，入口从共享 Key 升级到 OIDC | Vault 同步 Secret，OIDC 登录成功 |
| [供应链签名与准入](supply-chain) | 镜像签名、SBOM 与 Kyverno 验签 | 未签名镜像被准入拒绝 |
| [韧性验证](resilience) | Chaos Mesh、k6 与备份恢复 | 故障中不雪崩，恢复行数一致 |
| [全链路追踪](tracing) | 浏览器 → 四服务 → Kafka 的同一 trace | Tempo 里四个服务 span 齐全 |

## 与现有章节的关系

- 组件安装细节不重复：[Harbor](/platform/harbor)、[Argo CD](/tech/argocd-lab)、[MetalLB](/platform/metallb)、[Longhorn](/platform/longhorn)、[Prometheus](/platform/prometheus-stack)、[Loki + Alloy](/platform/loki-alloy)。
- 本章只写「把它们接起来时多出来的那部分」：仓库怎么拆、镜像怎么晋级、网关和网格边界、告警怎么落到飞书。
- 如果只想学单个组件，先看对应章节；如果已经会装，直接看[部署与故障演练](runbook)。

## 小结

这套实战的产出一共有九样，缺一不可：

1. 一条从 `git push` 触发、带测试、扫描、签名与准入的流水线；
2. 一个只记录期望状态、能被 Argo CD 收敛的部署仓库；
3. 一条从 MetalLB 到 Higress 再到 sidecar 的、可加密可灰度的流量路径；
4. 一套 MySQL/Redis/Kafka 与 Nacos 的可验证运行态；
5. 一个从指标到飞书的告警闭环；
6. 一套不进 Git 的密钥与可追溯的 OIDC 身份；
7. 一条「构建 → 签名 → 验签准入」的供应链；
8. 一组可重复的混沌、压测与恢复演练；
9. 一条从浏览器到 Kafka 的完整 trace。

下一章从代码仓库开始。先把「提交发生在哪里、谁触发流水线」定下来，后面的自动化才有起点。
