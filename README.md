# K8s 学习手册

一个面向工程师的中文 Kubernetes 学习站：把 [iKubernetes/learning-k8s](https://github.com/iKubernetes/learning-k8s) 的课程代码与清单，重构为「先讲原理、再做实验、最后排错」的结构化文档。

站点基于 **MkDocs + Material for MkDocs** 构建，支持全文搜索、明暗主题、响应式布局、Mermaid 架构图与可复制的 YAML。

- **在线站点**：https://k8s-handbook.pages.dev/
- **代码仓库**：https://github.com/Jas0n0ss/k8s-handbook

![首页](docs/assets/screenshots/home.png)

## 快速开始

需要 Python 3.10+。

```bash
cd k8s-handbook
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

# 本地预览（默认 http://127.0.0.1:8000）
mkdocs serve -a 127.0.0.1:8000
```

或者使用脚本：

```bash
./serve.sh    # 安装依赖并启动本地服务
./build.sh    # 严格模式构建到 site/
```

构建产物在 `site/`，可以直接部署到 Cloudflare Pages、Nginx 或任意静态托管。

## 部署

### Cloudflare Pages

站点已部署到 Cloudflare Pages 项目 `k8s-handbook`：

- 生产地址：https://k8s-handbook.pages.dev/
- 配置文件：[`wrangler.toml`](wrangler.toml)
- 自定义响应头：[`docs/_headers`](docs/_headers)

手动部署：

```bash
export CLOUDFLARE_API_TOKEN=...
export CLOUDFLARE_ACCOUNT_ID=...
./deploy.sh
```

仓库内置了 [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml)。在 GitHub 仓库设置中添加以下 Secrets 后，推送到 `main` 会自动构建并部署：

| Secret | 内容 |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | Cloudflare API Token，权限至少包含 `Account.Cloudflare Pages:Edit` |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare Account ID |

未配置 Secrets 时，工作流仍会执行构建校验，只跳过部署步骤。

> 当前仓库已配置 `CLOUDFLARE_ACCOUNT_ID`；添加 `CLOUDFLARE_API_TOKEN` 后，下一次推送到 `main` 即可自动发布。

## 内容结构

站点按学习路径组织为 5 个部分、33 个章节：

| 部分 | 章节 | 解决的问题 |
| --- | --- | --- |
| **开始** | 学习路线、环境与工具、集群部署、第一个应用 | 先拥有一个可反复重建的集群 |
| **核心** | 架构与对象模型、Pod、工作负载、配置、存储、网络、安全 | 建立声明式 API 与控制器的心智模型 |
| **平台** | 调度弹性、Prometheus、日志、CNI、负载均衡、存储扩展、证书、备份、多集群 | 让集群具备生产所需的能力 |
| **交付** | Helm、Jenkins、GitLab、WordPress、微服务商城、私有云、集群面板 | 把能力组合成可重复的交付链路 |
| **附录** | 命令速查、排错手册、术语表、原仓库索引 | 日常查阅与故障处理 |

每个章节都包含：

- 本章目标与前置条件
- 概念、架构图与关键取舍
- 可复制的 YAML / 命令与预期输出
- 验证清单与排错表
- 进阶挑战与延伸阅读

## 目录

```text
k8s-handbook/
├── mkdocs.yml                 # 站点配置与导航
├── requirements.txt
├── serve.sh / build.sh
├── docs/
│   ├── index.md               # 自定义首页
│   ├── start/                 # 开始
│   ├── core/                  # 核心对象
│   ├── platform/              # 平台能力
│   ├── delivery/              # 交付与实战
│   ├── appendix/              # 附录
│   ├── assets/                # logo、Mermaid、截图
│   ├── stylesheets/extra.css  # 视觉系统
│   └── javascripts/extra.js   # 阅读进度、快捷键
├── overrides/                 # 首页模板、脚本加载顺序
├── source-repo/               # 原始仓库（仅作对照，不参与构建）
└── site/                      # 构建产物
```

## 设计说明

- **框架**：MkDocs Material，readthedocs 风格的三栏布局 + 顶部 Tab。
- **首页**：自定义 `home.html` 模板与独立视觉系统，包含学习路径、能力地图、实验方法论与 CTA。
- **图表**：Mermaid 11 已本地化到 `docs/assets/javascripts/mermaid.min.js`，在主题 bundle 之前加载，离线可用。
- **代码**：`pymdownx.highlight` + 代码复制按钮；YAML 块支持文件名标题。
- **搜索**：内置中文分词搜索（`lunr.zh`），无需外部服务。
- **主题**：浅色 / 深色双主题，自定义深色 token 与代码配色。

## 内容来源与许可

- 原始代码与课程材料：[iKubernetes/learning-k8s](https://github.com/iKubernetes/learning-k8s)，由马哥教育开发。
- 本站对原内容进行了结构重组、改写与补充，并修正了部分过时 API（如 `batch/v1beta1`、`extensions/v1beta1`）与清单错误。
- 原仓库采用 AGPL-3.0，详见 [LICENSE](LICENSE)。转载或商用请遵循原仓库的版权要求。
- 本站内容仅用于学习与实验，生产使用前请自行验证。

## 常用命令

```bash
# 本地服务（热更新）
mkdocs serve -a 127.0.0.1:8000

# 严格构建（链接、导航、Markdown 错误会失败）
mkdocs build --strict

# 清理构建产物
rm -rf site
```
