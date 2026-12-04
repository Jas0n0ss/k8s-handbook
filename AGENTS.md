# AGENTS.md

本仓库的协作约定：**改动做完就自动走完整发布链路，不要每步停下来问。**

## 自动发布流程

每次完成改动后按顺序执行：

1. **构建校验**：`npm run build`。VitePress 遇到失效的站内链接会直接构建失败，必须先通过再继续。
2. **提交**：只 `git add` 本次改动涉及的文件，不要 `git add -A` 把无关的未跟踪目录一起带上。commit message 用中文，沿用现有风格（`docs: ...`、`feat: ...`、`fix: ...`、`chore: ...`）。
3. **推送**：`git push origin main`。`main` 是唯一长期分支，不新建分支、不建 PR。
4. **部署**：推送后由 GitHub Actions（[`.github/workflows/deploy.yml`](.github/workflows/deploy.yml)）自动构建并部署到 Cloudflare Pages 项目 `k8s-handbook`，不需要手动跑 `deploy.sh`。
5. **确认**：用 `gh run list --limit 1` 或 `gh api repos/Jas0n0ss/k8s-handbook/actions/runs` 确认这次部署成功；失败就修好再推一次，并在回复里说明原因。

## 表格

所有表格遵守 [TABLE_GUIDE.md](TABLE_GUIDE.md)：`table-layout: auto`、单元格自动换行、688px 内不横向滚动。新增或修改表格后跑 `npm run lint:tables`，再按下面的发布流程走。

## 边界

- 不手动执行 `npx wrangler pages deploy`，除非 CI 不可用且用户明确要求。
- 不删除或改名 `main` 分支。
- 涉及内容改动时遵守 [CONTENT_GUIDE.md](CONTENT_GUIDE.md)；新增文章要登记到 [`docs/.vitepress/sidebar.ts`](docs/.vitepress/sidebar.ts)。
- `labs/` 下与本轮无关的未跟踪文件不要顺手提交。
