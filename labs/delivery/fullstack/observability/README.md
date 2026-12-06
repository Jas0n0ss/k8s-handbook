# 可观测性：OTel + Prometheus + Loki + Tempo + Grafana + Alertmanager

对应文章：[可观测性与告警闭环](/delivery/fullstack/observability)

## 安装顺序

```bash
# 1. 后端
helm repo add grafana https://grafana.github.io/helm-charts
helm repo add grafana-community https://grafana-community.github.io/helm-charts
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

helm upgrade --install loki grafana/loki --version 7.7.0 -n observability --create-namespace -f loki/values.yaml
helm upgrade --install tempo grafana-community/tempo --version 3.2.1 -n observability -f tempo/values.yaml
helm upgrade --install prometheus prometheus-community/kube-prometheus-stack --version 94.5.0 \
  -n observability -f prometheus/values.yaml

# 2. 采集
kubectl apply -f otel/collector.yaml
kubectl apply -f otel/daemonset-logs.yaml

# 3. 规则与大盘
kubectl apply -f prometheus/rules.yaml
kubectl apply -k grafana/

# 4. 告警出口
kubectl apply -f alertmanager/feishu-bridge/deployment.yaml
```

大盘 JSON 改完后重新 `kubectl apply -k grafana/`，Grafana 的 sidecar 会在 30 秒内热加载。

## 验证

```bash
kubectl -n observability get pods
kubectl -n observability port-forward svc/otel-collector 8889:8889
curl -s localhost:8889/metrics | head
```

Grafana：`http://grafana.home.arpa`，`admin` / `values.yaml` 中的密码。打开「Shop 全链路」大盘。

跨服务 trace 验证：

```bash
cd tracing
SHOP_URL=http://shop.home.arpa ./trace-demo.sh
```

告警演练：

```bash
# 触发一条测试告警，确认飞书收到卡片
kubectl -n observability port-forward svc/prometheus-kube-prometheus-alertmanager 9093:9093
curl -X POST localhost:9093/api/v2/alerts -H 'Content-Type: application/json' -d '[{
  "labels": {"alertname": "ShopTest", "severity": "warning", "namespace": "shop", "service": "order-service"},
  "annotations": {"summary": "测试告警", "description": "来自告警闭环演练"}
}]'
```

## 说明

- 应用只导出 OTLP；Collector 负责加 `k8s.*` 资源属性并分发给 Tempo 与 Prometheus 端点。
- 日志由 DaemonSet 读取 `/var/log/pods`，不依赖应用输出格式；JSON 日志可以直接在 Loki 里 `| json`。
- 应用指标通过 Istio 15020 合并端点抓取，Prometheus 不需要加入网格，也不需要把 mTLS 改成 PERMISSIVE。
