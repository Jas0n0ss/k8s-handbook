#!/usr/bin/env bash
# 创建 Harbor 项目、机器人账号，并生成 CI 用的 dockerconfigjson。
set -euo pipefail

HARBOR_URL="${HARBOR_URL:-https://harbor.home.arpa}"
HARBOR_ADMIN="${HARBOR_ADMIN:-admin}"
HARBOR_ADMIN_PASSWORD="${HARBOR_ADMIN_PASSWORD:-ChangeMe-Harbor}"
PROJECT="${PROJECT:-shop}"
ROBOT_NAME="${ROBOT_NAME:-ci}"

CURL=(curl -k -fsS -u "${HARBOR_ADMIN}:${HARBOR_ADMIN_PASSWORD}")

echo "==> 创建项目 ${PROJECT}"
"${CURL[@]}" -X POST "${HARBOR_URL}/api/v2.0/projects" \
  -H 'Content-Type: application/json' \
  -d "{\"project_name\":\"${PROJECT}\",\"public\":false}" >/dev/null || true

echo "==> 创建机器人账号 robot\$${ROBOT_NAME}"
ROBOT=$("${CURL[@]}" -X POST "${HARBOR_URL}/api/v2.0/robots" \
  -H 'Content-Type: application/json' \
  -d "{\"name\":\"${ROBOT_NAME}\",\"duration\":-1,\"level\":\"project\",\"permissions\":[{\"kind\":\"project\",\"namespace\":\"${PROJECT}\",\"access\":[{\"resource\":\"repository\",\"action\":\"push\"},{\"resource\":\"repository\",\"action\":\"pull\"},{\"resource\":\"tag\",\"action\":\"create\"},{\"resource\":\"artifact\",\"action\":\"read\"}]}]}")

NAME=$(echo "$ROBOT" | yq -r '.name')
SECRET=$(echo "$ROBOT" | yq -r '.secret')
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

echo
echo "把下面两项写进 ci/tekton/08-secrets.example.yaml 生成的 Secret："
echo "  harbor-username: ${NAME}"
echo "  harbor-password: ${SECRET}"
