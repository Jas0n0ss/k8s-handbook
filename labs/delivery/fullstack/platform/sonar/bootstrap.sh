#!/usr/bin/env bash
# 等 SonarQube 就绪，改掉默认密码，生成 CI token 并写入 Tekton 命名空间。
set -euo pipefail

URL="${SONAR_URL:-http://sonarqube.sonar.svc.cluster.local:9000}"
OLD_PASSWORD="${SONAR_OLD_PASSWORD:-admin}"
NEW_PASSWORD="${SONAR_ADMIN_PASSWORD:-ChangeMe-Sonar-Admin}"
TOKEN_NAME="${SONAR_TOKEN_NAME:-tekton-ci}"

echo "==> 等待 SonarQube 就绪"
for _ in $(seq 1 120); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$URL/api/system/status" 2>/dev/null || true)
  if [[ "$code" != "000" ]]; then
    break
  fi
  sleep 5
done
code=$(curl -s -o /dev/null -w '%{http_code}' "$URL/api/system/status" 2>/dev/null || true)
[[ "$code" != "000" ]] || { echo "SonarQube 未就绪：$URL"; exit 1; }

echo "==> 认证并修改默认密码"
if curl -fsS -u "admin:${OLD_PASSWORD}" "$URL/api/system/status" >/dev/null 2>&1; then
  curl -fsS -u "admin:${OLD_PASSWORD}" -X POST "$URL/api/users/change_password" \
    --data-urlencode "login=admin" \
    --data-urlencode "previousPassword=${OLD_PASSWORD}" \
    --data-urlencode "password=${NEW_PASSWORD}" >/dev/null
  AUTH="admin:${NEW_PASSWORD}"
else
  AUTH="admin:${NEW_PASSWORD}"
  curl -fsS -u "$AUTH" "$URL/api/system/status" >/dev/null || {
    echo "无法用旧密码或新密码登录，检查 SONAR_ADMIN_PASSWORD"; exit 1
  }
fi

echo "==> 生成 token"
curl -s -u "$AUTH" -X POST "$URL/api/user_tokens/revoke?name=${TOKEN_NAME}" >/dev/null || true
TOKEN=$(curl -fsS -u "$AUTH" -X POST "$URL/api/user_tokens/generate?name=${TOKEN_NAME}" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
[[ -n "$TOKEN" ]] || { echo "token 生成失败"; exit 1; }

kubectl -n tekton-pipelines create secret generic sonar-auth \
  --from-literal=token="$TOKEN" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

echo "==> sonar-auth 已写入 tekton-pipelines"
echo "SonarQube: ${URL}  admin / ${NEW_PASSWORD}"
