---
level: "L3 · 平台"
difficulty: "进阶"
duration: "50 分钟"
prereq: "kube-prometheus-stack、StorageClass"
---

# Loki + Alloy：集群日志

::: info 本文清单
所有 YAML 与脚本位于 [`labs/observability/loki/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/loki)，文末「本文清单文件」一节有完整内容。
:::

与 [apps/prometheus](/platform/prometheus-stack) 的指标监控配套，在同一个 Grafana 里查日志。

```mermaid
%% title: Loki + Alloy：集群日志
flowchart TB
  p("Pod 日志"):::frontend --> a("Grafana Alloy"):::backend
  ev("Kubernetes Events"):::messagebus --> a
  a -->|"push"| l[("Loki<br/>单体模式")]:::database --> g("Grafana"):::frontend
```

| 文件 | 说明 |
| --- | --- |
| `loki-values.yaml` | Loki 单体模式，文件系统存储，保留 7 天 |
| `alloy-values.yaml` | Alloy 采集 Pod 日志 + 集群事件 |
| `grafana-datasource.yaml` | 给 Grafana 自动添加 Loki 数据源 |

> Promtail 已在 2026 年初结束支持（EOL），这里直接使用官方替代品 Grafana Alloy。

## 安装

```bash
helm repo add grafana https://grafana.github.io/helm-charts && helm repo update
```

```bash
helm upgrade --install loki grafana/loki --version 7.7.0 -n logging --create-namespace -f loki-values.yaml
```

```bash
helm upgrade --install alloy grafana/alloy --version 1.16.0 -n logging -f alloy-values.yaml
```

```bash
kubectl apply -f grafana-datasource.yaml
```

```bash
kubectl -n logging get pods
```

## 查询示例（Grafana → Explore → Loki）

| 目的 | LogQL |
| --- | --- |
| 某命名空间全部日志 | `{namespace="apps"}` |
| Traefik 访问日志中的 5xx | `{namespace="kube-system", app="traefik"} \|= "\" 5"` |
| 错误关键字 | `{namespace=~".+"} \|~ "(?i)error\|panic"` |
| 每分钟错误数 | `sum by (namespace) (count_over_time({namespace=~".+"} \|~ "(?i)error" [1m]))` |
| 集群事件里的 Warning | `{job="kubernetes-events"} \|= "type=Warning"` |

## 说明

- 存储默认用 `local-path`：Loki 的 TSDB 索引放在 NFS 上会很慢。没有 local-path 时把 `storageClass` 改成 `nfs-client`。
- 日志量大或需要高可用时，改用 `SimpleScalable` 模式并接入 S3 兼容存储（可复用 [backup/velero](/platform/velero) 里的 SeaweedFS）。

官方文档：https://grafana.com/docs/loki/latest/ · https://grafana.com/docs/alloy/latest/

## 本文清单文件

以下文件位于仓库的 [`labs/observability/loki/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/loki)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/observability/loki
```

::: details alloy-values.yaml

````yaml [alloy-values.yaml]
# Grafana Alloy 采集 Pod 日志和集群事件，推送到 Loki（chart: grafana/alloy 1.x）
# Promtail 已在 2026 年初结束支持（EOL），Alloy 是官方替代品。
# 安装：helm upgrade --install alloy grafana/alloy --version 1.16.0 -n logging -f alloy-values.yaml

controller:
  # 通过 Kubernetes API 读取日志，单副本 Deployment 即可避免重复采集。
  # 节点很多时改为 daemonset 并打开 alloy.clustering.enabled。
  type: deployment
  replicas: 1

alloy:
  configMap:
    create: true
    content: |
      // 1. 发现所有 Pod
      discovery.kubernetes "pods" {
        role = "pod"
      }

      // 2. 整理标签：namespace / pod / container / app
      discovery.relabel "pods" {
        targets = discovery.kubernetes.pods.targets

        rule {
          source_labels = ["__meta_kubernetes_namespace"]
          target_label  = "namespace"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_name"]
          target_label  = "pod"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_container_name"]
          target_label  = "container"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_label_app_kubernetes_io_name", "__meta_kubernetes_pod_label_app"]
          regex         = "^;*([^;]+)(;.*)?$"
          target_label  = "app"
        }
      }

      // 3. 通过 API Server 读取容器日志
      loki.source.kubernetes "pods" {
        targets    = discovery.relabel.pods.output
        forward_to = [loki.write.default.receiver]
      }

      // 4. 采集 Kubernetes Events（排障神器）
      loki.source.kubernetes_events "events" {
        job_name   = "kubernetes-events"
        log_format = "logfmt"
        forward_to = [loki.write.default.receiver]
      }

      // 5. 写入 Loki
      loki.write "default" {
        endpoint {
          url = "http://loki.logging.svc.cluster.local:3100/loki/api/v1/push"
        }
      }

  resources:
    requests:
      cpu: 50m
      memory: 128Mi
    limits:
      memory: 512Mi
````

:::

::: details grafana-datasource.yaml

````yaml [grafana-datasource.yaml]
# 让 kube-prometheus-stack 中的 Grafana 自动加载 Loki 数据源。
# Grafana 的 datasource sidecar 会监听带 grafana_datasource=1 标签的 ConfigMap。
apiVersion: v1
kind: ConfigMap
metadata:
  name: loki-datasource
  namespace: monitoring
  labels:
    grafana_datasource: "1"
data:
  loki-datasource.yaml: |
    apiVersion: 1
    datasources:
      - name: Loki
        uid: loki
        type: loki
        access: proxy
        url: http://loki.logging.svc.cluster.local:3100
        jsonData:
          maxLines: 1000
````

:::

::: details loki-values.yaml

````yaml [loki-values.yaml]
# Loki 单体模式（chart: grafana/loki 7.x，Loki 3.6）
# 适合家用 / 实验集群：单副本 + 本地文件系统存储，无需对象存储。
# 安装：helm upgrade --install loki grafana/loki --version 7.7.0 -n logging --create-namespace -f loki-values.yaml

deploymentMode: SingleBinary

loki:
  auth_enabled: false          # 单租户，无需 X-Scope-OrgID
  commonConfig:
    replication_factor: 1
  storage:
    type: filesystem
  schemaConfig:
    configs:
      - from: "2024-04-01"
        store: tsdb
        object_store: filesystem
        schema: v13
        index:
          prefix: loki_index_
          period: 24h
  limits_config:
    retention_period: 168h     # 日志保留 7 天
    volume_enabled: true       # Grafana Logs Drilldown 需要
  compactor:
    retention_enabled: true
    delete_request_store: filesystem
  pattern_ingester:
    enabled: true

singleBinary:
  replicas: 1
  persistence:
    enabled: true
    storageClass: local-path   # 推荐本地盘；NFS 上跑 TSDB 性能较差
    size: 10Gi
  resources:
    requests:
      cpu: 100m
      memory: 256Mi
    limits:
      memory: 1Gi

# SingleBinary 模式下关闭其他组件
backend:
  replicas: 0
read:
  replicas: 0
write:
  replicas: 0
gateway:
  enabled: false
chunksCache:
  enabled: false
resultsCache:
  enabled: false
lokiCanary:
  enabled: false
test:
  enabled: false
````

:::
