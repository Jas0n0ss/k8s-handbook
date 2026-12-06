#!/usr/bin/env bash
# 全链路平台一键部署。每个阶段都可以单独执行：
#   ./scripts/bootstrap.sh platform
#   ./scripts/bootstrap.sh data
#   ./scripts/bootstrap.sh sonar
#   ./scripts/bootstrap.sh images
#   ./scripts/bootstrap.sh ci
#   ./scripts/bootstrap.sh nacos
#   ./scripts/bootstrap.sh observability
#   ./scripts/bootstrap.sh shop
#   ./scripts/bootstrap.sh gitops
#   ./scripts/bootstrap.sh hardening
#   ./scripts/bootstrap.sh all
#   ./scripts/bootstrap.sh --delete shop
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

STAGE="all"
DELETE="false"
if [[ "${1:-}" == "--delete" ]]; then DELETE="true"; STAGE="${2:-shop}"; else STAGE="${1:-all}"; fi

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m[skip]\033[0m %s\n' "$*"; }

need() { command -v "$1" >/dev/null || { echo "缺少 $1，请先安装"; exit 1; }; }

preflight() {
  need kubectl
  need helm
  need yq
  need jq
  need git
  kubectl cluster-info >/dev/null 2>&1 || { echo "kubectl 连不上集群"; exit 1; }
  local nodes
  nodes=$(kubectl get nodes --no-headers 2>/dev/null | wc -l | tr -d ' ')
  log "节点数：${nodes}"
  if [[ "${nodes}" -lt 3 ]]; then
    warn "少于 3 个节点：Longhorn 副本会降到 1，MySQL/Kafka 的高可用无法演示"
  fi
  kubectl get storageclass >/dev/null 2>&1 || warn "没有 StorageClass，data 阶段会先安装 Longhorn"
}

namespaces() {
  kubectl create namespace shop --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  for ns in argocd data nacos observability gitea harbor tekton-pipelines sonar istio-system higress-system; do
    kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  done
}

platform() {
  log "MetalLB"
  kubectl apply -f https://raw.githubusercontent.com/metallb/metallb/v0.16.2/config/manifests/metallb-native.yaml
  kubectl -n metallb-system wait --for=condition=Ready pod --all --timeout=180s
  kubectl apply -f platform/metallb/pool.yaml

  log "cert-manager"
  kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/v1.18.2/cert-manager.yaml
  kubectl -n cert-manager wait --for=condition=Available deploy --all --timeout=180s

  log "metrics-server（HPA 依赖）"
  helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/ >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install metrics-server metrics-server/metrics-server --version 3.14.0 -n kube-system \
    -f platform/metrics-server/values.yaml --wait --timeout 5m

  log "Istio"
  if command -v istioctl >/dev/null; then
    istioctl install -y -f platform/istio/istiooperator.yaml
    kubectl -n istio-system rollout status deploy/istiod --timeout=5m
  else
    warn "未安装 istioctl，跳过 Istio；ch9 需要它"
  fi

  log "Higress"
  helm repo add higress.io https://higress.cn/helm-charts >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install higress higress.io/higress --version 2.2.8 -n higress-system --create-namespace \
    -f platform/higress/values.yaml --wait --timeout 10m

  log "Gitea"
  helm repo add gitea-charts https://dl.gitea.com/charts/ >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install gitea gitea-charts/gitea -n gitea --create-namespace \
    -f platform/gitea/values.yaml --wait --timeout 10m

  log "Harbor"
  helm repo add harbor https://helm.goharbor.io >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install harbor harbor/harbor --version 1.19.4 -n harbor --create-namespace \
    -f platform/harbor/values.yaml --wait --timeout 15m

  log "Argo CD"
  helm repo add argo https://argoproj.github.io/argo-helm >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install argocd argo/argo-cd --version 10.20.4 -n argocd --create-namespace \
    -f gitops/argocd/values.yaml --wait --timeout 10m

  log "Argo Rollouts"
  helm upgrade --install argo-rollouts argo/argo-rollouts --version 2.43.12 -n argo-rollouts --create-namespace \
    --wait --timeout 5m

  log "Tekton"
  kubectl apply -f https://storage.googleapis.com/tekton-releases/pipeline/latest/release.yaml
  kubectl apply -f https://storage.googleapis.com/tekton-releases/triggers/latest/release.yaml
  kubectl apply -f https://storage.googleapis.com/tekton-releases/triggers/latest/interceptors.yaml || \
    warn "interceptors.yaml 拉取失败，检查 Tekton 版本"

  log "TLS 证书"
  kubectl apply -f platform/higress/tls.yaml

  log "Harbor 项目与机器人账号"
  HARBOR_URL=http://harbor-core.harbor.svc.cluster.local bash platform/harbor/bootstrap.sh

  log "Gitea 仓库、Webhook 与 CI token"
  GITEA_URL=http://gitea-http.gitea.svc.cluster.local:3000 bash platform/gitea/bootstrap.sh
}

data() {
  log "Longhorn"
  helm repo add longhorn https://charts.longhorn.io >/dev/null 2>&1 || true
  helm repo update >/dev/null
  local nodes replicas
  nodes=$(kubectl get nodes --no-headers | wc -l | tr -d ' ')
  replicas=2
  [[ "${nodes}" -lt 3 ]] && replicas=1
  helm upgrade --install longhorn longhorn/longhorn --version 1.13.0 -n longhorn-system --create-namespace \
    -f data/longhorn/values.yaml \
    --set persistence.defaultClassReplicaCount="${replicas}" \
    --set defaultSettings.defaultReplicaCount="${replicas}" \
    --wait --timeout 15m
  kubectl get sc longhorn >/dev/null

  log "MySQL / Redis / Strimzi / RabbitMQ Operator"
  helm repo add mysql-operator https://mysql.github.io/mysql-operator/ >/dev/null 2>&1 || true
  helm repo add redis-operator https://spotahome.github.io/redis-operator >/dev/null 2>&1 || true
  helm repo add strimzi https://strimzi.io/charts/ >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install mysql-operator mysql-operator/mysql-operator --version 2.3.2 -n mysql-operator --create-namespace --wait --timeout 10m
  helm upgrade --install redis-operator redis-operator/redis-operator --version 3.3.0 -n redis-operator --create-namespace --wait --timeout 10m
  helm upgrade --install strimzi strimzi/strimzi-kafka-operator --version 1.3.1 -n strimzi --create-namespace --wait --timeout 10m
  kubectl apply -f https://github.com/rabbitmq/cluster-operator/releases/latest/download/cluster-operator.yml
  kubectl -n rabbitmq-system wait --for=condition=Available deploy --all --timeout=5m

  log "实例"
  kubectl apply -f data/mysql/cluster.yaml
  kubectl apply -f data/redis/redisfailover.yaml
  kubectl apply -f data/kafka/kafka.yaml
  kubectl apply -f data/rabbitmq/cluster.yaml
}

sonar() {
  if [[ "${INSTALL_SONAR:-true}" != "true" ]]; then
    warn "INSTALL_SONAR=false，跳过 SonarQube；CI 的 sonar 步骤会连接失败"
    return
  fi
  log "SonarQube"
  helm repo add sonarqube https://SonarSource.github.io/helm-chart-sonarqube >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install sonarqube sonarqube/sonarqube --version 2026.5.1008 -n sonar --create-namespace \
    -f platform/sonar/values.yaml --wait --timeout 20m
  bash platform/sonar/bootstrap.sh
}

images() {
  need docker
  if [[ "${SKIP_IMAGES:-false}" == "true" ]]; then
    warn "SKIP_IMAGES=true，跳过首次镜像构建"
    return
  fi
  log "构建并推送初始镜像"
  if kubectl -n tekton-pipelines get secret ci-secrets >/dev/null 2>&1; then
    local user pass
    user=$(kubectl -n tekton-pipelines get secret ci-secrets -o jsonpath='{.data.harbor-username}' | base64 -d)
    pass=$(kubectl -n tekton-pipelines get secret ci-secrets -o jsonpath='{.data.harbor-password}' | base64 -d)
    printf '%s' "$pass" | docker login harbor.home.arpa -u "$user" --password-stdin || \
      warn "docker login 失败，请确认主机信任 Harbor 证书"
  fi
  "${ROOT}/scripts/build-images.sh"
}

ci() {
  log "Tekton Task / Pipeline / Trigger"
  kubectl apply -k ci/tekton/
  if ! kubectl -n tekton-pipelines get secret cosign-key >/dev/null 2>&1; then
    log "生成 Cosign 签名密钥"
    bash hardening/supply-chain/generate-keys.sh || warn "Cosign 密钥生成失败，流水线签名步骤会失败"
  fi
  if ! kubectl -n tekton-pipelines get secret ci-secrets >/dev/null 2>&1; then
    warn "ci-secrets 未创建；执行 platform/harbor/bootstrap.sh 与 platform/gitea/bootstrap.sh 会自动写入"
  fi
  kubectl -n tekton-pipelines get tasks,pipelines,eventlisteners
}

hardening() {
  log "External Secrets Operator + Vault"
  helm repo add external-secrets https://charts.external-secrets.io >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install external-secrets external-secrets/external-secrets --version 2.15.0 \
    -n external-secrets --create-namespace -f hardening/secrets/eso-values.yaml \
    --wait --timeout 5m
  kubectl apply -f hardening/secrets/vault-dev.yaml
  kubectl -n hardening rollout status deploy/vault --timeout=5m
  kubectl apply -f hardening/secrets/cluster-secret-store.yaml

  log "Cosign + Kyverno"
  helm repo add kyverno https://kyverno.github.io/kyverno/ >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 -n kyverno --create-namespace \
    --wait --timeout 10m
  bash hardening/supply-chain/install.sh

  log "Chaos Mesh"
  helm repo add chaos-mesh https://charts.chaos-mesh.org >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install chaos-mesh chaos-mesh/chaos-mesh --version 2.8.9 \
    -n chaos-mesh --create-namespace -f hardening/resilience/chaos-mesh-values.yaml \
    --wait --timeout 10m

  log "Dex（OIDC 实验 IdP）"
  kubectl apply -f hardening/oidc/dex.yaml
  warn "在 Higress 控制台启用 OIDC 插件，配置见 hardening/oidc/higress-oidc-config.yaml"
}

nacos() {
  log "Nacos 集群"
  kubectl apply -f platform/nacos/nacos.yaml
  kubectl -n nacos rollout status statefulset/nacos --timeout=10m
  kubectl apply -f platform/nacos/configmap.yaml
  kubectl -n nacos delete job nacos-bootstrap --ignore-not-found
  kubectl apply -f platform/nacos/bootstrap-job.yaml
  kubectl -n nacos wait --for=condition=complete job/nacos-bootstrap --timeout=5m || \
    kubectl -n nacos logs job/nacos-bootstrap --tail=50
}

observability() {
  log "Loki / Tempo / Prometheus"
  helm repo add grafana https://grafana.github.io/helm-charts >/dev/null 2>&1 || true
  helm repo add grafana-community https://grafana-community.github.io/helm-charts >/dev/null 2>&1 || true
  helm repo add prometheus-community https://prometheus-community.github.io/helm-charts >/dev/null 2>&1 || true
  helm repo update >/dev/null
  helm upgrade --install loki grafana/loki --version 7.7.0 -n observability --create-namespace -f observability/loki/values.yaml --wait --timeout 10m
  helm upgrade --install tempo grafana-community/tempo --version 3.2.1 -n observability -f observability/tempo/values.yaml --wait --timeout 10m
  helm upgrade --install prometheus prometheus-community/kube-prometheus-stack --version 94.5.0 -n observability \
    -f observability/prometheus/values.yaml --wait --timeout 15m

  kubectl apply -f observability/otel/collector.yaml
  kubectl apply -f observability/otel/daemonset-logs.yaml
  kubectl apply -f observability/prometheus/rules.yaml
  kubectl apply -k observability/grafana/
  kubectl apply -f observability/alertmanager/feishu-bridge/deployment.yaml
}

shop() {
  log "命名空间与密钥"
  namespaces
  kubectl apply -f gitops/shop-deploy/apps/shop/base/98-shop-secrets.example.yaml
  kubectl apply -f platform/higress/ingress-platform.yaml

  log "渲染并应用应用清单"
  kubectl kustomize gitops/shop-deploy/apps/shop/overlays/dev | kubectl apply -f -
  kubectl -n shop rollout status deploy/web --timeout=5m
  kubectl -n shop rollout status deploy/payment-service --timeout=5m
  kubectl -n shop rollout status deploy/inventory-service --timeout=5m
  kubectl -n shop rollout status rollout/order-service --timeout=8m
}

gitops() {
  log "Argo CD App of Apps"
  kubectl apply -f gitops/shop-deploy/argocd/project.yaml
  kubectl apply -f gitops/shop-deploy/argocd/root-app.yaml
  kubectl -n argocd get applications
}

preflight

case "$STAGE" in
  platform|data|sonar|images|ci|nacos|observability|shop|gitops|hardening)
    if [[ "$DELETE" == "true" ]]; then
      case "$STAGE" in
        shop) kubectl delete namespace shop --ignore-not-found ;;
        nacos) kubectl delete namespace nacos --ignore-not-found ;;
        observability) kubectl delete namespace observability --ignore-not-found ;;
        data) kubectl delete namespace data --ignore-not-found ;;
        all)
          kubectl delete namespace shop observability nacos data --ignore-not-found
          ;;
        gitops) kubectl -n argocd delete application shop-root --ignore-not-found ;;
        platform) warn "平台组件默认保留，避免误删镜像仓库与代码仓库" ;;
      esac
    else
      namespaces
      "$STAGE"
    fi
    ;;
  all)
    namespaces
    platform
    data
    sonar
    nacos
    observability
    images
    ci
    shop
    gitops
    log "完成"
    kubectl get svc -n higress-system higress-gateway -o wide
    ;;
  *)
    echo "用法: $0 [platform|data|sonar|images|ci|nacos|observability|shop|gitops|all] [--delete]"; exit 2 ;;
esac
