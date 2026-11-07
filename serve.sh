#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if [ ! -d .venv ]; then
  python3 -m venv .venv
fi
. .venv/bin/activate

pip install -q -r requirements.txt
sphinx-build -b html docs _build/html
echo "→ http://127.0.0.1:8000"
exec python3 -m http.server 8000 --directory _build/html
