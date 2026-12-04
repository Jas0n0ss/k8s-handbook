# 表格规范

本仓库所有 Markdown 表格共用一套自适应布局，目标是：**表格始终落在 688px 正文栏内，文字自动换行，长内容列自动变宽，短内容列自动收窄。**

## 1. 布局契约

CSS 统一在 `docs/.vitepress/theme/style.css` 维护：

```css
.vp-doc table {
  width: 100%;
  max-width: 100%;
  table-layout: auto;
}
.vp-doc th,
.vp-doc td {
  white-space: normal;
  overflow-wrap: anywhere;
  word-break: break-word;
  padding: 8px 10px;
  vertical-align: top;
}
.vp-doc th:first-child,
.vp-doc td:first-child {
  min-width: 96px;
}
```

规则：

| 项 | 规则 |
| --- | --- |
| 列宽 | `table-layout: auto`，由浏览器按内容分配；不要写固定百分比、固定像素或 `table-layout: fixed` |
| 换行 | 单元格、表头、行内 code 全部允许换行；禁止 `white-space: nowrap` |
| 第一列 | 通常放工具名、键名、路径，最小宽度 96px；短名字不被拆开 |
| 长内容 | 自动占更宽；路径/命令允许在单元格内断行 |
| 列数 | 尽量 ≤6；超过 6 列拆成两张表，或把细节移到 `::: details` |
| 表头 | 用 2–6 个字的名词；长表头允许换行，不靠缩字号解决 |
| 对齐 | 默认左对齐、顶部对齐；数字列可右对齐，但不强制 |

## 2. 内容写法

- 不要为了“对齐好看”在单元格里塞大量 `<br/>`；让浏览器自动换行。
- 单个单元格建议 ≤3 行；超过 3 行说明列太窄或内容太细，拆表/精简。
- 长命令和路径放在反引号里，允许断行；不要用 `&nbsp;` 阻止换行。
- 不要在表格里写 `style="width:..."`、`nowrap` 或固定列宽。
- 表头不能为空；空单元格统一写 `—`，不要留不可见空白。

## 3. 验收

```bash
npm run lint:tables
npm run build
```

- `lint:tables` 检查列数、表头、超长单元格和禁用样式。
- 在 1440px 视口确认：

```js
document.documentElement.scrollWidth === document.documentElement.clientWidth
```

- 抽查列宽：短列（工具名）不被拆字，长列（说明/方式）明显更宽；没有一列被压到 2–3 个字宽。
- 不靠缩小字号硬塞；字号统一 14px。

## 4. 修改流程

1. 先读本文件。
2. 新增/修改表格时保持 ≤6 列，单元格写短句。
3. 跑 `npm run lint:tables` 和 `npm run build`。
4. 1440px 下确认无横向滚动，再按 `AGENTS.md` 发布。
