---
name: mermaid-design
description: 生成或修复可直接渲染、版式稳定的 Mermaid 图表（flowchart、sequenceDiagram、stateDiagram-v2、erDiagram）。当用户要画流程图、架构图、链路图、时序图、状态机，或抱怨 Mermaid 太丑、连线乱、文字溢出、渲染报错时使用。Use when authoring, restyling, or debugging Mermaid diagrams that must fit a docs column without overflow or parse errors.
---

# Mermaid Design

默认 Mermaid 的问题不是“不好看”，而是**信息没有被设计**：颜色没有语义、连线没有方向、文字没有预算。这个 Skill 的目标是让图在 680–980px 的正文栏里一次渲染成功，文字可读，主路径一眼可见。

三条底线：**flowchart 的每个标签都加双引号**、**所有长度有预算**、**一张图只回答一个问题**。

## 0. 输出契约

1. 默认只输出一个 ` ```mermaid ` 代码块；不解释配色，不附 ASCII 草图。用户要求说明时，图后最多 3 行。
2. 一张图只回答一个问题。出现“同时看 A 和 B”时拆成两张，不要塞进一张。
3. 先定图型 → 再定方向 → 再算预算 → 最后填节点。禁止打开画布直接写节点。
4. 任何预算超限，删节点、拆图或换方向，不靠缩小字号解决。
5. 只用本文验证过的写法。不确定的语法一律不用。
6. 图必须通过 §5.7 自检。不通过就不输出。

## 1. 开工决策

### 1.1 图型

| 你要表达 | 用 | 不要用 |
|---|---|---|
| 业务流程、请求链路、系统架构、数据流 | `flowchart` | 用 flowchart 画调用时序 |
| 谁在什么时候调用谁、超时与重试 | `sequenceDiagram` | 用 sequence 画分支流程 |
| 单个对象的生命周期（订单、Pod、任务） | `stateDiagram-v2` | 用 state 画多对象交互 |
| 表与表的关系 | `erDiagram` | 用 flowchart 画外键 |

图型选错，后面所有美化都是徒劳。拿不准时回到这句话：**读者要顺着时间看，还是顺着依赖看？**

### 1.2 预算（硬上限）

| 项 | 目标 | 上限 |
|---|---|---|
| 节点 | 6–12 | 15 |
| 边 | ≤ 14 | 18 |
| 单节点度数（进出合计） | ≤ 3 | 4 |
| 主路径层数 | 3–5 | 6 |
| 同层并行节点 | ≤ 2 | 3 |
| `subgraph` 数量 | 2–3 | 4 |
| 每组节点 | 2–5 | 6 |
| 跨组边 | ≤ 4 | 6 |
| 分组嵌套 | 0 层 | 1 层 |
| 语义色类（不含 external） | ≤ 3 | 5 |

超过任一项：拆成“总览图 + 局部图”。总览图只保留 5–7 个节点，每组用 1 个节点代表；局部图展开一组。不要用缩小字号、旋转文字、省略号来硬塞。

## 2. 全局视觉：固定 init

以下整行复制，只允许替换 `fontFamily` 的字体名，其他不要动（深色模式例外见 §9.2）。这是片段，不是完整图，要和 §6 那样的 diagram 声明一起用。

```text
%%{init: {"theme": "base", "look": "classic", "themeVariables": {"background": "transparent", "fontFamily": "PingFang SC, Microsoft YaHei, Segoe UI, sans-serif", "fontSize": "14px", "lineColor": "#94a3b8", "textColor": "#334155", "primaryColor": "#e0e7ff", "primaryTextColor": "#0f172a", "primaryBorderColor": "#4f46e5", "clusterBkg": "#f8fafc", "clusterBorder": "#e2e8f0", "edgeLabelBackground": "#ffffff", "titleColor": "#475569", "actorBkg": "#e0e7ff", "actorBorder": "#4f46e5", "actorTextColor": "#312e81", "signalColor": "#94a3b8", "signalTextColor": "#334155", "noteBkgColor": "#fef3c7", "noteBorderColor": "#b45309", "noteTextColor": "#78350f", "labelBoxBkgColor": "#f8fafc"}, "flowchart": {"curve": "basis", "nodeSpacing": 30, "rankSpacing": 46, "padding": 12, "diagramPadding": 14, "htmlLabels": true, "wrappingWidth": 240, "useMaxWidth": true}}}%%
```

| 配置 | 值 | 为什么必须是它 |
|---|---|---|
| `theme` | `base` | 唯一能被 `themeVariables` 完整控制的主题；`default` 自带黄紫色 |
| `look` | `classic` | **必须显式设置**。Mermaid 12 在 `theme: base` 下默认渲染成 `neo` look，会给 cluster 加渐变描边和投影，和扁平色板冲突；`classic` 才是稳定的纯色平面 |
| `fontSize` | `14px` | 与正文一致；再小在缩放的图里不可读 |
| `fontFamily` | 系统中文字体栈 | 避免 CJK 回退到衬线体，字宽也会突变 |
| `curve` | `basis` | 平滑贝塞尔曲线；默认折线显生硬 |
| `nodeSpacing` / `rankSpacing` | `30` / `46` | 节点间不挤、层级间能走线；过小会叠字，过大会撑爆栏宽 |
| `padding` / `diagramPadding` | `12` / `14` | 标签与边框、图与画布的安全边距 |
| `wrappingWidth` | `240` | 中文宽度测量有偏差时的自动兜底；正常应靠手动 `<br/>`，不靠它 |
| `useMaxWidth` | `true` | 文档内自适应；导出 PNG 时改 `false` |
| `htmlLabels` | `true` | `<br/>` 换行生效的前提 |

不可协商：

- `%%{init: ...}%%` 必须是**第 1 行、单行、合法 JSON**：双引号、无尾逗号、无注释、无换行。
- 不写 `securityLevel`、`themeCSS`、`themeHTML`、`fontFamily` 之外的宿主级配置。
- 部分宿主会忽略或限制 `init`。即使被忽略，`classDef` 与文字预算仍必须成立——不要依赖 `init` 才能读。
- 深色模式不要硬编码浅色（见 §9.2）。

## 3. 语义色板

### 3.1 classDef 模板

紧跟在 `flowchart` 声明之后、节点声明之前，整块复制（片段，不是完整图）。

```text
classDef entry fill:#cffafe,stroke:#0e7490,stroke-width:1.5px,color:#164e63
classDef core fill:#e0e7ff,stroke:#4f46e5,stroke-width:1.5px,color:#312e81
classDef data fill:#fef3c7,stroke:#b45309,stroke-width:1.5px,color:#78350f
classDef async fill:#ede9fe,stroke:#7c3aed,stroke-width:1.5px,color:#4c1d95
classDef error fill:#ffe4e6,stroke:#be123c,stroke-width:1.5px,color:#881337
classDef external fill:#f1f5f9,stroke:#94a3b8,stroke-width:1.5px,color:#334155,stroke-dasharray:4 3
linkStyle default stroke:#94a3b8,stroke-width:1.5px
```

### 3.2 语义表

| 类 | 语义 | fill | stroke | 文字 | 默认形状 |
|---|---|---|---|---|---|
| `entry` | 入口、网关、边界 | `#cffafe` | `#0e7490` | `#164e63` | 矩形/圆角 |
| `core` | 核心处理、领域服务 | `#e0e7ff` | `#4f46e5` | `#312e81` | 矩形；判断用菱形 |
| `data` | 存储、缓存、状态 | `#fef3c7` | `#b45309` | `#78350f` | 圆柱 `[("...")]` |
| `async` | 队列、事件、后台任务 | `#ede9fe` | `#7c3aed` | `#4c1d95` | 子程序 `[["..."]]` |
| `error` | 异常、失败、死信 | `#ffe4e6` | `#be123c` | `#881337` | 矩形 |
| `external` | 第三方、客户端、外部系统 | `#f1f5f9` | `#94a3b8` | `#334155` | 圆角，虚线边框 |

