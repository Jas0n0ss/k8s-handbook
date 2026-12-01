# 链路追踪实验

| 目录 | 对应文章 | 内容 |
| --- | --- | --- |
| `basics/` | docs/platform/tracing.md | Jaeger v2、Collector 网关（k8s 元数据、脱敏、尾部采样）、telemetrygen 造流量 |
| `operator/` | docs/platform/otel-operator.md | OpenTelemetry Operator、Instrumentation、两个自动埋点的 Python 服务 |
| `tempo/` | docs/platform/tempo.md | Tempo 3.1、Collector 扇出、Prometheus remote write、Grafana 数据源联动 |
| `k8s-components/` | docs/platform/k8s-tracing.md | kube-apiserver、etcd、kubelet、containerd 的 tracing 与每节点 agent |

依赖：Traefik（`*.home.arpa` -> 192.168.2.210）；`operator/` 需要 cert-manager；`tempo/` 需要 kube-prometheus-stack，可选 Loki + Alloy。

```bash
helm repo add open-telemetry https://open-telemetry.github.io/opentelemetry-helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo update
```
