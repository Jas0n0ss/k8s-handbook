#!/usr/bin/env bash
# 用 Kubernetes CSR API 为一个「人」签发客户端证书，并生成独立的 kubeconfig。
# 用法：./create-user.sh <用户名> <组名>      例：./create-user.sh mason dev
# 需要当前 kubectl 有批准 CSR 的权限（集群管理员）。
set -euo pipefail
USER_NAME="${1:?用户名}"
GROUP="${2:?组名}"

# 1. 生成私钥和 CSR：CN 是用户名，O 是组
openssl genrsa -out "${USER_NAME}.key" 2048 2>/dev/null
openssl req -new -key "${USER_NAME}.key" -out "${USER_NAME}.csr" -subj "/CN=${USER_NAME}/O=${GROUP}"

# 2. 提交给集群签发
kubectl delete csr "${USER_NAME}" --ignore-not-found >/dev/null
cat <<YAML | kubectl apply -f -
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${USER_NAME}
spec:
  request: $(base64 < "${USER_NAME}.csr" | tr -d '\n')
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 86400
  usages: ["client auth"]
YAML

# 3. 批准并取回证书
kubectl certificate approve "${USER_NAME}"
for _ in $(seq 1 10); do
  CERT=$(kubectl get csr "${USER_NAME}" -o jsonpath='{.status.certificate}')
  [ -n "$CERT" ] && break
  sleep 1
done
echo "$CERT" | base64 -d > "${USER_NAME}.crt"

# 4. 生成只包含这个用户的 kubeconfig
SERVER=$(kubectl config view --minify -o jsonpath='{.clusters[0].cluster.server}')
kubectl config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > ca.crt
KCFG="${USER_NAME}.kubeconfig"
kubectl config set-cluster lab --server="$SERVER" --certificate-authority=ca.crt --embed-certs --kubeconfig="$KCFG" >/dev/null
kubectl config set-credentials "$USER_NAME" --client-certificate="${USER_NAME}.crt" --client-key="${USER_NAME}.key" --embed-certs --kubeconfig="$KCFG" >/dev/null
kubectl config set-context "$USER_NAME" --cluster=lab --user="$USER_NAME" --kubeconfig="$KCFG" >/dev/null
kubectl config use-context "$USER_NAME" --kubeconfig="$KCFG" >/dev/null

openssl x509 -in "${USER_NAME}.crt" -noout -subject -enddate
echo "已生成 $KCFG"
