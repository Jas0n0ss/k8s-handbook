#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

kubectl get crd imagevalidatingpolicies.policies.kyverno.io >/dev/null 2>&1 || {
  echo "先安装 Kyverno：helm repo add kyverno https://kyverno.github.io/kyverno/ && helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 -n kyverno --create-namespace"
  exit 1
}
./generate-keys.sh
PUB=$(kubectl -n tekton-pipelines get secret cosign-key -o jsonpath='{.data.cosign\.pub}' | base64 -d)
TMP=$(mktemp)
# 公钥是多行 PEM，按占位符所在行的缩进逐行替换
PUB="$PUB" awk '/__PUBLIC_KEY__/ { match($0, /^ */); pad = substr($0, 1, RLENGTH); n = split(ENVIRON["PUB"], l, "\n"); for (i = 1; i <= n; i++) if (l[i] != "") print pad l[i]; next } { print }' \
  kyverno-verify-images.yaml.tmpl > "$TMP"
if [[ "${ENFORCE:-false}" == "true" ]]; then
  sed -i.bak 's/validationActions: \[Audit\]/validationActions: [Deny]/' "$TMP"
  rm -f "${TMP}.bak"
  echo "已启用 Deny：未签名镜像会被拒绝"
else
  echo "当前是 Audit：只记录不阻断；确认存量镜像已签名后执行 ENFORCE=true ./install.sh"
fi
kubectl apply -f "$TMP"
rm -f "$TMP"
