#!/usr/bin/env bash
# 在 Tekton 命名空间创建/更新 ci-secrets 的单个 key，不会覆盖其他 key。
# 由 harbor/gitlab 的 bootstrap 脚本调用，也可以手工执行：
#   HARBOR_USERNAME='robot$ci' HARBOR_PASSWORD=... ./scripts/ci-secrets.sh
set -euo pipefail

NS="${NS:-tekton-pipelines}"
kubectl get namespace "$NS" >/dev/null 2>&1 || {
  echo "命名空间 $NS 不存在，先安装 Tekton"; exit 1
}

kubectl -n "$NS" get secret ci-secrets >/dev/null 2>&1 || \
  kubectl -n "$NS" create secret generic ci-secrets >/dev/null

patch_key() {
  local key="$1" value="$2"
  [[ -n "$value" ]] || return 0
  local b64
  b64=$(printf '%s' "$value" | base64 | tr -d '\n')
  kubectl -n "$NS" patch secret ci-secrets --type=merge \
    -p "{\"data\":{\"${key}\":\"${b64}\"}}" >/dev/null
  echo "==> ci-secrets/${key} 已更新"
}

patch_key harbor-username "${HARBOR_USERNAME:-}"
patch_key harbor-password "${HARBOR_PASSWORD:-}"
patch_key git-token "${GIT_TOKEN:-}"

# 只列出已有的键，不打印值
# shellcheck disable=SC2016 # go-template 本来就要原样传给 kubectl
echo "==> ci-secrets 现有键：$(kubectl -n "$NS" get secret ci-secrets -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}')"
