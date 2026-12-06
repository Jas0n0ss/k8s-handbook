# 第四部分 · 技术栈进阶

> 前三部分让你能部署、运营并交付一个集群。这一篇按技术域深入：运行时、网络与服务网格、有状态数据、可观测性、安全与策略、伸缩与平台工程、Serverless 与 AI，以及公有云上的 AKS。每个技术域先给选型，再给可复现的实验。

**LEVEL 04 · 进阶 · 按需选读**

## 本篇定位

这一部分不要求顺序阅读。先从 [技术栈总览](tech/stack) 的全景图找到你要解决的问题，再进入对应技术域。每个技术域的首页回答「有哪些选项、怎么选」，子章节给出完整的安装、验证与故障演练。

## 学完你能

- 在 containerd、CRI-O 与各类发行版之间做选型，理解 CRI 的边界
- 判断是否需要服务网格，并在 Istio、Linkerd、Cilium Mesh 之间取舍
- 用 Operator 运行 PostgreSQL、Kafka、Redis 等有状态服务
- 用 OpenTelemetry 建立链路追踪，并据此定义 SLO
- 用原生准入策略、Kyverno、Trivy Operator 与 eBPF 检测构建纵深防御
- 用 HPA、KEDA、Karpenter 做弹性伸缩，开发一个可升级的 Operator
- 用 DRA、GPU Operator、Kueue 调度 AI/GPU 工作负载
- 用 Terraform 管理 AKS，并接入 Azure DevOps 流水线
- 用 Terraform 管理 EKS，配置 Karpenter、ALB 入口与 Pod Identity，并用 GitHub Actions + OIDC 交付

## 前置条件

- 完成第二部分，理解调度、网络、存储与 RBAC
- 有一个可以随时重建的实验集群（kind 或 [一键创建的实验 VM](start/install/virtualization)）
- 熟悉 Helm 与 Kustomize（见第三部分）

## 本篇章节

- [技术栈总览](tech/stack)
- [集群与运行时](tech/runtime)
  - [发行版、CRI 与本地集群](tech/runtime-cri)
- [网络与 Service Mesh](tech/networking)
  - [Service Mesh：Istio、Linkerd 与 Cilium Mesh](tech/service-mesh)
  - [Istio：流量、身份与可观测性](tech/istio)
- [存储与数据](tech/storage)
  - [有状态服务 Operator：PostgreSQL、Kafka 与 Redis](tech/data-operators)
- [可观测性](tech/observability)
  - [链路追踪与 SLO：OpenTelemetry、Tempo 与 Jaeger](tech/tracing)
- [安全与策略](tech/security)
  - [策略、密钥与供应链安全](tech/policy-secrets)
  - [原生准入策略：ValidatingAdmissionPolicy 与 MutatingAdmissionPolicy](tech/admission-policy)
  - [Kyverno：策略即代码](tech/kyverno-lab)
  - [Trivy Operator：持续安全扫描](tech/trivy-operator)
  - [运行时安全：seccomp、AppArmor 与 eBPF 检测](tech/runtime-security)
- [伸缩与平台工程](tech/scaling-platform)
  - [自动伸缩与批处理调度：HPA、KEDA、Karpenter 与 Volcano](tech/autoscaler)
  - [Operator 开发：从 CRD 到可升级的控制器](tech/operator-dev)
  - [平台工程与多集群：Crossplane、Backstage 与 vCluster](tech/platform-engineering)
- [Serverless 与 AI](tech/serverless-ai)
  - [Serverless 与 AI/数据栈：Knative、KServe、Ray 与 vLLM](tech/serverless-ai-stack)
  - [AI/GPU 工作负载：DRA、GPU Operator、Kueue 与 LLM 推理](tech/ai-gpu)
- [Azure 与 Terraform](tech/azure)
  - [用 Terraform 管理 AKS](tech/terraform-aks)
  - [AKS 生产化](tech/aks)
  - [Azure DevOps 实战](tech/azure-devops)
- [AWS 与 EKS](tech/aws)
  - [用 Terraform 管理 EKS](tech/terraform-eks)
  - [EKS 生产化](tech/eks)
  - [GitHub Actions 交付到 EKS](tech/eks-github-actions)
