# K8s Handbook 的 Mermaid 落地规范

这份文档是本仓库 `Mermaid.vue` 渲染器的配套约束。SKILL.md 讲通用设计；这里讲**本仓库实际怎么落**。

## 1. 宿主约定

渲染器：`docs/.vitepress/theme/Mermaid.vue`。

| 项 | 约定 |
| --- | --- |
| 主题 | 宿主根据深浅色注入 `themeVariables`，作者不写 `%%{init}%%` |
| 语义类 | 宿主注入 `frontend` / `backend` / `database` / `cloud` / `security` / `messagebus` / `external` |
| 标题 | 第一行 `%% title: ...`，渲染为图注 |
| 宽度 | 正文栏 688px；不使用全出血、不使用 820/900px 媒体查询 |
| 曲线 | `linear` 直线；不写 `curve` |
| 节点内边距 | 14px；作者不缩小 padding 硬塞 |
| 分组底色 | `clusterBkg` / `clusterBorder` 透明；不出现暗色面板 |
| 节点圆角 | 8px，由宿主 CSS 统一处理 |

作者只写三样东西：`%% title`、`flowchart`/`sequenceDiagram`、节点/边/语义类。`classDef`、`style`、`linkStyle`、`%%{init}%%` 一律不写。

## 2. 方向决策

先数**主路径步数**，再决定布局：

| 主路径 | 布局 |
| --- | --- |
| 1–4 步 | `flowchart LR`，单行 |
| 5–7 步 | `flowchart TB`，两行卡片（3+2、3+3、4+3） |
| 8 步以上 | 拆成两张图，或三行（3+3+2，最多三行） |
| 有分支/回滚/闭环 | `flowchart TB`，主路径单轴纵向，分支左右对称 |

横向行数不是越多越好：688px 正文栏里，一行最多 4 张短卡片、通常 3 张。超过 4 张就换行或改纵向。

## 3. 两行横向模板

5 步：

```mermaid
%% title: 五步流程
flowchart TB
  subgraph row1[" "]
    direction LR
    a["1 准备"]:::external --> b["2 配置"]:::backend --> c["3 下发"]:::cloud
  end
  subgraph row2[" "]
    direction LR
    d["4 验证"]:::security --> e["5 完成"]:::frontend
  end
  row1 --> row2
```

6 步：`row1` 放 1–3，`row2` 放 4–6；7 步：`row1` 放 1–4，`row2` 放 5–7。

关键点：

- 两个 `subgraph` 的标签都写成 `[" "]`，保持空标签；底色由宿主透明处理。
- 每个 `subgraph` 内写 `direction LR`，行内节点横向。
- 只写一条 `row1 --> row2`，连接发生在两行之间，天然是一条居中的直线。
- 不要在行内写跨行的节点边；跨行只保留 `row1 --> row2`，否则 Mermaid 会把两行压回一行。

## 4. 纵向与分支模板

有分支时不要硬做两行，纵向更稳：

```mermaid
%% title: 分支流程
flowchart TB
  a["入口"]:::external --> b{"通过?"}:::security
  b -->|"是"| c["继续"]:::backend
  b -->|"否"| d["回滚"]:::security
  c --> e["完成"]:::frontend
  d -->|"修复后重试"| b
```

- 主路径放中间，分支左右对称展开。
- 回滚/失败优先做**终端节点**；如果必须画回边，只保留一条，放在单侧，不要左右各一条长弧线。
- 分支节点数量不同时，把多的一侧放在主路径右侧，少的一侧放左侧，视觉上仍然平衡。

## 5. 形状与标签

| 语义 | 形状 |
| --- | --- |
| 普通步骤/服务 | `id["名称"]` |
| 入口/UI | `id(["名称"])` |
| 存储 | `id[("名称")]` |
| 异步/队列 | `id[["名称"]]` |
| 判断 | `id{"条件"}` |

- 所有节点和边标签加双引号；边写成 `-->|"标签"|`。
- 节点标题每行 ≤ 14em，最多两行（最多一个 `<br/>`）；边标签 ≤ 8em。
- 不用句子、URL、代码、括号解释；把细节放正文。
- 一张图只回答一个问题；节点 6–12 个，边 ≤14 条，单节点度数 ≤4。
- 分组最多 2 个（两行布局刚好用满）；不要嵌套。

## 6. 反模式

| 反模式 | 后果 |
| --- | --- |
| 5–7 步硬塞一行 `LR` | 688px 下缩到 0.5–0.7，字看不清 |
| 用 820/900px 全出血 | 超出正文栏，左右溢出 |
| 行内写跨行边 | Mermaid 把两行重新压成一行 |
| 一条长回边绕过整张图 | 出现七扭八歪的大弧线 |
| `subgraph` 里再套 `subgraph` | 布局不可控，行宽爆炸 |
| 手写 `classDef` 覆盖宿主色 | 深色模式下文字/底色冲突 |
| 节点标签超过两行 | 卡片高度失控，行与行不等高 |

## 7. 提交前检查

```bash
npm run lint:mermaid
npm run build
```

`npm run lint:mermaid` 会扫描所有 `docs/**/*.md`，检查：

- 每个 mermaid 块有 `%% title:`
- 流程图没有 `classDef` / `style` / `linkStyle`
- 节点/边数量、长标签、超过 4 节点的 `flowchart LR`
- sequence 参与者/消息数量
- state 状态数量

视觉抽查：`npm run preview`，在 1440px 视口确认：

- 图的 SVG 宽度不超过正文栏（688px）
- 两行布局的行内卡片不换行、行间连接线居中
- 分支左右基本对称，没有长回边
- 文字不贴卡片边框

最后按 `AGENTS.md` 的发布流程提交、推送、确认 Cloudflare Pages 部署。
