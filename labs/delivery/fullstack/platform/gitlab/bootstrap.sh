#!/usr/bin/env bash
# 在 GitLab 中创建 shop 组与五个仓库、推送代码、配置 webhook，并把 CI / Argo CD 用的令牌写进集群。
set -euo pipefail

GITLAB_URL="${GITLAB_URL:-http://gitlab.home.arpa}"
# 集群内地址：Tekton、Argo CD 与 webhook 都用它，不依赖 *.home.arpa 的 DNS
GITLAB_INTERNAL="${GITLAB_INTERNAL:-http://gitlab.gitlab.svc.cluster.local}"
GITLAB_NS="${GITLAB_NS:-gitlab}"
GROUP="${GROUP:-shop}"
LISTENER="${LISTENER:-http://el-shop-listener.tekton-pipelines.svc.cluster.local:8080}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PUSH="${PUSH:-true}"

need() { command -v "$1" >/dev/null || { echo "缺少 $1"; exit 1; }; }
need curl
need jq
need kubectl

echo "==> 等待 GitLab 就绪（首次启动需要 5 到 10 分钟）"
kubectl -n "$GITLAB_NS" rollout status statefulset/gitlab --timeout=20m
for _ in $(seq 1 60); do
  if curl -fsS "${GITLAB_URL}/-/readiness" >/dev/null 2>&1; then break; fi
  sleep 5
done

# root 的个人访问令牌：只在本脚本里用，7 天后过期。每次运行先吊销同名旧令牌。
echo "==> 生成 root 引导令牌"
# 首次启动时 readiness 可能早于数据库 seed 完成，先等 root 用户出现
for _ in $(seq 1 60); do
  if kubectl -n "$GITLAB_NS" exec gitlab-0 -- gitlab-rails runner \
       "exit(User.find_by_username('root') ? 0 : 1)" >/dev/null 2>&1; then break; fi
  sleep 10
