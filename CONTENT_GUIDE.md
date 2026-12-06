# 内容写作规范

本站使用 **VitePress**，文章是标准 Markdown 加少量 VitePress 扩展语法，部署到 Cloudflare Pages。

## 结构

- `docs/.vitepress/sidebar.ts`：全书结构（部分 → 章 → 实战子篇）。侧边栏标题读取自文章 H1，编号自动生成。
- `docs/part1.md` … `part5.md`：各部分导读，末尾「本篇章节」列出所有章节。
- `docs/<section>/<chapter>.md`：章节正文。
- `labs/<topic>/<lab>/`：文章用到的全部 YAML、values 与脚本。

新文章要同时加入 `sidebar.ts` 和所属部分页面的「本篇章节」列表。

## 版本

根目录的 `versions.json` 是全书版本的单一来源：Kubernetes 版本、kind 节点镜像，以及每个 Helm chart 的版本。

- 写 `helm install` / `helm upgrade` 时必须带 `--version`，值与 `versions.json` 一致；新 chart 先登记再写正文。
- 升级版本时只改 `versions.json`，再运行 `npm run versions:fix` 同步正文与 labs。
- `npm run lint:versions` 检查漂移，CI 会跑。有意使用其他版本的位置（升级章节的起始版本等）登记在 `exceptions` 里。
- `Renovate` 工作流每周一在仓库内自托管运行（不需要安装 App）：chart 小版本与补丁修改 `versions.json` 后，在同一提交里执行 `versions:fix` 同步正文与 labs，检查通过后直接合入 main；镜像与 chart 大版本只列在 Dependency Dashboard issue 里，勾选后才处理。

## 章节骨架

```markdown
---
level: L3 · 平台
difficulty: 进阶
duration: 75 分钟
prereq: Service、CNI 与 DNS
---

# 章节标题

> 两到三句话的导语：解决什么问题，读完能做到什么。

## 你将学到
## 为什么需要它
## 核心概念
## 动手实验
## 常见问题与排错
## 进阶挑战
## 小结
## 延伸阅读
```

frontmatter 中的 `level`、`difficulty`、`duration`、`prereq` 会显示在标题上方。

有动手实验的章节再加一个 `verified` 字段，记录最近一次实机跑通的时间、Kubernetes 版本和环境，例如 `verified: "2026-12 · v1.37.3 · kind"`；还没实机跑过的写 `verified: false`，标题上方会显示「未实机验证」。升级版本后重新跑一遍再更新这个字段。

## 动手实验写法

实验是本手册的重点，要求读者照着做就能成功，失败时能自己定位。每个实验：

1. **实验目标**：一句话说明做完能看到什么。
2. **环境要求**：集群版本、节点数、需要先完成的章节、用到的 `labs/` 目录。
3. **步骤**：每一步只做一件事，包含
   - 完整命令（一条命令一个代码块，便于复制）；
   - 完整 YAML（带文件名，与 `labs/` 中的文件一致）；
   - **预期输出**（`text` 或 `console` 代码块）；
   - 这一步在集群里发生了什么（一两句解释）。
4. **验证**：用命令证明结果正确，而不是“看起来能用”。
5. **故障演练**（可选）：主动制造一次失败，给出现象和定位命令。
6. **清理**：删除本实验创建的全部资源。

````markdown
### 实验一：用 MetalLB 拿到 EXTERNAL-IP

**目标**：创建一个 LoadBalancer Service，从地址池获得 `192.168.2.220`。

**环境**：1.30+ 集群，已完成 [CNI](/platform/cni)；清单位于 `labs/network/metallb/`。

**步骤 1 · 安装 MetalLB**

```bash
kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml
```

```bash
kubectl -n metallb-system wait --for=condition=Ready pod --all --timeout=120s
```

预期输出：

```text
pod/controller-xxxxx condition met
pod/speaker-xxxxx condition met
```
````

## 语法约定

