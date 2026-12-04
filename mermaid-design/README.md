# mermaid-design

本仓库的 Mermaid 图表设计 Skill，包含通用规则与本仓库的落地规范。

| 文件 | 用途 |
| --- | --- |
| `SKILL.md` | 通用设计规范：图型、预算、色板、语法护栏、自检 |
| `references/k8s-handbook-layout.md` | 本仓库落地规范：688px 正文栏、两行布局、宿主语义类、反模式 |
| `scripts/check-mermaid.mjs` | 扫描 `docs/**/*.md` 的 Mermaid 块，检查标题、禁用样式、节点/边预算、长标签等 |
| `docs/.vitepress/theme/StepRows.vue` | 5 步以上单线流程的两行 U 型卡片组件（不属于 Mermaid，但本仓库布局规范的一部分） |

```bash
npm run lint:mermaid
npm run build
```

新增或修改图表时，先读 `references/k8s-handbook-layout.md`，再跑 lint 与 build。发布流程见仓库根目录 `AGENTS.md`。