### 3.3 使用规则

- 节点首次出现时用内联类：`api["订单服务"]:::core`。每个节点**恰好一个**语义类，不允许无类节点。
- 单图最多 5 个语义类（不含 `external`）；至少 50% 的节点集中在 1–2 个类，读者才知道谁是主角。
- `error` 只出现在失败路径上；正常路径用红色会让整张图报警。
- `external` 只表示“不归你控制”的系统，不要拿它当“不重要的节点”。
- 颜色不能是唯一编码：入口靠位置（最左/最上）、存储靠圆柱、失败靠文字。色盲读者也要能读。
- `linkStyle default` 只写一次，**禁止** `linkStyle 3` 这种按下标改单条边——边的顺序一变就改错对象。
- 禁止给单个节点写 `style`、`fill`。要改就改 `classDef`，保持全图一致。
- `subgraph` 的底色和边框由 `clusterBkg` / `clusterBorder` 统一控制，不要给每个组写 `style`。

### 3.4 文案预算

`em` 的定义：1 个汉字/全角符号 = 1em；1 个 ASCII 字符 ≈ 0.5em；1 个空格 ≈ 0.25em。

| 位置 | 单行上限 | 行数 | 总量 |
|---|---|---|---|
| 节点标题 | 14em | 2 行 | 24em（两行合计） |
| 节点副标题（`<br/>` 后） | 10em | 1 行 | 10em |
| 边标签 | 8em | 1 行 | 8em |
| 分组标题 | 10em | 1 行 | 10em |
| 图标题 | 24em | 1 行 | 24em |

