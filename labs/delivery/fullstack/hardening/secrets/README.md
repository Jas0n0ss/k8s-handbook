# External Secrets + Vault

```bash
helm repo add external-secrets https://charts.external-secrets.io
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.15.0 \
  -n external-secrets --create-namespace -f eso-values.yaml
kubectl apply -f vault-dev.yaml
kubectl apply -f cluster-secret-store.yaml
kubectl -n shop get externalsecret shop-secrets
```

Vault dev 数据在内存，重启会丢；生产换成 Raft HA + Kubernetes Auth。
`ExternalSecret` 会接管 `shop-secrets`，不要再手工 apply `98-shop-secrets.example.yaml`。
