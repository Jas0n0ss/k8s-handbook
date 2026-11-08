#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if [ -z "${CLOUDFLARE_API_TOKEN:-}" ] || [ -z "${CLOUDFLARE_ACCOUNT_ID:-}" ]; then
  echo "缺少 CLOUDFLARE_API_TOKEN 或 CLOUDFLARE_ACCOUNT_ID" >&2
  exit 1
fi

if [ ! -d .venv ]; then
  python3 -m venv .venv
fi
. .venv/bin/activate

pip install -q -r requirements.txt
sphinx-build -b html -W --keep-going docs _build/html

npx --yes wrangler@4.156.0 pages deploy _build/html \
  --project-name=k8s-handbook \
  --branch=main
