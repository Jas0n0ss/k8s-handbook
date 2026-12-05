#!/usr/bin/env bash
# 兼容入口：等价于 SSH_USER=rocky ./node-k3s.sh。
# 新脚本请直接用 node-k3s.sh（Rocky / Ubuntu / openEuler 通用）。
set -euo pipefail
exec env SSH_USER="${SSH_USER:-rocky}" "$(cd "$(dirname "$0")" && pwd)/node-k3s.sh" "$@"
