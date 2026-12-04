# Dex + Higress OIDC

```bash
kubectl apply -f dex.yaml
kubectl -n hardening rollout status deploy/dex
curl -k https://dex.home.arpa/.well-known/openid-configuration
```

在 Higress 控制台 → 插件市场 → OIDC 认证 → 启用，粘贴 `higress-oidc-config.yaml` 里的配置。

测试账号：`admin@home.arpa` / `ChangeMe-OIDC`。
生产把 Dex 换成 Entra ID/Keycloak，客户端 secret 放 Vault。
