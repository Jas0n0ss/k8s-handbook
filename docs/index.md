---
layout: home

hero:
  name: K8s 学习手册
  text: 从一台机器到一个生产级集群
  tagline: 中文 Kubernetes 动手手册。每章都有可复制的 YAML、命令和预期输出，配套清单放在仓库 labs/ 目录，克隆即用。
  actions:
    - theme: brand
      text: 开始学习
      link: /start/
    - theme: alt
      text: 动手路线
      link: /start/hands-on-path
    - theme: alt
      text: 部署一个集群
      link: /start/install/

features:
  - title: L1 · 入门与集群
    details: 系统基础、学习路线、环境预检，kubeadm 手动搭建 HA，对比 Kubespray、RKE2、k3s、Talos、Cluster API，升级与 etcd 备份。
    link: /part1
    linkText: 进入第一阶段
  - title: L2 · 核心与平台
    details: 核心对象与资源模型，Pod、工作负载、StatefulSet、配置、存储、网络、安全；再接入调度、入口、监控、备份与集群管理。
    link: /part2
    linkText: 进入第二阶段
  - title: L3 · 交付与实战
    details: Helm、Kustomize、Jenkins、GitLab、DevOps、GitOps，加上 WordPress、Gitea、Ghost、Nextcloud、微服务、生产级全链路、私有云与 20 组 Homelab 自托管应用。
    link: /part4
    linkText: 进入第三阶段
  - title: L4 · 技术栈进阶
    details: 运行时、Service Mesh、数据 Operator、可观测性与追踪、安全与策略、伸缩与平台工程、Serverless 与 AI，以及 AKS / Terraform / Azure DevOps。
    link: /tech/stack
    linkText: 技术栈总览
  - title: L5 · 附录与速查
    details: 命令速查、排错手册、运维工具箱、术语表、K8s 周边大全与实验环境约定。
    link: /part5
    linkText: 打开附录
---

## 如何使用本手册

1. **按层推进**：先完成第一阶段，确保有一个可以反复重建的集群；再进入核心与平台。每个模块开头列出层级、难度、预计时间和前置条件。
2. **动手验证**：每个实验都给出完整 YAML、命令和预期输出，同样的文件放在仓库 [`labs/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs) 目录。不要只看，至少完整跑一遍。
3. **用故障复盘**：每章末尾有排错表和进阶挑战。主动制造一次失败，再用证据把它修好。

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs
```

## 阅读约定

- **层级标记**：`L1`–`L5` 对应学习路径的五个阶段；技术栈进阶文章沿用 `L3`/`L4`/`L5` 标注。
- **章节编号**：左侧目录的 `1.1` 表示第 1 阶段第 1 个模块，`1.1.1` 表示该模块下的文章。例如 `3.5.1` 是「交付与实战 → 生产级全链路」的第一篇。
- **实验环境**：IP 规划、域名和安装顺序统一见 [实验环境约定](/appendix/lab-environment)。
- **原书对照**：融合《Kubernetes 进阶实战（第 2 版）》16 章体系，逐章对应见 [原书章节映射](/appendix/book-map)。
