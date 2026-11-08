# K8s 学习手册

面向工程师的中文 Kubernetes 学习文档：把 [iKubernetes/learning-k8s](https://github.com/iKubernetes/learning-k8s) 的课程代码与清单，重构为按「篇 → 章 → 节」组织的 Read the Docs 文档。

- **代码仓库**：https://github.com/Jas0n0ss/k8s-handbook
- **在线站点**：https://k8s-handbook.pages.dev/
- **文档框架**：Sphinx + `sphinx-rtd-theme`（Read the Docs 默认主题）
- **部署方式**：Cloudflare Pages，静态构建后上传 `_build/html`

![K8s 学习手册](docs/_static/screenshots/home.png)

## 文档结构

全书按学习深度分为 5 篇、33 章，每篇有明确的前置条件和学习产出：

| 层级 | 篇 | 章节数 | 内容 |
| --- | --- | --- | --- |
| L1 · 入门 | 第一部分 · 基础与集群 | 4 | 学习路线、环境、kubeadm 集群、第一个应用 |
| L2 · 核心 | 第二部分 · 核心对象 | 7 | 架构、Pod、工作负载、配置、存储、网络、安全 |
| L3 · 平台 | 第三部分 · 平台能力 | 10 | 调度、监控、日志、CNI、负载均衡、存储、证书、备份、多集群 |
| L4 · 实战 | 第四部分 · 交付与实战 | 8 | Helm、Jenkins、GitLab、WordPress、微服务、私有云 |
| L5 · 参考 | 第五部分 · 附录与速查 | 4 | 命令、排错、术语、原仓库索引 |

层级关系由 Sphinx `toctree` 强制约束：

```text
index
├── part1  第一部分 · 基础与集群
│   ├── start/index            1.1 学习路线
│   ├── start/environment      1.2 环境与工具
│   ├── start/cluster-install  1.3 集群部署
│   └── start/first-app        1.4 第一个应用
├── part2  第二部分 · 核心对象
│   ├── core/index             2.1 架构与对象模型
│   └── ...
├── part3  第三部分 · 平台能力
├── part4  第四部分 · 交付与实战
└── part5  第五部分 · 附录与速查
```

章节内的 `##` / `###` 会自动编号为 `1.1.1`、`1.1.1.1`，左侧导航与面包屑同步显示层级。

## 本地构建

需要 Python 3.10+。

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

## 内容来源与许可

- 原始代码与课程材料：[iKubernetes/learning-k8s](https://github.com/iKubernetes/learning-k8s)，由马哥教育开发。
- 本站对原内容进行了结构重组、改写与补充，并修正了部分过时 API（如 `batch/v1beta1`、`extensions/v1beta1`）与清单错误。
- 原仓库采用 AGPL-3.0，详见 [LICENSE](LICENSE)。转载或商用请遵循原仓库的版权要求。
- 本站内容仅用于学习与实验，生产使用前请自行验证。
