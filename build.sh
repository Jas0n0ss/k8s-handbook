#!/usr/bin/env bash
# 安装依赖并构建站点到 docs/.vitepress/dist
set -euo pipefail
cd "$(dirname "$0")"
npm ci
npm run build
echo "→ docs/.vitepress/dist"
