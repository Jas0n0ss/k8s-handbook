# 第二部分 · 核心对象

> 集群能启动，不等于你会用 Kubernetes。这一篇拆开 API Server、控制器与 kubelet 的协作方式，再逐个掌握 Pod、工作负载、配置、存储、网络与安全这六类核心对象。

**LEVEL 02 · 核心 · 建议 2 周**

```{rubric} 本篇定位
```

第一部分让你「有一个集群」，这一部分让你「看懂集群里发生了什么」。所有章节都围绕同一个心智模型：你提交期望状态，控制器不断把实际状态收敛到期望状态。

每学完一个对象，都要能回答三个问题：它解决什么问题、控制器会做什么、失败时先看哪里。

```{rubric} 学完你能
```

- 画出一次 `kubectl apply` 从 API Server 到 kubelet 的完整路径
- 解释 Pod 生命周期、探针、QoS 与安全上下文
- 选择正确的 Deployment / StatefulSet / DaemonSet / Job
- 设计 ConfigMap、Secret 与 PVC 的挂载方式
- 解释 Service、Endpoints、CoreDNS 与 NetworkPolicy 的关系
- 用 RBAC 与 Pod Security Standards 做最小权限控制

```{rubric} 前置条件
```

- 完成第一部分，集群至少 3 个节点且全部 `Ready`
- 能独立部署 Deployment 与 Service
- 理解 YAML 中的 `spec` 与 `status` 的区别

```{rubric} 学习顺序
```

1. **架构与对象模型**：先建立控制器与声明式 API 的整体视角。
2. **Pod 与工作负载**：从最小单元到控制器，理解副本与发布。
3. **配置、存储、网络**：按「应用需要什么」的顺序展开。
4. **认证与安全**：最后收口权限与隔离，避免前面实验留下过宽权限。

```{rubric} 本篇章节
```

```{toctree}
:maxdepth: 1

core/index
core/pod
core/workloads
core/config
core/storage
core/network
core/security
```
