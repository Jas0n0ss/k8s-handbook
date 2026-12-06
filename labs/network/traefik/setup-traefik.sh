#!/bin/bash
# setup-traefik.sh —— 部署 Traefik 到 traefik-system，域名 traefik.home.arpa
# 用法：cd labs/network/traefik && ./setup-traefik.sh

set -euo pipefail

NS="traefik-system"
DOMAIN="traefik.home.arpa"
CERT_SECRET="local-selfsigned-tls"
DASHBOARD_USER="admin"
# 密码在 values.yaml 的 dashboard-auth-secret 中设置

echo "Preparing namespace: $NS"
kubectl create namespace "$NS" --dry-run=client -o yaml | kubectl apply -f -

echo "Generating TLS certificate for $DOMAIN (and *.home.arpa)"
openssl req -x509 -nodes -days 365 \
  -newkey rsa:2048 \
  -keyout /tmp/tls.key -out /tmp/tls.crt \
  -subj "/CN=$DOMAIN" \
  -addext "subjectAltName = DNS:$DOMAIN,DNS:*.home.arpa" >/dev/null 2>&1

echo "Creating TLS secret: $CERT_SECRET in namespace $NS"
kubectl create secret tls "$CERT_SECRET" \
  --namespace "$NS" \
  --cert=/tmp/tls.crt \
  --key=/tmp/tls.key \
  --dry-run=client -o yaml | kubectl apply -f -


echo "Adding Helm repo"
helm repo add traefik https://traefik.github.io/charts >/dev/null
helm repo update >/dev/null
echo "Helm repo added: traefik"

echo "Installing Traefik Helm chart into namespace $NS"
helm upgrade --install traefik traefik/traefik --version 43.1.0 \
  --namespace "$NS" \
  --values values.yaml
# 注意：不要用 --version "^3.0"，chart 版本号（如 43.x）与 Traefik 版本号（v3.x）不是一回事

echo
echo "Waiting for the LoadBalancer IP..."
for _ in $(seq 1 30); do
  LB_IP=$(kubectl -n "$NS" get svc traefik -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
  [ -n "$LB_IP" ] && break
  sleep 2
done

if [ -n "${LB_IP:-}" ] && ! grep -q "$DOMAIN" /etc/hosts 2>/dev/null; then
  echo "$LB_IP $DOMAIN" | sudo tee -a /etc/hosts
fi

echo
echo "Done."
echo "Dashboard: http://$DOMAIN/dashboard/  (user: $DASHBOARD_USER)"
echo "Verify:    kubectl -n $NS get pods,svc"
echo "           curl -u $DASHBOARD_USER -I http://$DOMAIN/dashboard/"