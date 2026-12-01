#!/usr/bin/env bash
# 本地开发预览（热更新）：http://localhost:5173/
set -euo pipefail
cd "$(dirname "$0")"
[ -d node_modules ] || npm ci
exec npm run dev
