#!/usr/bin/env bash
# 创建 Harbor 项目、机器人账号，并生成 CI 用的 dockerconfigjson。
set -euo pipefail

HARBOR_URL="${HARBOR_URL:-https://harbor.home.arpa}"
HARBOR_ADMIN="${HARBOR_ADMIN:-admin}"
HARBOR_ADMIN_PASSWORD="${HARBOR_ADMIN_PASSWORD:-ChangeMe-Harbor}"
PROJECT="${PROJECT:-shop}"
ROBOT_NAME="${ROBOT_NAME:-ci}"

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CURL=(curl -k -fsS -u "${HARBOR_ADMIN}:${HARBOR_ADMIN_PASSWORD}")

echo "==> 创建项目 ${PROJECT}"
"${CURL[@]}" -X POST "${HARBOR_URL}/api/v2.0/projects" \
  -H 'Content-Type: application/json' \
  -d "{\"project_name\":\"${PROJECT}\",\"public\":false}" >/dev/null || true

echo "==> 创建机器人账号 robot\$${ROBOT_NAME}"
ROBOT=$("${CURL[@]}" -X POST "${HARBOR_URL}/api/v2.0/robots" \
  -H 'Content-Type: application/json' \
  -d "{\"name\":\"${ROBOT_NAME}\",\"duration\":-1,\"level\":\"project\",\"permissions\":[{\"kind\":\"project\",\"namespace\":\"${PROJECT}\",\"access\":[{\"resource\":\"repository\",\"action\":\"push\"},{\"resource\":\"repository\",\"action\":\"pull\"},{\"resource\":\"tag\",\"action\":\"create\"},{\"resource\":\"artifact\",\"action\":\"read\"}]}]}" 2>/dev/null || true)

NAME=$(echo "$ROBOT" | yq -r '.name // ""' 2>/dev/null)
SECRET=$(echo "$ROBOT" | yq -r '.secret // ""' 2>/dev/null)
if [[ -z "$NAME" || -z "$SECRET" ]]; then
  echo "!! robot \$${ROBOT_NAME} 已存在，Harbor 不会再次返回 secret。"
  echo "   保留现有 ci-secrets / harbor-pull；如需轮换，先在 Harbor 控制台删除旧机器人再重跑。"
  exit 0
fi
echo "robot: ${NAME}"

AUTH=$(printf '%s:%s' "$NAME" "$SECRET" | base64 | tr -d '\n')
DOCKERCFG="{\"auths\":{\"harbor.home.arpa\":{\"username\":\"${NAME}\",\"password\":\"${SECRET}\",\"auth\":\"${AUTH}\"}}}"

for ns in shop tekton-pipelines observability; do
  kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n "$ns" create secret generic harbor-pull \
    --type=kubernetes.io/dockerconfigjson \
    --from-literal=.dockerconfigjson="$DOCKERCFG" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  echo "==> 已写入 ${ns}/harbor-pull"
done

kubectl -n tekton-pipelines create secret generic harbor-push \
  --type=kubernetes.io/dockerconfigjson \
  --from-literal=.dockerconfigjson="$DOCKERCFG" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "==> 已写入 tekton-pipelines/harbor-push"

HARBOR_USERNAME="$NAME" HARBOR_PASSWORD="$SECRET" "$ROOT/scripts/ci-secrets.sh"