done
ROOT_TOKEN=$(kubectl -n "$GITLAB_NS" exec gitlab-0 -- gitlab-rails runner "
  u = User.find_by_username('root') or abort('root 用户不存在：检查 gitlab-root Secret 里的密码是否被判为弱口令')
  u.personal_access_tokens.active.where(name: 'shop-bootstrap').each(&:revoke!)
  attrs = { name: 'shop-bootstrap', scopes: %w[api write_repository], expires_at: 7.days.from_now }
  attrs[:organization_id] = Organizations::Organization.first.id if PersonalAccessToken.column_names.include?('organization_id')
  t = u.personal_access_tokens.create!(attrs)
  puts t.token
" | tail -1)
[[ -n "$ROOT_TOKEN" ]] || { echo "!! 令牌生成失败"; exit 1; }

api() { curl -fsS -H "PRIVATE-TOKEN: ${ROOT_TOKEN}" "$@"; }
enc() { jq -rn --arg v "$1" '$v|@uri'; }

# webhook 指向集群内的 EventListener，GitLab 默认禁止请求内网地址，需要管理员放行
echo "==> 允许 webhook 访问集群内地址"
api -X PUT "${GITLAB_URL}/api/v4/application/settings" \
  --data "allow_local_requests_from_web_hooks_and_services=true" >/dev/null

echo "==> 创建组 ${GROUP}"
GROUP_ID=$(api "${GITLAB_URL}/api/v4/groups/$(enc "$GROUP")" 2>/dev/null | jq -r '.id // empty' || true)
if [[ -z "$GROUP_ID" ]]; then
  GROUP_ID=$(api -X POST "${GITLAB_URL}/api/v4/groups" \
    --data-urlencode "name=${GROUP}" --data-urlencode "path=${GROUP}" \
    --data "visibility=private" | jq -r '.id')
fi

project_id() { api "${GITLAB_URL}/api/v4/projects/$(enc "${GROUP}/$1")" 2>/dev/null | jq -r '.id // empty' || true; }

for repo in order-service payment-service inventory-service web shop-deploy; do
  if [[ -z "$(project_id "$repo")" ]]; then
    api -X POST "${GITLAB_URL}/api/v4/projects" \
      --data-urlencode "name=${repo}" --data-urlencode "path=${repo}" \
      --data "namespace_id=${GROUP_ID}&visibility=private&default_branch=main&initialize_with_readme=false" >/dev/null
    echo "==> 创建仓库 ${GROUP}/${repo}"
  else
    echo "==> 仓库 ${GROUP}/${repo} 已存在"
  fi
done

push_dir() {
  local src="$1" repo="$2" work="$3"
  mkdir -p "$work"
  tar -C "$src" --exclude='.git' --exclude='target' -cf - . | tar -C "$work" -xf -
  git -C "$work" init -q -b main
  git -C "$work" add -A
  git -C "$work" -c user.name=shop-bootstrap -c user.email=ci@shop.local commit -qm "feat: initial ${repo}"
  git -C "$work" push -q "${GITLAB_URL/:\/\//://oauth2:${ROOT_TOKEN}@}/${GROUP}/${repo}.git" main
  echo "==> 推送 ${repo}"
}

if [[ "$PUSH" == "true" ]]; then
  TMP=$(mktemp -d)
  trap 'rm -rf "$TMP"' EXIT
  for repo in order-service payment-service inventory-service web; do
    src="${ROOT}/services/${repo}"
    [[ -d "$src" ]] || { echo "skip ${repo}: no source"; continue; }
    push_dir "$src" "$repo" "${TMP}/${repo}"
  done
  push_dir "${ROOT}/gitops/shop-deploy" shop-deploy "${TMP}/shop-deploy"
fi

# GitLab 把这个值原样放进 X-Gitlab-Token 头，Tekton 的 gitlab 拦截器逐字比对
echo "==> 配置 webhook"
WEBHOOK_TOKEN=$(kubectl -n tekton-pipelines get secret gitlab-webhook -o jsonpath='{.data.token}' 2>/dev/null | base64 -d || true)
if [[ -z "$WEBHOOK_TOKEN" ]]; then
  WEBHOOK_TOKEN=$(head -c 24 /dev/urandom | base64 | tr -d '/+=' | head -c 32)
  kubectl -n tekton-pipelines create secret generic gitlab-webhook --from-literal=token="$WEBHOOK_TOKEN"
fi
for repo in order-service payment-service inventory-service web; do
  pid=$(project_id "$repo")
  # 先删同地址的旧 hook，保证重复运行后只有一个
  for hid in $(api "${GITLAB_URL}/api/v4/projects/${pid}/hooks" | jq -r --arg u "$LISTENER" '.[] | select(.url == $u) | .id'); do
    api -X DELETE "${GITLAB_URL}/api/v4/projects/${pid}/hooks/${hid}" >/dev/null
  done
  # 应用设置在每个 Puma worker 里有缓存，刚放行内网地址后的一两分钟内偶尔仍返回 422，重试即可
  for attempt in $(seq 1 12); do
    if out=$(curl -sS -w '\n%{http_code}' -H "PRIVATE-TOKEN: ${ROOT_TOKEN}" -X POST \
          "${GITLAB_URL}/api/v4/projects/${pid}/hooks" \
          --data-urlencode "url=${LISTENER}" --data-urlencode "token=${WEBHOOK_TOKEN}" \
          --data "push_events=true&push_events_branch_filter=main&enable_ssl_verification=false") \
       && [[ "${out##*$'\n'}" == 201 ]]; then
      break
    fi
    (( attempt < 12 )) || { echo "!! 创建 webhook 失败：${out%$'\n'*}"; exit 1; }
    sleep 10
  done
  echo "==> ${repo} -> EventListener"
done

# shop-deploy 的项目访问令牌：Tekton 写回镜像 tag，Argo CD 只读拉取，权限都只限这一个仓库
echo "==> 创建 shop-deploy 访问令牌"
DEPLOY_ID=$(project_id shop-deploy)
EXPIRES=$(date -u -d '+365 days' +%F 2>/dev/null || date -u -v+365d +%F)
new_token() {
  local body tok
  body=$(curl -sS -H "PRIVATE-TOKEN: ${ROOT_TOKEN}" -X POST "${GITLAB_URL}/api/v4/projects/${DEPLOY_ID}/access_tokens" \
    --data-urlencode "name=$1" --data "scopes[]=$2&access_level=$3&expires_at=${EXPIRES}")
  tok=$(jq -r '.token // empty' <<<"$body" 2>/dev/null || true)
  [[ -n "$tok" ]] || { echo "!! 创建项目访问令牌 $1 失败：$(jq -c 'del(.token)' <<<"$body" 2>/dev/null || echo "$body")" >&2; exit 1; }
  printf '%s' "$tok"
}
GIT_TOKEN=$(new_token tekton-ci write_repository 40)
ARGO_TOKEN=$(new_token argocd read_repository 20)

GIT_TOKEN="$GIT_TOKEN" "${ROOT}/scripts/ci-secrets.sh"

if kubectl get namespace argocd >/dev/null 2>&1; then
  kubectl -n argocd apply -f - <<EOF
apiVersion: v1
kind: Secret
metadata:
  name: repo-shop-deploy
  namespace: argocd
  labels:
    argocd.argoproj.io/secret-type: repository
type: Opaque
stringData:
  type: git
  url: ${GITLAB_INTERNAL}/${GROUP}/shop-deploy.git
  username: oauth2
  password: ${ARGO_TOKEN}
EOF
  echo "==> Argo CD 仓库凭据已写入 argocd/repo-shop-deploy"
else
  echo "!! argocd 命名空间不存在，装好 Argo CD 后重新运行本脚本写入仓库凭据"
fi

echo
echo "完成。仓库地址：${GITLAB_URL}/${GROUP}"