| 用途 | 写法 |
| --- | --- |
| 带文件名的代码块 | ` ```yaml [metallb.yml] ` |
| 提示 / 注意 / 警告 | `::: tip`、`::: warning`、`::: danger`，以 `:::` 结束 |
| 可折叠的长文件 | `::: details 文件名` |
| 图表 | 1–4 步或分支/闭环：Mermaid，首行 `%% title:`，节点加 `:::frontend` / `:::backend` / `:::database` / `:::cloud` / `:::security` / `:::messagebus` / `:::external`，1–4 步用 `LR`，分支用 `TB`；5 步以上单线：`<StepRows>` 蛇形两行。完整规范见 [布局规范](mermaid-design/references/k8s-handbook-layout.md)；提交前跑 `npm run lint:mermaid` |
| 站内链接 | 相对路径不带扩展名，如 `../core/pod`；或从站点根开始，如 `/core/pod` |
| 仓库文件链接 | 指向 GitHub：`https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/...` |

- 每页一个 H1，标题层级不要跳级。
- 正文中出现 `{{` 时放进代码块，否则会被 Vue 当作插值。
- 不写版权声明、公众号二维码、广告；少用装饰性 emoji。
- 示例 IP、域名统一按 [实验环境约定](docs/appendix/lab-environment.md)；密码一律用 `ChangeMe-*` 占位，不提交私钥。

## 表格

所有表格遵守 [TABLE_GUIDE.md](TABLE_GUIDE.md)：自适应列宽、单元格自动换行、≤6 列。提交前跑 `npm run lint:tables`。

## 内容宽度（硬约束）

正文栏宽度约 **688px**，任何元素都不得让页面出现横向滚动。

| 内容 | 规则 |
| --- | --- |
| 表格 | `table-layout: auto`、宽度 100%；按内容自适应列宽、单元格允许换行；列数尽量 ≤6，列太多就拆成两张表或把细节移到 `::: details` |
| 表格里的路径/代码 | 允许在单元格内换行，不允许用 `nowrap` 把表撑宽 |
| 代码块 | 在自身容器内横向滚动，不撑宽页面 |
| 图片 / iframe | `max-width: 100%` |
| 图表 | 按 [mermaid-design 落地规范](mermaid-design/references/k8s-handbook-layout.md)：1–4 步 Mermaid 横排；5 步以上单线用 `<StepRows>` 蛇形两行；分支/闭环用 Mermaid 纵向 |

验收方式：在 1440px 视口打开页面，确认

```js
document.documentElement.scrollWidth === document.documentElement.clientWidth
```

并且表格的 `scrollWidth === clientWidth`。CSS 统一在 `docs/.vitepress/theme/style.css` 维护，不要在单篇文章里写行内宽度。

## 图形对称

- fork 的直接子节点同 rank、顶边对齐；merge 的输入左右对称汇入。
- 旁挂资源（PVC、Secret、Runner、监控）与主节点同 rank；左右各一时成对，只有一个时固定右侧。
- 多行步骤用 `StepRows` 蛇形：行尾在同侧垂直向下，下一行反向，连接线只有直角。
- 分支深度不等时主路径居中，短分支放外侧；不要一侧堆满。
- 回边只走单侧。
- 验收：截图看中轴，左右到中轴距离差 ≤ 一个卡片宽。

## 并行与对称

- 横向并行：子节点同 rank，左右顶边对齐；父节点在中点；fork/merge 线镜像。
- 竖向并行：子节点同列，上下距离相等；框宽、标签行数一致。
- 前后 / 上下 lane：按步号对齐，lane 等宽或等高；不跨 lane 连线。
- 框：同一 rank 的节点框同高；分组框只框完整分支，平行分支同时框或都不框，内边距一致。
- 线：只用直角；fork/merge 线段等长；不斜插、不 S 弯、不左右各一条长回边。
- 分支深度不等时，短分支放外侧，主路径居中；不要用空白节点硬凑对称。
- 同一条 lane 必须同轴：纵向 lane 同 x，横向 lane 同 y；链式依赖不要拆成两个 root。
- 同一篇文章多张图的主方向保持一致，同一角色尽量同侧。


## 构建检查

```bash
npm run build
```

失效的站内链接会让构建失败，提交前必须通过。
