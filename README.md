# K8s 学习手册

面向工程师的中文 Kubernetes 学习文档：按「学习路径 + 技术栈专题」组织的 Read the Docs 文档。

- **代码仓库**：https://github.com/Jas0n0ss/k8s-handbook
- **在线站点**：https://k8s-handbook.pages.dev/
- **文档框架**：Sphinx + `sphinx-rtd-theme`（Read the Docs 默认主题）
- **部署方式**：Cloudflare Pages，静态构建后上传 `_build/html`
- **图表渲染**：Mermaid 已预渲染为 SVG（`docs/_images/diagrams/`），站点与 GitHub 直接显示；本地 Mermaid 运行时保留在 `docs/_static/mermaid/` 便于重新生成

![K8s 学习手册](docs/_static/screenshots/home.png)

## 文档结构

全书按学习深度分为 5 个层级，并增加 10 个技术专题；共 62 篇正文、15 个一级栏目，融合《Kubernetes 进阶实战（第 2 版）》的 16 章体系。

| 层级 | 篇 | 章节数 | 内容 |
| --- | --- | --- | --- |
| L1 · 入门 | 第一部分 · 基础与集群 | 6 | 系统基础、学习路线、环境、kubeadm 集群、升级维护、第一个应用 |
| L2 · 核心 | 第二部分 · 核心对象 | 9 | 架构、资源模型、Pod、工作负载、StatefulSet、配置、存储、网络、安全 |
| L3 · 平台 | 第三部分 · 平台能力 | 15 | 调度与策略、监控、日志/EFK、CNI、Ingress/Contour、存储/Ceph/Longhorn、证书、备份、扩展、多集群 |
| L4 · 实战 | 第四部分 · 交付与实战 | 9 | Helm、Kustomize、Jenkins、GitLab、WordPress、微服务、私有云 |
| L5 · 参考 | 附录与速查 | 5 | 命令、排错、术语、原书映射、原仓库索引 |

层级关系由 Sphinx `toctree` 强制约束：

```text
index
├── part1  1 基础与集群
│   ├── start/foundation       1.1 系统基础
│   ├── start/index            1.2 学习路线
│   ├── start/cluster-install  1.4 集群部署
│   ├── start/upgrade          1.5 升级与维护
│   └── start/first-app        1.6 第一个应用
├── part2  2 核心对象
├── part3  3 平台能力
├── part4  4 交付与实战
├── tech/stack                 5 技术栈总览
├── devops/index               6 DevOps 工程体系
├── tech/runtime               7 集群与运行时
├── tech/networking            8 网络与 Service Mesh
├── tech/storage               9 存储与数据
├── tech/delivery             10 交付与 GitOps
├── tech/observability        11 可观测性
├── tech/security             12 安全与策略
├── tech/scaling-platform     13 伸缩与平台工程
├── tech/serverless-ai        14 Serverless 与 AI
└── part5                     15 附录与速查
```

技术栈专题与对应深度文章：

| 技术域 | 深度文章 | 入口 |
| --- | --- | --- |
| 技术栈总览 | 运行时、网络、存储、交付、观测、安全、伸缩、平台工程、AI 全景 | [tech/stack](docs/tech/stack.md) |
| DevOps 工程体系 | CI/CD、IaC、发布、SRE、供应链、平台工程、端到端实战 | [devops](docs/devops/index.md) |
| 集群与运行时 | 发行版、CRI、强隔离运行时、本地集群 | [tech/runtime](docs/tech/runtime.md) |
| 网络与 Service Mesh | Gateway API、Istio/Linkerd/Cilium Mesh | [tech/networking](docs/tech/networking.md) |
| 存储与数据 | CloudNativePG、Strimzi、Redis/ES Operator | [tech/storage](docs/tech/storage.md) |
| 交付与 GitOps | Argo CD、Flux、Argo Rollouts/Flagger | [tech/delivery](docs/tech/delivery.md) |
| 可观测性 | OpenTelemetry、Tempo/Jaeger、SLO 告警 | [tech/observability](docs/tech/observability.md) |
| 安全与策略 | Kyverno、ESO/Vault、Cosign、Falco | [tech/security](docs/tech/security.md) |
| 伸缩与平台工程 | VPA/KEDA/Karpenter、Crossplane、vCluster | [tech/scaling-platform](docs/tech/scaling-platform.md) |
| Serverless 与 AI | Knative、KServe、Ray、vLLM | [tech/serverless-ai](docs/tech/serverless-ai.md) |

章节内的 `##` / `###` 会自动编号为 `1.1.1`、`1.1.1.1`，左侧导航与面包屑同步显示层级。

《Kubernetes 进阶实战（第 2 版）》16 章与本站的逐章对应见 [原书章节映射](docs/appendix/book-map.md)。

## 本地构建

需要 Python 3.13+。

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# 构建到 _build/html
sphinx-build -b html -W --keep-going docs _build/html

# 本地预览（Cloudflare 风格的 extensionless URL）
./serve.sh
```

也可以直接运行：

```bash
./build.sh    # 严格构建
./serve.sh    # 构建后启动本地预览
```

## 部署到 Cloudflare Pages

站点使用 Sphinx 构建为静态 HTML，通过 Wrangler 上传到 Cloudflare Pages 项目 `k8s-handbook`。

```bash
export CLOUDFLARE_API_TOKEN=...
export CLOUDFLARE_ACCOUNT_ID=...
./deploy.sh
```

- 构建输出：`_build/html`
- Cloudflare 配置：[`wrangler.toml`](wrangler.toml)
- 自定义响应头：[`docs/_extra/_headers`](docs/_extra/_headers)
- 旧 URL 重定向：[`docs/_extra/_redirects`](docs/_extra/_redirects)
- 自动部署：[`.github/workflows/deploy.yml`](.github/workflows/deploy.yml)（需要 GitHub Secrets）

GitHub 仓库 Secrets：

| Secret | 内容 |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | Cloudflare API Token，权限至少包含 `Account.Cloudflare Pages:Edit` |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare Account ID |

未配置 Secrets 时，工作流仍会执行 Sphinx 构建校验，只跳过部署步骤。当前 `CLOUDFLARE_ACCOUNT_ID` 已配置，添加 `CLOUDFLARE_API_TOKEN` 后即可自动发布。

## 目录结构

```text
k8s-handbook/
├── wrangler.toml          # Cloudflare Pages 配置
├── requirements.txt
├── build.sh / serve.sh / deploy.sh
├── docs/
│   ├── conf.py            # Sphinx 配置
│   ├── index.md           # 首页 + 总 toctree
│   ├── part1.md ... part5.md
│   ├── start/             # 第一篇章节
│   ├── core/              # 第二篇章节
│   ├── platform/          # 第三篇章节
│   ├── delivery/          # 第四篇章节
│   ├── appendix/          # 第五篇章节
│   ├── _extra/             # Cloudflare _headers / _redirects
│   └── _static/           # favicon、截图
└── LICENSE
```

## 版权与源码

- 源码：[https://github.com/Jas0n0ss/k8s-handbook](https://github.com/Jas0n0ss/k8s-handbook)
