#!/usr/bin/env bash
# 在 Gitea 中创建仓库、推送代码并配置 webhook。
set -euo pipefail

GITEA_URL="${GITEA_URL:-http://gitea.home.arpa}"
GITEA_USER="${GITEA_USER:-shopadmin}"
GITEA_PASSWORD="${GITEA_PASSWORD:-ChangeMe-Gitea}"
ORG="${ORG:-shop}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PUSH="${PUSH:-true}"

api() { curl -fsS -u "${GITEA_USER}:${GITEA_PASSWORD}" -H 'Content-Type: application/json' "$@"; }

echo "==> 等待 Gitea"
for _ in $(seq 1 60); do
  if curl -fsS "${GITEA_URL}/api/v1/version" >/dev/null 2>&1; then break; fi
  sleep 3
done

for repo in order-service payment-service inventory-service web shop-deploy; do
  echo "==> 创建仓库 ${ORG}/${repo}"
  api -X POST "${GITEA_URL}/api/v1/user/repos" \
    -d "{\"name\":\"${repo}\",\"private\":true,\"auto_init\":false,\"default_branch\":\"main\"}" >/dev/null || true
done

if [[ "$PUSH" == "true" ]]; then
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  for repo in order-service payment-service inventory-service web; do
    src="${ROOT}/services/${repo}"
    [[ -d "$src" ]] || { echo "skip ${repo}: no source"; continue; }
    work="${TMP}/${repo}"
    mkdir -p "$work"
    tar -C "$src" --exclude='.git' --exclude='target' -cf - . | tar -C "$work" -xf -
    git -C "$work" init -q -b main
    git -C "$work" add -A
    git -C "$work" -c user.name=shopadmin -c user.email=ci@shop.local \
      commit -qm "feat: initial ${repo}"
    git -C "$work" push -q \
      "http://${GITEA_USER}:${GITEA_PASSWORD}@${GITEA_URL#*://}/${ORG}/${repo}.git" main
    echo "==> 推送 ${repo}"
  done

  work="${TMP}/shop-deploy"
  mkdir -p "$work"
  tar -C "${ROOT}/gitops/shop-deploy" --exclude='.git' -cf - . | tar -C "$work" -xf -
  git -C "$work" init -q -b main
  git -C "$work" add -A
  git -C "$work" -c user.name=shopadmin -c user.email=ci@shop.local \
    commit -qm "feat: initial deploy repo"
  git -C "$work" push -q \
    "http://${GITEA_USER}:${GITEA_PASSWORD}@${GITEA_URL#*://}/${ORG}/shop-deploy.git" main
  echo "==> 推送 shop-deploy"
fi

echo "==> 配置 webhook"
for repo in order-service payment-service inventory-service web; do
  api -X POST "${GITEA_URL}/api/v1/repos/${ORG}/${repo}/hooks" -d '{
    "type": "gitea",
    "active": true,
    "events": ["push"],
    "config": {
      "url": "http://el-shop-listener.tekton-pipelines.svc.cluster.local:8080",
      "content_type": "json",
      "http_method": "post"
    }
  }' >/dev/null || true
  echo "==> ${repo} -> EventListener"
done

echo "==> 创建 CI token"
api -X DELETE "${GITEA_URL}/api/v1/users/${GITEA_USER}/tokens/tekton-ci" >/dev/null 2>&1 || true
TOKEN_JSON=$(api -X POST "${GITEA_URL}/api/v1/users/${GITEA_USER}/tokens" \
  -d '{"name":"tekton-ci"}')
GIT_TOKEN=$(echo "$TOKEN_JSON" | yq -r '.sha1 // .token // ""')
if [[ -n "$GIT_TOKEN" && "$GIT_TOKEN" != "null" ]]; then
  GIT_TOKEN="$GIT_TOKEN" "${ROOT}/scripts/ci-secrets.sh"
else
  echo "!! token 创建失败，手工在 Gitea 生成后运行：GIT_TOKEN=... scripts/ci-secrets.sh"
fi

echo
echo "完成。仓库地址：${GITEA_URL}/${ORG}"
