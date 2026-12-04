#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

kubectl get crd clusterpolicies.kyverno.io >/dev/null 2>&1 || {
  echo "先安装 Kyverno：helm repo add kyverno https://kyverno.github.io/kyverno/ && helm upgrade --install kyverno kyverno/kyverno -n kyverno --create-namespace"
  exit 1
}
./generate-keys.sh
PUB=$(kubectl -n tekton-pipelines get secret cosign-key -o jsonpath='{.data.cosign\.pub}' | base64 -d)
TMP=$(mktemp)
sed "s|__PUBLIC_KEY__|${PUB}|" kyverno-verify-images.yaml.tmpl > "$TMP"
if [[ "${ENFORCE:-false}" == "true" ]]; then
  sed -i.bak 's/validationFailureAction: Audit/validationFailureAction: Enforce/' "$TMP"
  rm -f "${TMP}.bak"
  echo "已启用 Enforce：未签名镜像会被拒绝"
else
  echo "当前是 Audit：只记录不阻断；确认存量镜像已签名后执行 ENFORCE=true ./install.sh"
fi
kubectl apply -f "$TMP"
rm -f "$TMP"
