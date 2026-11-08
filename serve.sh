#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

if [ ! -d .venv ]; then
  python3 -m venv .venv
fi
. .venv/bin/activate

pip install -q -r requirements.txt
sphinx-build -b html -W --keep-going docs _build/html
exec python3 server.py _build/html
