# 微服务商城：Online Boutique + OpenTelemetry + Jaeger

对应文章：docs/delivery/microservices.md

```
tracing/   Jaeger v2 all-in-one（namespace tracing，UI: jaeger.home.arpa）
shop/      Online Boutique v0.10.7 + OTel Collector + Ingress（namespace shop，shop.home.arpa）
```

```bash
kubectl apply -k tracing/
kubectl apply -k shop/
kubectl -n shop wait --for=condition=available deploy --all --timeout=10m
```

`shop/kustomization.yaml` 从 GitHub 拉取固定 tag 的上游清单，离线环境先下载到本地再改成相对路径。