超限时**改写，不是截断**：

| ❌ 错误 | ✅ 正确 |
|---|---|
| `"订单服务（负责创建、支付回调、超时关单与库存回滚）"` | `"订单服务<br/>创建 / 支付 / 关单"` |
| `"调用支付网关并等待异步回调结果"` | 节点 `"支付网关"`，边标签 `"发起支付"` |
| `"PostgreSQL 订单主库（主从，P99 低于 200ms）"` | `"PostgreSQL<br/>订单主库"`，SLA 放图注 |
| `"用户点击提交按钮之后系统进行参数校验"` | 拆成两个节点：`"提交订单"` → `"参数校验"` |

其他硬规则：

- 一行只放一个名词短语；动词放边标签，不要塞进节点。
- `<br/>` 只在语义断点用，**每个节点最多 1 个**，不要按字数机械折行。
- 数字与单位用 `≤`、`×`、`→`；`<` 必须写成 `#lt;`（见 §5.2）。
- 中英文之间留一个半角空格：`订单服务 API`。
- 节点里不放句子、URL、代码、括号解释、省略号。
- 边标签不加句号、不加“然后/接着”，箭头已经表达了顺序。
- Mermaid 不会截断文字，而是把节点撑宽；超预算的后果是整图变宽、被宿主等比缩小，字变得不可读。真正会裁切文字的是固定宽高的 `style` 和宿主 CSS，所以两者都禁止。

## 4. 布局与分组

### 4.1 横排还是竖排

| 条件 | 选择 |
|---|---|
| 主路径 ≤ 4 层、节点 ≤ 8、标签短、容器 ≥ 900px | `flowchart LR` |
| 有 2 个以上分支/汇聚、主路径 ≥ 5 层、标签较长 | `flowchart TD` |
| 容器 < 760px、手机优先、文档双栏 | `flowchart TD` |
| 拿不准 | `TD`：纵向更耐窄栏，缩放的损失更小 |

估算宽度（14px 字号）：

```text
LR：宽度 ≈ 层数 × (最长标签 em × 14 + 48) + (层数 − 1) × 46
TD：宽度 ≈ 同层最多并行节点数 × (最长标签 em × 14 + 48) + (并行数 − 1) × 30
```

任一方向估算 > 1100px 就换向或拆图。不要等渲染出来再发现字只有 7px。

- 一张图只用一个方向，禁止 `LR` 和 `TD` 混排。
- `LR`：异常/备选分支放主路径下方，形成“主线在上、异常在下”。
- `TD`：并行分支放同一层左右展开，不要串成一条长链。
- 主路径节点放在同一条视觉轴上；旁路节点不要插在主路径中间。
- 边只从左到右或从上到下；必须回头的边最多 1 条。

### 4.2 `subgraph` 规则

1. 只给“边界”分组：部署单元、团队职责、数据边界。纯视觉强调用颜色，不用框。
2. 写法固定：`subgraph sg_edge["接入层"]`。ID 用 `sg_` 前缀，标题必须加双引号，**不要用中文或空格做 ID**。
3. 每组 2–6 个节点。单节点不成组，空组删除。
4. 跨组边只连边界节点：入口节点接收，出口节点发出；同一对组之间最多 3 条，且要落在不同节点或不同语义上。
5. 跨组边总数 ≤ 6；一条边跨 2 个以上组就重排或拆图。
6. 嵌套最多 1 层。想嵌套时，通常说明该拆图了。
7. `direction` 只在子图**没有任何跨组边**时生效；有跨组边时会被父图方向覆盖（Mermaid 12 实测：父图 LR、子图 TB、存在跨组边，内部仍排成横排）。不要用 `direction` 去“压高度”。
8. 组按流向排列：接入 → 服务 → 数据。组名是读者的大脑索引，不要起“其他/杂项”。

