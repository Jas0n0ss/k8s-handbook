#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if [ ! -d .venv ]; then
  python3 -m venv .venv
fi

. .venv/bin/activate
pip install -q -r requirements.txt

echo "→ http://127.0.0.1:8000"
exec mkdocs serve -a 127.0.0.1:8000
