# 全链路平台实战：代码到告警的完整闭环

对应文章：[生产级全链路实战](/delivery/fullstack/)

一套可以照着敲完的演示：四个服务（Java / Go / Rust）、GitLab 代码仓库、Tekton 流水线、Harbor 镜像仓库、Argo CD GitOps、MetalLB + Higress 入口、Istio 服务网格、Nacos 注册配置、MySQL / Redis / Kafka / RabbitMQ / Longhorn、OpenTelemetry + Prometheus + Loki + Tempo + Grafana + Alertmanager。

## 目录

```text
services/            四个服务源码（order Java、payment Go、inventory Rust、web Go）
  order-service/       Spring Boot 3.3 + Nacos + MySQL + Kafka，下单与补偿事务
  payment-service/     Go + Redis 幂等扣款
  inventory-service/   Rust + axum 库存预占
  web/                 静态商城页，纯 Go，无外部依赖
ci/
  tekton/              Task、Pipeline、Trigger、RBAC（主实现）
  gitlab/              GitLab CI 等价实现（对照）
  sonar/               SonarQube 扫描参数
  scripts/             更新部署仓库 tag 的脚本
gitops/
  argocd/              App of Apps 根应用与环境 Application
  shop-deploy/         部署仓库内容：Kustomize base + dev/staging/prod overlay
platform/
  metallb/             IP 地址池
  higress/             Gateway API / Ingress、鉴权、限流
  istio/               mTLS、灰度、熔断、授权策略
  nacos/               Nacos 集群、命名空间与配置初始化
  gitlab/              代码仓库（复用 GitLab 章节的 Omnibus 清单）
  harbor/              项目与机器人账号初始化
data/
  mysql/               InnoDB Cluster（Nacos 与业务共用）
  redis/               RedisFailover（缓存与幂等）
  kafka/               Strimzi KRaft 集群与 order-events topic
  rabbitmq/            RabbitMQ Cluster Operator
  longhorn/            分布式存储 values
hardening/
  secrets/             External Secrets + Vault
  oidc/                Dex IdP + Higress OIDC 配置
  supply-chain/        Cosign 签名 + Kyverno 验签
  resilience/          Chaos Mesh + k6 + 备份恢复
observability/
  otel/                Collector：网关（trace/metric）+ DaemonSet（日志）
  prometheus/          kube-prometheus-stack values 与 SLO 规则
  loki/  tempo/       日志与链路后端
  grafana/             数据源与大盘
  alertmanager/        告警路由 + 飞书桥接
  tracing/             全链路 trace 验证脚本（trace-demo.sh）
scripts/               安装、验收、冒烟、清理
```

## 约定

| 项 | 值 |
| --- | --- |
| 节点 | `192.168.2.11-13`，Kubernetes 1.30+ |
| MetalLB 池 | `192.168.2.210-250`，Higress 取 `192.168.2.220` |
| 入站域名 | `shop.home.arpa`、`grafana.home.arpa`、`argocd.home.arpa`、`nacos.home.arpa`、`harbor.home.arpa`、`gitlab.home.arpa`、`sonar.home.arpa` |
| 镜像 | `harbor.home.arpa/shop/<服务>:<git-sha>` |
| 命名空间 | `shop`（业务）、`nacos`、`data`、`observability`、`argocd`、`tekton-pipelines`（Tekton 控制器）、`shop-pipelines`（流水线）、`gitlab`、`harbor`、`higress-system`、`istio-system` |
| 服务端口 | 全部 `8080`，网关只按 Service 名路由 |
| 数据库 | MySQL `shop-mysql-primary.data.svc:3306`，库 `shop` 与 `nacos` |
| Redis | `rfs-shop-redis.data.svc:26379`（Sentinel） |
| Kafka | `shop-kafka-kafka-bootstrap.data.svc:9092` |
| Nacos | `nacos.nacos.svc:8848`，命名空间 `shop` |
| OTLP | `otel-collector.observability.svc:4317`（gRPC）/ `4318`（HTTP） |

服务接口一致：`GET /healthz`、`GET /readyz`、`GET /metrics`。

## 快速开始

完整平台（多节点）按文章顺序执行，或：

```bash
cd labs/delivery/fullstack
./scripts/bootstrap.sh all            # 平台 → 数据 → Sonar → 可观测 → 镜像 → CI → 应用 → GitOps
./scripts/smoke.sh                    # 下单、幂等、库存、限流
./scripts/networkpolicy-test.sh       # kind + Calico 实测默认拒绝/跨命名空间/探针
make e2e-kind                         # kind：MySQL/Redis/Nacos/Kafka + 四服务 + outbox->Kafka
```

首次会构建四个服务镜像和飞书桥接镜像，并把 `:bootstrap` / `:1.0.0` 推到 Harbor；没有资源跑 Sonar 时用 `INSTALL_SONAR=false`，已有镜像时用 `SKIP_IMAGES=true`。

只在本机 kind 上跑业务链路（不含 GitLab/Tekton/Argo CD）：

```bash
./scripts/local-kind.sh up            # 建 kind、装 Nacos/MySQL/Redis、构建并加载镜像
./scripts/local-kind.sh test          # 下单成功 + 幂等重放 + 库存不足 + 参数校验
./scripts/local-kind.sh down
```

## 先决条件

- `kubectl`、`helm` 3.14+、`kustomize`（或 `kubectl kustomize`）、`docker`、`kind`（本地轨道）
- 默认 StorageClass（Longhorn 或 local-path），至少 4 核 8G 的**单节点**只够本地轨道
- 完整平台建议 3 节点 × 8 核 32G；第 1 篇有资源预算表
- 域名在 `/etc/hosts` 指向 `192.168.2.220`

## 验证边界

仓库里的清单以「可读、可改、可验证」为目标：所有 YAML 通过 `kubectl kustomize` 渲染，Go/Rust 服务通过 `go test` / `cargo test`，Java 服务通过 Maven + Testcontainers（真实 MySQL 8.4 + Kafka 3.9）验证 Flyway、`FOR UPDATE SKIP LOCKED` 与 outbox 投递。NetworkPolicy 在 kind + Calico 上实测；GitHub Actions 的 `E2E Kind` 在 kind 里跑通下单、幂等、库存不足与 outbox→Kafka。没有在真实多节点集群上跑完整链路的部分，文中会标注「未验证」，不写成已验证。

## 清理

```bash
./scripts/bootstrap.sh --delete
```

会删除 `shop`、`observability`、`nacos`、`data` 四个命名空间。平台组件（Tekton、Argo CD、Harbor、GitLab、Higress、Istio、Sonar）默认保留，避免误删镜像与代码仓库。
