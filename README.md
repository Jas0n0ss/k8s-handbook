# K8s 学习手册

面向工程师的中文 Kubernetes 动手手册：从一台机器到一个生产级集群，按「学习层级 + 技术栈专题」组织。每章都有完整 YAML、命令和预期输出，配套清单放在 [`labs/`](labs) 目录，克隆即用。

- **在线阅读**：https://k8s-handbook.pages.dev （自定义域名 https://k8s.404x.io ）
- **文档框架**：[VitePress](https://vitepress.dev)，本地中文分词搜索、深浅色主题、[archify](https://github.com/tt-a1i/archify) 交互式流程图
- **部署方式**：Cloudflare Pages（项目 `k8s-handbook`）

本仓库合并了原 [k8s-demos](https://github.com/Jas0n0ss/k8s-demos) 的全部实操内容：集群部署工具、MetalLB/Traefik/Gateway API、存储、Velero、Argo CD、Prometheus/Loki、Kyverno/Trivy、Rancher、Harbor 等。

## 内容结构

| 部分 | 内容 |
| --- | --- |
| 1 基础与集群 | 系统基础、学习路线、环境、kubeadm、部署工具对比（kubeadm HA、Kubespray、kubeasz、RKE2、k3s、Talos、Cluster API）、升级、etcd 备份、第一个应用 |
| 2 核心对象 | 架构、资源模型、Pod、工作负载、StatefulSet、配置、存储、网络、安全 |
| 3 平台能力 | 调度、Prometheus/Loki/EFK、CNI、MetalLB/Traefik/Ingress、存储（local-path/NFS/Ceph/Longhorn）、cert-manager、Velero、Rancher、Harbor、Karmada、扩展 |
| 4 交付与实战 | Helm、Kustomize、Jenkins、GitLab、WordPress、微服务、私有云、仪表盘、自托管应用 |
| 5–14 技术栈专题 | DevOps、运行时、网络与 Mesh、存储与数据、GitOps、可观测性、安全、伸缩与平台工程、Serverless 与 AI |
| 15 附录与速查 | 命令速查、排错、运维工具箱、术语、周边大全、实验环境约定、原书映射 |

融合《Kubernetes 进阶实战（第 2 版）》的 16 章体系，逐章对应见 [原书章节映射](docs/appendix/book-map.md)。

## 目录

```text
k8s-handbook/
├── docs/                    # 文章（VitePress 源目录）
│   ├── .vitepress/          # 站点配置、侧边栏结构、主题
│   ├── start/ core/ platform/ delivery/ tech/ devops/ appendix/
│   ├── public/diagrams/     # archify 生成的交互式流程图（HTML）
│   └── public/              # favicon、Cloudflare _headers / _redirects
├── labs/                    # 每篇文章配套的 YAML、Helm values 与脚本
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