分组会放大坏拓扑：先删掉所有组，确认主路径是否清楚，再决定加哪些组。

### 4.3 好拓扑与坏拓扑

| 拓扑 | 判断 | 处理 |
|---|---|---|
| 6–8 节点线性管道 | 好 | `LR`，一条主线 |
| 1 个节点扇出 8 条 | 坏 | 按域拆组，或改成两阶段 |
| `A <--> B` 双向边 | 坏 | 选主方向；反向用虚线，最多 1 对 |
| 一条边跨 3 个组 | 坏 | 重排节点或拆图 |
| 组里只有 1 个节点 | 坏 | 合并进相邻组 |
| 同层 5 个并行节点 | 坏 | 换 `TD` 或拆图 |
| 主路径中间插 3 个旁路 | 坏 | 旁路移到主线下方 |
| 两条边交叉 | 坏 | 调整节点顺序；仍交叉就换 `TD` 或拆图 |
| 同一对节点画了多条边 | 坏 | 合并成一条，标签写清语义 |

### 4.4 拆图而不是硬塞

- 总览图：只画 5–7 个节点，每个 `subgraph` 压成 1 个节点，不画组内细节。
- 局部图：只展开一个组，节点数控制在 12 以内。
- 两张图用图注关联：“图 1 总览；图 2 展开订单域”。不要让读者自己在蜘蛛网里找。

## 5. 语法防错护栏

### 5.1 flowchart 的标签一律双引号

| 位置 | 唯一合法写法 |
|---|---|
| 普通节点 | `id["文本"]` |
| 判断节点 | `id{"文本"}` |
| 存储节点 | `id[("文本")]` |
| 队列/子程序 | `id[["文本"]]` |
| 实线边 | `A -->|"文本"| B` |
| 虚线边 | `A -.->|"文本"| B` |
| 分组标题 | `subgraph sg_x["文本"]` |
| 图标题 | `%% title: 文本` |

- 所有 label 100% 双引号，包括纯中文、纯英文、单个词。
- 不允许单引号、中文引号、反引号。
- 引号内不能再出现裸 `"`。需要引号字符时写 `#quot;`。**裸引号不会报错，会被静默吞掉**：`A["say "hi""]` 渲染成 `say hi`，这比 parse error 更危险。
- 边标签必须 `|"..."|` 成对，不能只包一半。
- `sequenceDiagram` 的消息、`stateDiagram-v2` 的迁移标签是另一套语法：写在 `:` 之后，不加引号；本节规则只管 flowchart。
- `%% title:` 是图注约定，不是 Mermaid 标准语法；宿主不支持时它就是一条普通注释，不影响渲染。

### 5.2 字符白名单与替换

标签内允许：中英文、数字、空格、`- _ / . + % : ≤ × →`、半角括号 `()`、`<br/>`、实体 `#quot;` `#amp;` `#lt;` `#gt;` `#35;` `#59;`。

禁止：裸 `"`、`|`、`;`、反引号、`[ ] { }`、裸 `< >`、`\n`、制表符、`%%`、emoji（默认）。

| 字符 | 替换 |
|---|---|
| `"` | `#quot;` |
| `&` | `#amp;` 或直接写“和” |
| `<` | `#lt;`（`<br/>` 除外） |
| `>` | `#gt;` |
| `#` | `#35;`（除非组成上面的实体） |
| `|` | `/` 或全角 `｜` |
| `;` | 全角 `；` |
| `[ ] { }` | 中文括号 `（）`，或删掉 |
| `\n` | `<br/>` |
| `...` / `…` | 删掉，改写句子 |
| emoji | 默认 0 个；用户坚持时限 1 个，放标签开头，禁止放边标签 |

- `<br/>` 只能用于换行，不能带属性、不能写成 `<br />`、不能放边标签。
- 除 `<br/>` 外禁止任何 HTML（`<b>`、`<span>`、`<div>`）。GitHub 等宿主会过滤，结果不可预测。
- `#` 实体必须以 `;` 结尾；裸 `#` 会被当成残缺实体。
- `→` 可以用，但长标签里优先写成“到”，减少字体回退风险。

### 5.3 保留字与 ID

以下词**大小写不敏感地禁止**做节点 ID、分组 ID：

