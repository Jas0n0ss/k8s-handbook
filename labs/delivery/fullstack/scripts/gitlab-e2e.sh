#!/usr/bin/env bash
# 在一个空的 kind 集群里端到端验证「代码仓库」这一段：
#   GitLab 部署 → platform/gitlab/bootstrap.sh → push 触发 webhook → Tekton 创建 PipelineRun
#   → gitops 任务用 CI 令牌写回 shop-deploy → Argo CD 用只读令牌拉取私有仓库
# 不覆盖 Harbor、Sonar 与镜像构建，这些在 local-kind.sh 与真实集群里验证。
#
# 用法（需要 docker、kind、kubectl、helm、jq、git）：
#   ./scripts/gitlab-e2e.sh up      建集群并跑完全部断言
#   ./scripts/gitlab-e2e.sh down    删除集群
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER="${CLUSTER:-shop-gitlab}"
REPO_ROOT="$(cd ../../.. && pwd)"
NODE_IMAGE="kindest/node:$(jq -r '.kubernetes.kindNode' "${REPO_ROOT}/versions.json")"
ARGOCD_CHART="$(jq -r '.charts["argo/argo-cd"].version' "${REPO_ROOT}/versions.json")"
PF_PORT="${PF_PORT:-18080}"
GITLAB_URL="http://127.0.0.1:${PF_PORT}"
INTERNAL="http://gitlab.gitlab.svc.cluster.local"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
pass() { printf '\033[1;32mPASS\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31mFAIL\033[0m %s\n' "$*"; exit 1; }

wait_for() { # wait_for <秒> <描述> <命令...>
  local timeout="$1" desc="$2"; shift 2
  local end=$((SECONDS + timeout))
  until "$@" >/tmp/wait_for.out 2>&1; do
    if (( SECONDS >= end )); then tail -30 /tmp/wait_for.out >&2; fail "等待超时：${desc}"; fi
    sleep 5
  done
}

down() { kind delete cluster --name "$CLUSTER"; }

