# 平台加固：密钥、供应链、韧性

对应文章：

- [密钥与身份](../../../../docs/delivery/fullstack/secrets-oidc.md)
- [供应链签名与准入](../../../../docs/delivery/fullstack/supply-chain.md)
- [韧性验证](../../../../docs/delivery/fullstack/resilience.md)

## 顺序

```bash
# 1. 密钥：ESO + Vault + ExternalSecret
helm repo add external-secrets https://charts.external-secrets.io
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.15.0 \
  -n external-secrets --create-namespace -f secrets/eso-values.yaml
kubectl apply -f secrets/vault-dev.yaml
kubectl apply -f secrets/cluster-secret-store.yaml

# 2. OIDC：Dex + Higress 控制台
kubectl apply -f oidc/dex.yaml
# 按 oidc/README 在 Higress 控制台启用 OIDC 插件

# 3. 供应链：Kyverno + Cosign
helm repo add kyverno https://kyverno.github.io/kyverno/
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 -n kyverno --create-namespace
./supply-chain/install.sh

# 4. 韧性：Chaos Mesh
helm repo add chaos-mesh https://charts.chaos-mesh.org
helm upgrade --install chaos-mesh chaos-mesh/chaos-mesh --version 2.8.10 -n chaos-mesh --create-namespace \
  -f resilience/chaos-mesh-values.yaml
kubectl apply -f resilience/experiments/pod-kill.yaml
```

## 注意

- Vault dev、Dex 静态用户、Cosign 本地私钥都只适用于实验。
- Kyverno 先 `Audit` 观察，再切 `Enforce`；否则会拒绝存量未签名镜像。
- Chaos Mesh 需要容器运行时 socket，权限较高，只装在实验集群。