| 类别 | 词 | 实测后果 |
|---|---|---|
| 结构关键字 | `end` | 小写直接 parse error；还会提前结束 `subgraph` |
| 图声明 | `graph`、`flowchart`、`subgraph` | parse error |
| 样式语句 | `style`、`class`、`classDef`、`linkStyle` | parse error |
| 方向/默认 | `direction`、`default` | 可能解析成功但语义冲突，禁用 |
| 交互 | `click`、`href`、`call` | 可能被当作交互语句，禁用 |
| 单字母歧义 | `o`、`x` | 紧贴连线时会被解析成箭头端点，禁用 |

ID 规则：`^[a-z][a-z0-9_]{0,15}$`，用小写语义前缀：

```text
gw_api      svc_order    db_order
mq_event    worker_ship  ext_pay
```

- 不用中文、连字符、点号、前导数字。当前版本可能接受，换一个渲染器就报错。
- 不重复声明同名节点；后一次声明会覆盖前一次标签，且不报错。
- 不要让 ID 与 `classDef` 类名同名。

### 5.4 换行

- 节点换行只用 `<br/>`，每节点最多 1 个。
- 边标签禁止换行：两行文字会压在连线上，且不同宿主对边标签换行支持不一致。
- 禁止 `\n`：不同宿主可能换行，也可能直接吞掉，最后变成一行超长文字。
- 不要用连续空格或全角空格“撑”出换行。

### 5.5 结构规约

固定骨架，顺序不要变：

```text
%%{init: ...}%%
%% title: 图注
flowchart TD
  classDef ...
  linkStyle default ...

  节点声明

  subgraph ...
  end

  边

  （到此为止，不写样式）
```

- 一行一条语句，行尾不加分号。
- 禁止 `A & B --> C` 并行写法：顺序不可控，出错也难定位。
- 每个 `subgraph` 必须有配对的 `end`，`end` 独占一行，缩进 2 空格。
- 段落之间留空行（Mermaid 忽略空行，人需要）。
- 节点只声明一次；后续只写裸 ID。
- 禁止 `click`、`href`、`call`、节点级 `style`、`class` 语句（用 `:::`）。
- 除 `%% title:` 外不写注释；标签内出现 `%%` 会截断内容。
- 不在 `flowchart` 末尾补 `end`。

### 5.6 症状 → 修法

| 症状 | 原因 | 修法 |
|---|---|---|
| `Parse error on line N` | 标签里有未加引号的括号/空格/冒号，或用了保留字 ID | 给标签加引号；改 ID |
| `Expecting 'SPACE'` | 把 `style` / `class` / `subgraph` 当成了节点 ID | 换语义前缀，如 `svc_style` |
| 报 `end` 相关错误 | ID 叫 `end`，或 `subgraph` 少/多一个 `end` | 改 ID；成对检查 |
| 图缩成一条线、字小到看不清 | 横向层数太多，宽度超过容器 | 换 `TD`、删节点或拆图 |
| 连线穿过标签 | 跨组边过多，或节点顺序与流向相反 | 重排节点；减少跨组边 |
| 子图 `direction` 不生效 | 子图存在跨组边 | 删掉 `direction`，按父图方向排 |
| 标签显示 `#quot;` 原文 | `#` 被转义或实体没生效 | 只写一次实体；或直接改写掉引号 |
| 节点异常宽 | 文案超 14em，或一行塞了句子 | 改写成两行短语 |
| 文字被裁切/溢出卡片 | 用了节点 `style` 固定宽高，或宿主 CSS 覆盖 | 删固定宽高；用 `<br/>` 和预算 |

### 5.7 交付前自检（全过才输出）

- [ ] `%%{init}%%` 在第 1 行，单行合法 JSON，含 `"look": "classic"`。
- [ ] flowchart 的所有节点、边、分组标题都有双引号（sequence/state 按各自语法除外）。
- [ ] 标签内没有裸 `"`、`\n`、`|`、`;`、反引号、`[ ] { }`、裸 `< >`；`|` 只作为边标签分隔符出现。
- [ ] 没有保留字 ID；ID 符合 `^[a-z][a-z0-9_]{0,15}$`。
- [ ] 每个节点恰好一个 `:::class`，`classDef` 块在节点之前。
- [ ] 节点 ≤ 15、边 ≤ 18、单节点度 ≤ 4、分组 ≤ 4。
- [ ] 文案在 §3.4 预算内；每节点 `<br/>` ≤ 1；边标签单行。
- [ ] 无嵌套分组；无跨 3 组的边；有跨组边时没有写 `direction`。
- [ ] 无交叉边；同一对节点只有一条边；回头边最多 1 条。
- [ ] 估算宽度 ≤ 1100px，或已经换 `TD` / 拆图。
- [ ] 用 `mermaid.parse`、`mmdc` 或宿主预览验证通过；失败处已简化，不是“应该可以”。

