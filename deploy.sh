#!/usr/bin/env bash
# 构建并上传到 Cloudflare Pages 项目 k8s-handbook。
# 需要先 `npx wrangler login`，或设置 CLOUDFLARE_API_TOKEN 与 CLOUDFLARE_ACCOUNT_ID。
set -euo pipefail
cd "$(dirname "$0")"
npm ci
npm run build
npx --yes wrangler@4 pages deploy docs/.vitepress/dist --project-name=k8s-handbook --branch=main
