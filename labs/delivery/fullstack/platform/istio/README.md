# Istio：mTLS、灰度与熔断

对应文章：[服务网格与 Nacos](/delivery/fullstack/mesh)

```bash
istioctl install -f istiooperator.yaml
kubectl -n istio-system rollout status deploy/istiod --timeout=5m
```

启用 sidecar 注入：

```bash
kubectl label namespace shop istio-injection=enabled --overwrite
kubectl -n shop rollout restart deploy
```

## 和 Higress 的边界

- **南北向**：MetalLB → Higress → web。Higress 负责 TLS、鉴权、限流、边缘灰度（`higress.io/canary-*`）。
- **东西向**：web → order → payment/inventory，由 Istio 负责 mTLS、重试、超时、熔断、按权重灰度。
- Higress 不在网格内，因此 `web` 的 `PeerAuthentication` 是 `PERMISSIVE`；其余服务 `STRICT`。要全链路 STRICT，可在 Higress 与 web 之间加一个 Istio ingress gateway，或给 Higress 配置由 Istio CA 签发的证书。

## 验证

```bash
istioctl proxy-status
istioctl x describe pod -n shop -l app=order-service
kubectl -n shop exec deploy/web -- wget -qO- http://order-service:8080/healthz
```

mTLS 生效后，没有 sidecar 的 Pod 直接访问 order-service 会被拒绝（`web` 除外）。