任何一项为否：继续改，不要输出。

## 6. 标准示例

下单主链路：9 个节点、8 条边、5 层，入口/核心/存储/异步/异常/外部六类齐全。14px 下约 **670 × 663**，680px 栏宽内不需要缩放。

```mermaid
%%{init: {"theme": "base", "look": "classic", "themeVariables": {"background": "transparent", "fontFamily": "PingFang SC, Microsoft YaHei, Segoe UI, sans-serif", "fontSize": "14px", "lineColor": "#94a3b8", "textColor": "#334155", "primaryColor": "#e0e7ff", "primaryTextColor": "#0f172a", "primaryBorderColor": "#4f46e5", "clusterBkg": "#f8fafc", "clusterBorder": "#e2e8f0", "edgeLabelBackground": "#ffffff", "titleColor": "#475569", "actorBkg": "#e0e7ff", "actorBorder": "#4f46e5", "actorTextColor": "#312e81", "signalColor": "#94a3b8", "signalTextColor": "#334155", "noteBkgColor": "#fef3c7", "noteBorderColor": "#b45309", "noteTextColor": "#78350f", "labelBoxBkgColor": "#f8fafc"}, "flowchart": {"curve": "basis", "nodeSpacing": 30, "rankSpacing": 46, "padding": 12, "diagramPadding": 14, "htmlLabels": true, "wrappingWidth": 240, "useMaxWidth": true}}}%%
%% title: 下单请求主链路
flowchart TD
  classDef entry fill:#cffafe,stroke:#0e7490,stroke-width:1.5px,color:#164e63
  classDef core fill:#e0e7ff,stroke:#4f46e5,stroke-width:1.5px,color:#312e81
  classDef data fill:#fef3c7,stroke:#b45309,stroke-width:1.5px,color:#78350f
  classDef async fill:#ede9fe,stroke:#7c3aed,stroke-width:1.5px,color:#4c1d95
  classDef error fill:#ffe4e6,stroke:#be123c,stroke-width:1.5px,color:#881337
  classDef external fill:#f1f5f9,stroke:#94a3b8,stroke-width:1.5px,color:#334155,stroke-dasharray:4 3
  linkStyle default stroke:#94a3b8,stroke-width:1.5px

  client(["客户端"]):::external

  gw["API 网关"]:::entry
  api["订单服务"]:::core
  check{"库存充足?"}:::core
  cache[("Redis<br/>热点缓存")]:::data
  db[("PostgreSQL<br/>订单主库")]:::data
  reject["返回 409"]:::error
  mq[["Kafka<br/>订单事件"]]:::async
  worker["履约 Worker"]:::core

  client --> gw
  gw --> api
  api --> cache
  api --> check
  check -->|"是"| db
  check -->|"否"| reject
  api -.->|"下单事件"| mq
  mq --> worker
```

这张图为什么合格：

- 主路径（客户端 → 网关 → 订单服务 → 判断 → 主库）在同一条视觉轴上，异常和异步在两侧。
- 判断只有两条出边，标签是单字“是/否”，没有把条件塞进节点。
- 存储用圆柱，异步用双线框，失败用玫红；三类编码互相独立。
- 没有 `subgraph`：节点只有 9 个，加框只会增加噪声。

## 7. 分组示例

按部署边界分三层：3 个组、每组 2 个节点、6 条跨边界边（客户端入口 1 条，服务层 → 数据层 3 条）。14px 下约 **462 × 678**。

