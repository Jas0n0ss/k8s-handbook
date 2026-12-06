# 第三部分 · 交付与实战

> 会装组件，不等于能交付系统。这一篇把 Helm、Kustomize、CI/CD、入口、存储与可观测性组合成一条可重复的交付链路，再用几组真实案例检验你能否把前面的能力串起来。

**LEVEL 03 · 交付 · 建议 3 周**

## 本篇定位

前两部分按「对象」和「组件」组织，这一部分按「交付流程」组织：构建镜像 → 打包清单 → 部署 → 暴露 → 验证 → 回滚。每个案例都要求你先手工跑通，再考虑自动化。

案例的复杂度递增：WordPress 练全对象链路，Homelab 自托管练「长期运营一组应用」，微服务商城练依赖顺序与可观测性，Spring Cloud Alibaba 案例练注册中心与 RPC，私有云案例练从基础设施到应用的完整交付。

## 学完你能

- 用 Helm 把一组 YAML 变成可版本化、可回滚的 Chart
- 用 Kustomize 的 base/overlay 管理多环境差异
- 在 Kubernetes 上部署 Jenkins 或 GitLab，并跑通一条流水线
- 按依赖顺序部署 WordPress 与微服务商城
- 用 SkyWalking、Prometheus 与日志系统定位跨服务问题
- 从 OpenStack 虚拟机开始搭建一套私有云实验环境
- 在没有 Homelab 硬件的条件下，用 kind/k3s 或现有集群部署 20 组自托管应用，并用 Argo CD 管住它们

## 前置条件

- 完成第二部分，集群具备 Ingress、StorageClass 与监控
- 会写基础 Dockerfile，理解镜像 tag 与仓库
- 能读懂 Deployment、StatefulSet、PVC 与 Service 的清单

## 学习顺序

1. **Helm 与 Kustomize**：先把清单模板化、可复用，后面所有部署都会用到。
2. **Jenkins / GitLab**：选一个 CI 工具跑通构建与部署。
3. **WordPress**：最小的全对象案例，验证存储与入口。
4. **微服务商城**：多组件依赖与链路追踪。
5. **Spring Cloud Alibaba**：Nacos 注册/配置与 Dubbo RPC。
6. **Homelab 自托管**：按底座 → 数据 → 监控 → AI 的顺序装一组应用，最后交给 GitOps。
7. **私有云案例**：把主机、集群、平台、应用串成一条完整链路。

## 本篇章节

- [应用交付与实战](delivery/)
- [Helm 与包管理](delivery/helm)
- [Kustomize 声明式应用管理](delivery/kustomize)
- [Jenkins 流水线](delivery/jenkins)
- [GitLab 平台部署](delivery/gitlab)
- [DevOps 工程体系](devops/)
  - [CI/CD 流水线](devops/ci-cd)
  - [基础设施即代码](devops/iac)
  - [Terraform 工程实践](devops/terraform)
  - [Ansible 配置管理](devops/ansible)
  - [发布与变更](devops/release)
  - [SRE 与事件响应](devops/sre)
  - [供应链安全](devops/supply-chain)
  - [平台工程](devops/platform)
  - [端到端交付实战](devops/golden-path)
- [GitOps 与 Argo CD](tech/delivery)
  - [GitOps 与渐进式发布](tech/gitops)
  - [Argo CD：用 Git 管理集群](tech/argocd-lab)
- [生产级全链路实战](delivery/fullstack/)
  - [代码仓库与 Webhook](delivery/fullstack/repos)
  - [CI 流水线](delivery/fullstack/ci)
  - [GitOps 与渐进式发布](delivery/fullstack/gitops)
  - [入口网关](delivery/fullstack/gateway)
  - [服务网格与 Nacos](delivery/fullstack/mesh)
  - [数据与存储](delivery/fullstack/data)
  - [可观测与告警](delivery/fullstack/observability)
  - [部署、验收与故障演练](delivery/fullstack/runbook)
  - [密钥与身份](delivery/fullstack/secrets-oidc)
  - [供应链签名与准入](delivery/fullstack/supply-chain)
  - [韧性验证](delivery/fullstack/resilience)
  - [全链路追踪](delivery/fullstack/tracing)
- [传统应用](delivery/wordpress)
  - [Gitea：把 Git 服务搬回集群](delivery/gitea)
  - [Ghost：单容器博客与内容订阅](delivery/ghost)
  - [Nextcloud：自建网盘、日历与协作](delivery/nextcloud)
  - [MoonTV Plus：自托管影视聚合](delivery/moontvplus)
- [Homelab 自托管](homelab/index)
  - [AI 与自动化](homelab/ai)
  - [影音、相册与文档](homelab/media)
  - [面板与监控](homelab/observability)
  - [网络、安全与身份](homelab/network)
  - [工具箱](homelab/toolbox)
  - [用 GitOps 管住它们](homelab/gitops)
- [微服务](delivery/microservices)
  - [Spring Cloud Alibaba 微服务实战：Nacos + Dubbo](delivery/alibaba-microservices)
- [平台化案例](delivery/private-cloud)
  - [集群面板：Headlamp 与 Kuboard](delivery/dashboards)
