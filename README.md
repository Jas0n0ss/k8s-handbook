# K8s 学习手册

面向工程师的中文 Kubernetes 动手手册：从一台机器到一个生产级集群，按「学习层级 + 技术栈专题」组织。每章都有完整 YAML、命令和预期输出，配套清单放在 [`labs/`](labs) 目录，克隆即用。

## 内容结构

| 部分 | 内容 |
| --- | --- |
| 1 入门与集群 | 系统基础、学习路线、环境、kubeadm、部署工具对比（kubeadm HA、Kubespray、kubeasz、KubeKey、Sealos、RKE2、k3s、Talos、Cluster API）、升级、etcd 备份、第一个应用 |
| 2 核心与平台 | 架构、资源模型、Pod、工作负载、StatefulSet、配置、存储、网络、安全；调度、CNI、入口、存储、可观测、备份、Rancher/Harbor/Karmada |
| 3 交付与实战 | Helm、Kustomize、Jenkins、GitLab、DevOps、GitOps、WordPress、Gitea、Ghost、Nextcloud、MoonTV Plus、微服务、Spring Cloud Alibaba、生产级全链路、私有云、Homelab 自托管应用（20 组） |
| 4 技术栈进阶 | 运行时、网络与 Service Mesh、存储与数据、可观测性与追踪、安全与策略、伸缩与平台工程、Serverless 与 AI、AKS / Terraform / Azure DevOps |
| 5 附录与速查 | 命令速查、排错、运维工具箱、术语、周边大全、实验环境约定、原书映射 |

融合《Kubernetes 进阶实战（第 2 版）》的 16 章体系，逐章对应见 [原书章节映射](docs/appendix/book-map.md)。

## 目录

```text
k8s-handbook/
├── docs/                    # 文章（VitePress 源目录）
│   ├── .vitepress/          # 站点配置、侧边栏结构、主题
│   ├── start/ core/ platform/ delivery/ tech/ devops/ homelab/ appendix/
│   └── public/              # favicon、Cloudflare _headers / _redirects
├── labs/
│   ├── delivery/fullstack/  # 全链路实战 + hardening（密钥/供应链/韧性）
│   └── azure/               # Terraform、AKS、Azure DevOps 实验
├── scripts/                 # 构建辅助脚本（更新动态生成）
├── build.sh / serve.sh / deploy.sh
└── wrangler.toml            # Cloudflare Pages 配置
```

## 本地预览与构建

需要 Node.js 22+。

```bash
npm ci
```

```bash
npm run dev
```

打开 http://localhost:5173/ 。构建静态站点（输出到 `docs/.vitepress/dist`，失效的站内链接会让构建失败）：

```bash
npm run build
```

## 部署到 Cloudflare Pages

本地部署（需要先 `npx wrangler login`）：

```bash
./deploy.sh
```

自动部署：推送到 `main` 时 [`.github/workflows/deploy.yml`](.github/workflows/deploy.yml) 构建并上传。需要在仓库 Settings → Secrets 中配置：

| Secret | 内容 |
| --- | --- |
| `CLOUDFLARE_API_TOKEN` | Cloudflare API Token，权限至少包含 `Account · Cloudflare Pages · Edit` |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare Account ID |

未配置时工作流只做构建校验，不部署。Pull Request 也会触发构建校验。

## 写作

新增或修改文章前先看 [内容写作规范](CONTENT_GUIDE.md)。新文章需要加入 [`docs/.vitepress/sidebar.ts`](docs/.vitepress/sidebar.ts) 的 `STRUCTURE` 才会出现在目录中。

## 许可

[AGPL-3.0](LICENSE)