```mermaid
%%{init: {"theme": "base", "look": "classic", "themeVariables": {"background": "transparent", "fontFamily": "PingFang SC, Microsoft YaHei, Segoe UI, sans-serif", "fontSize": "14px", "lineColor": "#94a3b8", "textColor": "#334155", "primaryColor": "#e0e7ff", "primaryTextColor": "#0f172a", "primaryBorderColor": "#4f46e5", "clusterBkg": "#f8fafc", "clusterBorder": "#e2e8f0", "edgeLabelBackground": "#ffffff", "titleColor": "#475569", "actorBkg": "#e0e7ff", "actorBorder": "#4f46e5", "actorTextColor": "#312e81", "signalColor": "#94a3b8", "signalTextColor": "#334155", "noteBkgColor": "#fef3c7", "noteBorderColor": "#b45309", "noteTextColor": "#78350f", "labelBoxBkgColor": "#f8fafc"}, "flowchart": {"curve": "basis", "nodeSpacing": 30, "rankSpacing": 46, "padding": 12, "diagramPadding": 14, "htmlLabels": true, "wrappingWidth": 240, "useMaxWidth": true}}}%%
%% title: 按部署边界分层的订单系统
flowchart TD
  classDef entry fill:#cffafe,stroke:#0e7490,stroke-width:1.5px,color:#164e63
  classDef core fill:#e0e7ff,stroke:#4f46e5,stroke-width:1.5px,color:#312e81
  classDef data fill:#fef3c7,stroke:#b45309,stroke-width:1.5px,color:#78350f
  classDef async fill:#ede9fe,stroke:#7c3aed,stroke-width:1.5px,color:#4c1d95
  classDef error fill:#ffe4e6,stroke:#be123c,stroke-width:1.5px,color:#881337
  classDef external fill:#f1f5f9,stroke:#94a3b8,stroke-width:1.5px,color:#334155,stroke-dasharray:4 3
  linkStyle default stroke:#94a3b8,stroke-width:1.5px

  client(["客户端"]):::external

  subgraph sg_edge["接入层"]
    lb["负载均衡"]:::entry
    gw["API 网关"]:::entry
  end

  subgraph sg_svc["服务层"]
    api["订单服务"]:::core
    pay["支付服务"]:::core
  end

  subgraph sg_data["数据层"]
    db[("PostgreSQL")]:::data
    cache[("Redis")]:::data
  end

  client --> lb
  lb --> gw
  gw --> api
  gw --> pay
  api --> db
  api --> cache
  pay --> db
```

这张图为什么合格：

- 三个组就是三个部署边界，组名可以直接当目录用。
- 每组只有 2 个节点，跨组边只走边界节点；`gw` 扇出 2 条、`api` 扇出 2 条，都在度数上限内。
- 没有给任何组写 `style`，底色和边框统一来自 `clusterBkg` / `clusterBorder`。
- 没有写 `direction`：存在跨组边，写了也不会生效。

## 8. 其他图型

### 8.1 `sequenceDiagram`

- 参与者 ≤ 5，消息 ≤ 12，一行一条。
- 用 `participant id as 显示名`；显示名 ≤ 10em，不加引号，不加 `<br/>`。
- `->>` 表示调用，`-->>` 表示返回；不要全用实线。
- `alt` / `else` / `end` 成对，`end` 独占一行。
- 消息不加句号，不放 URL、JSON、代码。
- 不写 `classDef`：sequence 没有节点类；配色沿用 §2 的 `actorBkg` 等变量。

```mermaid
%%{init: {"theme": "base", "look": "classic", "themeVariables": {"background": "transparent", "fontFamily": "PingFang SC, Microsoft YaHei, Segoe UI, sans-serif", "fontSize": "14px", "lineColor": "#94a3b8", "textColor": "#334155", "primaryColor": "#e0e7ff", "primaryTextColor": "#0f172a", "primaryBorderColor": "#4f46e5", "clusterBkg": "#f8fafc", "clusterBorder": "#e2e8f0", "edgeLabelBackground": "#ffffff", "titleColor": "#475569", "actorBkg": "#e0e7ff", "actorBorder": "#4f46e5", "actorTextColor": "#312e81", "signalColor": "#94a3b8", "signalTextColor": "#334155", "noteBkgColor": "#fef3c7", "noteBorderColor": "#b45309", "noteTextColor": "#78350f", "labelBoxBkgColor": "#f8fafc"}, "flowchart": {"curve": "basis", "nodeSpacing": 30, "rankSpacing": 46, "padding": 12, "diagramPadding": 14, "htmlLabels": true, "wrappingWidth": 240, "useMaxWidth": true}}}%%
sequenceDiagram
  autonumber
  participant C as 客户端
  participant A as 订单服务
  participant D as PostgreSQL
  C->>A: 创建订单
  A->>D: 写入订单
  alt 库存充足
    A->>D: 扣减库存
    D-->>A: 订单号
    A-->>C: 201 Created
  else 库存不足
    A-->>C: 409 Conflict
  end
```

