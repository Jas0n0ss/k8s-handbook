#!/usr/bin/env bash
# 用法：
#   ./install.sh cluster   # kind 集群 + dra-example-driver（模拟 GPU）
#   ./install.sh batch     # Kueue + JobSet + LWS + KubeRay
#   ./install.sh infer     # Gateway API + Inference Extension + agentgateway + llm-d router + 模拟模型服务
#   ./install.sh all       # 以上全部
set -euo pipefail
cd "$(dirname "$0")"
source ./versions.env

cluster() {
  kind create cluster --config cluster/kind-dra.yaml
  rm -rf /tmp/dra-example-driver
  git clone --depth 1 --branch "${DRA_EXAMPLE_DRIVER_VERSION}" \
    https://github.com/kubernetes-sigs/dra-example-driver.git /tmp/dra-example-driver
  helm upgrade -i dra-example-driver /tmp/dra-example-driver/deployments/helm/dra-example-driver \
    --namespace dra-example-driver --create-namespace \
    --set kubeletPlugin.numDevices=4 \
    --set deviceClass.extendedResourceName=example.com/gpu \
    --wait
}

batch() {
  kubectl apply --server-side -f "https://github.com/kubernetes-sigs/kueue/releases/download/${KUEUE_VERSION}/manifests.yaml"
  kubectl apply --server-side -f "https://github.com/kubernetes-sigs/jobset/releases/download/${JOBSET_VERSION}/manifests.yaml"
  kubectl apply --server-side -f "https://github.com/kubernetes-sigs/lws/releases/download/${LWS_VERSION}/manifests.yaml"
  helm repo add kuberay https://ray-project.github.io/kuberay-helm/ >/dev/null
  helm repo update kuberay >/dev/null
  helm upgrade -i kuberay-operator kuberay/kuberay-operator --version "${KUBERAY_VERSION}" \
    --namespace kuberay-system --create-namespace --wait
  kubectl -n kueue-system rollout status deploy/kueue-controller-manager --timeout=5m
  kubectl -n jobset-system rollout status deploy/jobset-controller-manager --timeout=5m
  kubectl -n lws-system rollout status deploy/lws-controller-manager --timeout=5m
}

infer() {
  kubectl apply --server-side -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/${GATEWAY_API_VERSION}/standard-install.yaml"
  kubectl apply --server-side -f "https://github.com/kubernetes-sigs/gateway-api-inference-extension/releases/download/${GAIE_VERSION}/v1-manifests.yaml"
  helm upgrade -i agentgateway-crds oci://cr.agentgateway.dev/charts/agentgateway-crds \
    --namespace agentgateway-system --create-namespace --version "${AGENTGATEWAY_VERSION}"
  helm upgrade -i agentgateway oci://cr.agentgateway.dev/charts/agentgateway \
    --namespace agentgateway-system --version "${AGENTGATEWAY_VERSION}" \
    --set inferenceExtension.enabled=true --wait
  kubectl apply -f inference-gateway/model-servers.yaml
  helm upgrade -i qwen oci://ghcr.io/llm-d/charts/llm-d-router-gateway \
    --version "${LLMD_ROUTER_CHART_VERSION}" --namespace ai-infer \
    -f inference-gateway/router-values.yaml --wait
  kubectl apply -f inference-gateway/gateway.yaml -f inference-gateway/httproute.yaml
  kubectl -n ai-infer wait --for=condition=Programmed gateway/inference-gateway --timeout=3m
}

case "${1:-all}" in
  cluster) cluster ;;
  batch) batch ;;
  infer) infer ;;
  all) cluster; batch; infer ;;
  *) echo "usage: $0 {cluster|batch|infer|all}"; exit 1 ;;
esac
