# 第一部分 · 基础与集群

> 这一篇只解决一个问题：让你拥有一个可以反复销毁、重建的 Kubernetes 实验集群，并能把第一个应用完整部署上去。它是后面所有章节的地基。

**LEVEL 01 · 入门 · 建议 3–5 天**

```{rubric} 本篇定位
```

从零开始，不假设你已经用过 Kubernetes。先选环境、做系统预检，再用 kubeadm 拉起控制平面与工作节点；装好 CNI 后，用一个 Deployment + Service + Ingress 的应用验证集群真的可用。

这一篇不追求覆盖所有对象，只要求你建立三件事：节点为什么会 `NotReady`、Pod 为什么会 `Pending`、以及如何用 `kubectl` 收集证据。

```{rubric} 学完你能
```

- 独立完成三节点集群的安装、验收与重置
- 解释 kubeadm 初始化参数与 CNI 的关系
- 用 Deployment、Service、Ingress 部署并暴露一个应用
- 完成一次滚动更新与失败回滚
- 用 `get / describe / logs / exec` 定位常见启动故障

```{rubric} 前置条件
```

- Linux 基础：`systemctl`、`journalctl`、SSH、文本编辑
- 网络基础：IP、子网、路由、NAT、DNS
- 能读写 YAML，理解缩进、列表与映射

```{rubric} 学习顺序
```

1. **学习路线**：先看整体路径与验收标准，不要急着敲命令。
2. **环境与工具**：完成所有节点的预检，尤其是 swap、内核模块、时间同步。
3. **集群部署**：三选一安装 CNI，完成 8 项验收。
4. **第一个应用**：把 Deployment → Service → Ingress 的链路跑通，再做一次失败回滚。

```{rubric} 本篇章节
```

```{toctree}
:maxdepth: 1

start/index
start/environment
start/cluster-install
start/first-app
```