up() {
  log "kind 集群 ${CLUSTER}（${NODE_IMAGE}）"
  kind get clusters | grep -qx "$CLUSTER" || kind create cluster --name "$CLUSTER" --image "$NODE_IMAGE" --wait 120s

  log "GitLab（kind 没有 Longhorn，存储类换成 standard）"
  kubectl kustomize platform/gitlab | sed 's/storageClassName: longhorn/storageClassName: standard/' | kubectl apply -f -

  log "Tekton Pipelines / Triggers"
  kubectl apply -f https://storage.googleapis.com/tekton-releases/pipeline/latest/release.yaml
  kubectl apply -f https://storage.googleapis.com/tekton-releases/triggers/latest/release.yaml
  kubectl -n tekton-pipelines wait --for=condition=Available deploy --all --timeout=300s
  kubectl apply -f https://storage.googleapis.com/tekton-releases/triggers/latest/interceptors.yaml
  kubectl -n tekton-pipelines wait --for=condition=Available deploy --all --timeout=300s
  # webhook 校验器偶尔比 Deployment Ready 晚几秒
  kubectl apply -f ci/tekton/00-namespace.yaml
  wait_for 120 "Tekton webhook" kubectl apply --dry-run=server -k ci/tekton
  kubectl apply -k ci/tekton

  log "Argo CD ${ARGOCD_CHART}"
  helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
  helm upgrade --install argocd argo/argo-cd --version "$ARGOCD_CHART" -n argocd --create-namespace \
    --set dex.enabled=false --set notifications.enabled=false --wait --timeout 10m

  log "等待 GitLab 首次初始化（5 到 15 分钟）"
  kubectl -n gitlab rollout status statefulset/gitlab --timeout=25m
  kubectl -n gitlab port-forward svc/gitlab "${PF_PORT}:80" >/tmp/gitlab-pf.log 2>&1 &
  PF_PID=$!
  trap 'kill $PF_PID 2>/dev/null || true' EXIT
  wait_for 300 "GitLab readiness" curl -fsS "${GITLAB_URL}/-/readiness"

  log "运行 platform/gitlab/bootstrap.sh"
  GITLAB_URL="$GITLAB_URL" bash platform/gitlab/bootstrap.sh

  # ---------- 断言 1：仓库与令牌 ----------
  GIT_TOKEN=$(kubectl -n shop-pipelines get secret ci-secrets -o jsonpath='{.data.git-token}' | base64 -d)
  [[ -n "$GIT_TOKEN" ]] || fail "ci-secrets/git-token 为空"
  # 项目访问令牌的机器人成员是异步加入项目的，刚创建时可能短暂 401
  wait_for 120 "CI 令牌读取 shop-deploy" \
    git ls-remote --exit-code "http://oauth2:${GIT_TOKEN}@127.0.0.1:${PF_PORT}/shop/shop-deploy.git" refs/heads/main
  pass "shop-deploy 已推送，CI 令牌可访问"
  if git ls-remote "http://oauth2:${GIT_TOKEN}@127.0.0.1:${PF_PORT}/shop/order-service.git" >/dev/null 2>&1; then
    fail "CI 令牌不应能访问 order-service（权限应只限 shop-deploy）"
  fi
  pass "CI 令牌访问不到代码仓库，权限只限 shop-deploy"

  # ---------- 断言 2：push → webhook → PipelineRun ----------
  log "向 order-service 推一次提交"
  TEST_TOKEN=$(kubectl -n gitlab exec gitlab-0 -- gitlab-rails runner "
    u = User.find_by_username('root')
    attrs = { name: 'e2e', scopes: %w[api write_repository], expires_at: 1.day.from_now }
    attrs[:organization_id] = Organizations::Organization.first.id if PersonalAccessToken.column_names.include?('organization_id')
    t = u.personal_access_tokens.create!(attrs)
    puts t.token
  " | tail -1)
  before=$(kubectl -n shop-pipelines get pipelineruns -l shop.io/service=order-service -o name | wc -l)
  work=$(mktemp -d)
  git clone -q "http://oauth2:${TEST_TOKEN}@127.0.0.1:${PF_PORT}/shop/order-service.git" "$work/order-service"
  echo "e2e $(date -u +%FT%TZ)" >> "$work/order-service/E2E.md"
  git -C "$work/order-service" add E2E.md
  git -C "$work/order-service" -c user.name=e2e -c user.email=e2e@shop.local commit -qm "test: trigger webhook"
  git -C "$work/order-service" push -q origin main
  sha=$(git -C "$work/order-service" rev-parse HEAD)
  count_runs() { kubectl -n shop-pipelines get pipelineruns -l shop.io/service=order-service -o name | wc -l; }
  end=$((SECONDS + 180))
  until [ "$(count_runs)" -gt "$before" ]; do
    if (( SECONDS >= end )); then
      pid=$(curl -fsS -H "PRIVATE-TOKEN: ${TEST_TOKEN}" "${GITLAB_URL}/api/v4/projects/shop%2Forder-service" | jq -r .id)
      for hid in $(curl -fsS -H "PRIVATE-TOKEN: ${TEST_TOKEN}" "${GITLAB_URL}/api/v4/projects/${pid}/hooks" | jq -r '.[].id'); do
        echo "--- hook ${hid} 最近的投递 ---" >&2
        curl -sS -H "PRIVATE-TOKEN: ${TEST_TOKEN}" "${GITLAB_URL}/api/v4/projects/${pid}/hooks/${hid}/events?per_page=3" \
          | jq -c '.[] | {response_status, execution_duration, response_body}' >&2 || true
      done
      kubectl -n shop-pipelines logs deploy/el-shop-listener --tail=40 >&2 || true
      fail "等待超时：webhook 触发 PipelineRun"
    fi
    sleep 5
  done
  run=$(kubectl -n shop-pipelines get pipelineruns -l shop.io/service=order-service \
    --sort-by=.metadata.creationTimestamp -o name | tail -1)
  rev=$(kubectl -n shop-pipelines get "$run" -o jsonpath='{.spec.params[?(@.name=="revision")].value}')
  [[ "$rev" == "$sha" ]] || fail "PipelineRun 的 revision=${rev}，期望 ${sha}"
  pass "push 触发 ${run#*/}，revision 与提交 SHA 一致"

  # ---------- 断言 3：令牌错误的请求被拦截器丢弃 ----------
  n1=$(count_runs)
  kubectl -n shop-pipelines run fake-hook --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- \
    curl -s -o /dev/null -w '%{http_code}\n' -X POST \
    -H 'Content-Type: application/json' -H 'X-Gitlab-Event: Push Hook' -H 'X-Gitlab-Token: wrong-token' \
    -d '{"object_kind":"push","ref":"refs/heads/main","after":"deadbeef","project":{"path_with_namespace":"shop/order-service"}}' \
    http://el-shop-listener.shop-pipelines.svc.cluster.local:8080 || true
  sleep 15
  n2=$(count_runs)
  [[ "$n2" -eq "$n1" ]] || fail "令牌错误的请求也创建了 PipelineRun"
  pass "令牌错误的 webhook 没有触发流水线"

  # ---------- 断言 4：gitops 任务用 CI 令牌写回 shop-deploy ----------
  tag="e2e-$(date +%s)"
  log "运行 gitops-update-image，tag=${tag}"
  kubectl create -f - <<EOF
apiVersion: tekton.dev/v1
kind: TaskRun
metadata:
  generateName: gitops-e2e-
  namespace: shop-pipelines
  labels: {e2e: gitops}
spec:
  taskRef: {name: gitops-update-image}
  params:
    - {name: deploy-repo, value: ${INTERNAL}/shop/shop-deploy.git}
    - {name: overlay, value: dev}
    - {name: image, value: harbor.home.arpa/shop/order-service}
    - {name: tag, value: ${tag}}
EOF
  tr=$(kubectl -n shop-pipelines get taskruns -l e2e=gitops -o name | tail -1)
  kubectl -n shop-pipelines wait --for=condition=Succeeded "$tr" --timeout=300s \
    || { kubectl -n shop-pipelines logs -l tekton.dev/taskRun="${tr#*/}" --all-containers --tail=50; fail "gitops 任务失败"; }
  git clone -q --depth 1 "http://oauth2:${GIT_TOKEN}@127.0.0.1:${PF_PORT}/shop/shop-deploy.git" "$work/deploy"
  grep -q "newTag: ${tag}" "$work/deploy/apps/shop/overlays/dev/kustomization.yaml" \
    || fail "shop-deploy 里没有找到 newTag: ${tag}"
  pass "gitops 任务把 ${tag} 写进了 shop-deploy"

  # ---------- 断言 5：Argo CD 用只读令牌拉取私有仓库 ----------
  log "Argo CD AppProject 与 root Application"
  kubectl apply -f gitops/shop-deploy/argocd/project.yaml
  kubectl apply -f gitops/shop-deploy/argocd/root-app.yaml
  wait_for 300 "Argo CD 完成比较" bash -c \
    "kubectl -n argocd get application shop-root -o jsonpath='{.status.sync.status}' | grep -qE 'Synced|OutOfSync'"
  if kubectl -n argocd get application shop-root -o jsonpath='{.status.conditions[*].message}' | grep -qiE 'auth|credential|not found'; then
    kubectl -n argocd get application shop-root -o yaml | tail -30
    fail "Argo CD 读取仓库失败"
  fi
  pass "Argo CD 读到私有仓库，shop-root 状态 $(kubectl -n argocd get application shop-root -o jsonpath='{.status.sync.status}')"

  log "全部通过"
}

case "${1:-up}" in
  up) up ;;
  down) down ;;
  *) echo "用法：$0 up|down"; exit 1 ;;
esac
