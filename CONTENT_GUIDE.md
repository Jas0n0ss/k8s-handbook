# 内容写作规范（内部）

本文件是给内容作者 / 子代理的写作规范，不进入站点导航。

## 站点定位

面向已经会 Linux 基础命令、想系统掌握 Kubernetes 的工程师。强调三件事：

1. **原理讲清楚**：为什么需要这个对象、控制器如何工作、边界在哪里。
2. **实验可复现**：命令和 YAML 能直接复制，给出预期输出与验证方法。
3. **故障能定位**：每章至少有一张排错表，覆盖常见错误。

不要写成官方文档的翻译，也不要只罗列命令。每节都回答「所以呢？」。

## 页面骨架

````markdown
---
title: 页面标题（与 H1 一致）
description: 一句话 SEO 描述
---

# 页面标题

<p class="chapter-deck">两到三句话说明本章解决什么问题、读完后你能做什么。</p>

<div class="chapter-meta">
  <span>难度 · 进阶</span>
  <span>预计 45 分钟</span>
  <span>前置：Pod 与容器</span>
</div>

## 你将学到

- ...
- ...

## 为什么需要它

（问题背景，2-4 段，可配一个对比表）

## 核心概念

### ...

### ...

```mermaid
flowchart LR
  A[用户] --> B[API Server]
  B --> C[控制器]
  C --> D[Pod]
```

> 图：一句话说明这张图在讲什么。

## 动手实验

!!! example "实验：从零创建一个 ..."

    **目标**：...

    **步骤 1 · 创建清单**

    ```yaml title="demo.yaml"
    apiVersion: ...
    ```

    **步骤 2 · 应用并观察**

    ```bash
    kubectl apply -f demo.yaml
    kubectl get ... -w
    ```

    预期输出：

    ```console
    NAME   READY   STATUS
    demo   1/1     Running
    ```

### 验证清单

- [ ] ...
- [ ] ...

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| ... | ... | ... |

## 进阶挑战

1. ...
2. ...

## 小结

- ...
- ...

## 延伸阅读

- [官方文档](https://kubernetes.io/docs/)
- [原仓库示例](https://github.com/iKubernetes/learning-k8s/tree/master/xxx)
````

## 写作要求

- 简体中文，技术语气，第二人称「你」。避免「本文将」「众所周知」等空话。
- 每页 150–250 行，至少 2 个可运行代码块、1 张表格、1 个 admonition、1 个 Mermaid 图。
- 代码块必须标语言；清单建议加 `title="文件名.yaml"`。
- 命令后的预期输出用 `console` 代码块，不要伪造精确的 IP / 镜像 digest，可用占位符。
- 版本：Kubernetes v1.31 为基线；发现仓库里的旧 API（如 `batch/v1beta1`、`extensions/v1beta1`）要指出并给出现行写法。
- 不要复制原 README 的版权声明、公众号二维码、广告。
- 不要引用本站不存在的图片；需要图就用 Mermaid 或 HTML/CSS 结构。
- 外部链接只放官方文档、GitHub、CNCF 项目站点。原仓库链接统一用：
  `https://github.com/iKubernetes/learning-k8s/tree/master/<目录>`
- 页面之间用相对 `.md` 链接互链，例如 `../core/network.md`、`prometheus.md`。
- 不要修改 `mkdocs.yml`、`docs/index.md`、`docs/stylesheets/`、`docs/overrides/`、其他作者的页面。

## 可用的视觉组件

除了标准 Markdown，还可以用：

```html
<div class="doc-grid">
  <div class="doc-card">
    <h4>标题</h4>
    <p>说明文字。</p>
  </div>
  <div class="doc-card">
    <h4>标题</h4>
    <p>说明文字。</p>
  </div>
</div>
```

```html
<div class="flow">
  <span class="flow__node">客户端</span>
  <span class="flow__arrow">→</span>
  <span class="flow__node flow__node--accent">Ingress</span>
  <span class="flow__arrow">→</span>
  <span class="flow__node">Service</span>
</div>
```

Admonition 类型：`note` `tip` `warning` `danger` `example` `quote` `abstract` `info`。
折叠块用 `??? note "标题"`。

## Mermaid 约定

- 只使用 `flowchart LR/TB`、`sequenceDiagram`、`stateDiagram-v2`。
- 节点文字用中文，但不要包含未转义的括号、引号；需要时用 `["文字"]`。
- 每页最多 2 张图，图下用 `> 图：...` 说明。
- Mermaid 已本地化，不依赖 CDN。

## 各页面必须覆盖的源材料

写作前先读原仓库对应目录的 README 和关键 YAML，命令、镜像、资源名以仓库为准；仓库明显过时的部分要标注「新版写法」。

| 页面 | 必读源材料 |
| --- | --- |
| platform/scheduling | `metrics-server/`、`KEDA/README.md`、`examples/pods/pod-resources-demo.yaml`、`resource-requests-demo.yaml` |
| platform/prometheus | `Prometheus/README.md`、`kube-prometheus/`、`helm-examples/kube-prometheus/` |
| platform/logging | `Loki-Stack/`、`eck-operator/` |
| platform/cni | `Cilium/README.md`、`ProjectCalico/README.md`、`ansible-k8s-install/install-k8s-*.yaml` |
| platform/loadbalancer | `MetalLB/`、`OpenELB/`、`ingress-canary-demo/` |
| platform/storage-addons | `OpenEBS/`、`csi-driver-nfs/`、`MinIO/`、`examples/volumes/` |
| platform/cert-manager | `Cert-Manager/`、`examples/authn_and_authz/certificate-sign-request-demo/` |
| platform/backup | `Velero/`（含 csi-driver-nfs 快照示例） |
| platform/karmada | `Karmada/README.md` 与 6 个 YAML |
| delivery/helm | `helm-examples/` |
| delivery/jenkins | `jenkins/` |
| delivery/gitlab | `gitlab/` |
| delivery/wordpress | `wordpress/`、`examples/wordpress/` |
| delivery/microservices | `Mall-MicroService/` |
| delivery/private-cloud | `MageEdu-Private-Cloud/` |
| delivery/dashboards | `Kuboard/`、`dashboard/` |
| appendix/* | 全站内容，保持交叉引用一致 |
