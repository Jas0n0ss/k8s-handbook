# 内容写作规范

本站使用 **Sphinx + MyST Markdown + sphinx-rtd-theme**，使用 Sphinx 构建为静态站点，部署到 Cloudflare Pages。

## 层级结构

- `docs/index.md`：首页，包含总 `toctree`。
- `docs/part1.md` … `part5.md`：五个学习层级，包含本篇导读和章节 `toctree`。
- `docs/<topic>/<chapter>.md`：章节正文，H1 为章节标题，H2/H3 为知识点。
- 章节必须被某一级 `toctree` 收录，否则 Sphinx 构建会警告。

`part` 页面的 `toctree` 不要写 `:numbered:`；编号由首页总 `toctree` 统一分配，否则会触发 `toc.secnum` 警告。

## 章节骨架

```markdown
# 章节标题

> 两到三句话的章节导语。

:层级: L2 · 核心
:难度: 进阶
:预计: 45 分钟
:前置: Pod 与容器

## 你将学到

## 核心概念

### 子概念

```{code-block} yaml
:caption: demo.yaml

apiVersion: ...
```

:::{note} 提示
内容
:::

## 动手实验

## 常见问题与排错

## 进阶挑战

## 小结

## 延伸阅读
```

## 约定

- 使用标准 MyST 语法，不引入自定义 CSS/JS。
- 代码块带文件名时使用 `{code-block} <lang>` + `:caption:`。
- 图表以 SVG 预渲染在 `docs/_images/diagrams/`，文章用 `![架构图](../_images/diagrams/xxx.svg)` 引用；站点与 GitHub 都不依赖客户端脚本。
- 修改图表时，用本地 Mermaid 运行时重新生成对应 SVG，再替换图片文件。
- 站内链接写相对 extensionless 路径，例如 `../core/pod`；`myst_all_links_external = True` 保证这些链接按普通链接渲染，Cloudflare Pages 会自动映射到 `.html` 文件。
- 提示使用 `:::{note}` / `:::{warning}` / `:::{admonition}`，不写 MkDocs 的 `!!!`。
- 每页 H1 唯一；标题层级不要跳跃（H2 后不要直接 H4）。
- 不写版权声明、公众号二维码、广告。

## 构建检查

```bash
sphinx-build -b html -W --keep-going docs _build/html
```

`-W` 会把警告当作错误；提交前必须通过。