### 8.2 `stateDiagram-v2`

- 一个状态机只描述**一个对象**的生命周期。
- ID 用英文，显示名用 `state "中文" as id`；不要用中文 ID。
- 迁移标签写在冒号后，单行 ≤ 10em；状态标签不走 flowchart 的引号/实体规则，特殊符号直接改写成文字。
- `[*]` 只用于开始/结束；状态数 ≤ 8。
- `end` 是 `state` 复合块的结束符，不能做状态 ID。

```mermaid
%%{init: {"theme": "base", "look": "classic", "themeVariables": {"background": "transparent", "fontFamily": "PingFang SC, Microsoft YaHei, Segoe UI, sans-serif", "fontSize": "14px", "lineColor": "#94a3b8", "textColor": "#334155", "primaryColor": "#e0e7ff", "primaryTextColor": "#0f172a", "primaryBorderColor": "#4f46e5", "clusterBkg": "#f8fafc", "clusterBorder": "#e2e8f0", "edgeLabelBackground": "#ffffff", "titleColor": "#475569", "actorBkg": "#e0e7ff", "actorBorder": "#4f46e5", "actorTextColor": "#312e81", "signalColor": "#94a3b8", "signalTextColor": "#334155", "noteBkgColor": "#fef3c7", "noteBorderColor": "#b45309", "noteTextColor": "#78350f", "labelBoxBkgColor": "#f8fafc"}, "flowchart": {"curve": "basis", "nodeSpacing": 30, "rankSpacing": 46, "padding": 12, "diagramPadding": 14, "htmlLabels": true, "wrappingWidth": 240, "useMaxWidth": true}}}%%
stateDiagram-v2
  state "待支付" as pending
  state "已支付" as paid
  state "已发货" as shipped
  [*] --> pending
  pending --> paid: 支付成功
  paid --> shipped: 出库
  shipped --> [*]
```

### 8.3 `erDiagram` / `classDiagram`

- 用原生语法，不要为了配色把关系图塞进 `flowchart`。
- 关系标签用 1 个动词，≤ 2 个词：`places`、`contains`。
- `classDef` 不是所有图型都支持；不确定就保持默认主题，先把结构画对。
- 输出前执行 §5.7 中适用的项：预算、保留字、渲染验证；引号规则按该图型自己的语法。

## 9. 宿主适配

### 9.1 独立浅色渲染（默认）

mermaid.live、VS Code 预览、导出 SVG/PNG、浅色文档：完整使用 §2 + §3。

### 9.2 主题托管 / 深色模式

宿主自己切换深浅色时（VitePress、带主题的文档站），不要把浅色写死在 `init` 里：

- 保留 `theme`、`look`、`fontFamily`、`fontSize`、`flowchart` 的布局参数；删掉 `themeVariables` 里的颜色键，让宿主提供底色和文字色。
- 如果宿主已经注入 `classDef`，优先用宿主的类名，不要重复定义。例如本仓库的 `Mermaid.vue` 注入 `frontend` / `backend` / `database` / `cloud` / `security` / `messagebus` / `external`，并支持 `%% title:`；此时写 `api["订单服务"]:::backend`，把 `%% title:` 放在 `init` 之后。
- 宿主若会自动横竖换向，标签里不要写“左边/右边”“上方/下方”，用“上游/下游”代替。
- **本仓库的落地规范**见 [references/k8s-handbook-layout.md](references/k8s-handbook-layout.md)：688px 正文栏、5 步以上线性流程用 StepRows 两行 U 型、禁止全出血与暗色分组面板。提交前运行 `npm run lint:mermaid`。

### 9.3 GitHub 与导出

- GitHub：`<br/>`、`classDef`、实体都可用；`init` 可能被限制，布局参数失效时仍要保证 9 个节点以内、标签不超预算。
- 导出 PNG/SVG：把 `useMaxWidth` 改成 `false`，背景设白色，2 倍分辨率导出；导出后按 100% 检查最小字号，不要只看缩略图。
- 截图/嵌入文档前，确认图宽 ≤ 正文栏宽；否则读者只会看到一张缩小的糊图。

## 10. 一句话总结

写 Mermaid 时只记三件事：**引号包住每个标签，预算管住每个节点，一张图只回答一个问题。**
