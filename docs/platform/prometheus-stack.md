---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Prometheus 监控体系、Helm、StorageClass"
---

# kube-prometheus-stack

::: info 本文清单
所有 YAML 与脚本位于 [`labs/observability/prometheus/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/prometheus)，文末「本文清单文件」一节有完整内容。
:::

一次装好 Prometheus Operator、Prometheus、Alertmanager、Grafana、node-exporter 和 kube-state-metrics。日志部分见 [Loki + Alloy](/platform/loki-alloy)。

| 文件 | 说明 |
| --- | --- |
| `values.yaml` | 存储、保留时间、选择器、Grafana 配置 |
| `alert-rules.yaml` | 自定义告警：节点 CPU/内存/磁盘、Pod 重启与未就绪 |
| `ingressroute-grafana.yaml` | Traefik 暴露 `grafana.home.arpa` |

前置条件：Kubernetes 1.25+、Helm 3、可用的 StorageClass（默认 `nfs-client`，见 [nfs-provisioner](/platform/nfs-provisioner)）。

先看指标采集与告警链路：

```mermaid
%% title: Prometheus 栈的数据流与告警链路
flowchart TD
  op["Prometheus Operator<br/>管理 CRD"]:::cloud
  rule["PrometheusRule<br/>node-alerts · pod-alerts"]:::security
  sm["ServiceMonitor<br/>抓取声明"]:::backend
  p[("Prometheus<br/>TSDB 15d")]:::database
  am["Alertmanager"]:::backend
  g["Grafana"]:::frontend
  tr["Traefik<br/>grafana.home.arpa"]:::security
  u["浏览器"]:::external

  op -->|"生成配置"| p
  rule -->|"注入规则"| p
  sm -->|"抓取目标"| p
  p -->|"触发告警"| am
  p -->|"PromQL"| g
  tr -->|"转发"| g
  u -->|"访问"| tr
```

## 安装

release 名请使用 `prometheus`，IngressRoute 指向的 Service 名 `prometheus-grafana` 由它决定。

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts && helm repo update
```

```bash
helm upgrade --install prometheus prometheus-community/kube-prometheus-stack --version 94.5.0 -n monitoring --create-namespace -f values.yaml
```

```bash
kubectl apply -f alert-rules.yaml -f ingressroute-grafana.yaml
```

```bash
kubectl -n monitoring get pods
```

## 访问

| 组件 | 方式 |
| --- | --- |
| Grafana | `http://grafana.home.arpa`，默认账号 `admin` / `prom-operator`，首次登录后修改 |
| Prometheus | `kubectl -n monitoring port-forward svc/prometheus-kube-prometheus-prometheus 9090` |
| Alertmanager | `kubectl -n monitoring port-forward svc/prometheus-kube-prometheus-alertmanager 9093` |

## 验证告警规则已加载

```bash
kubectl -n monitoring port-forward svc/prometheus-kube-prometheus-prometheus 9090
```

浏览器打开 `http://localhost:9090/rules`，应能看到 `node-alerts` 和 `pod-alerts` 两组规则。

## 推荐看板

在 Grafana 中 Dashboards → Import，输入 ID：

| ID | 看板 |
| --- | --- |
| 1860 | Node Exporter Full |
| 15757 | Kubernetes / Views / Global |
| 15759 | Kubernetes / Views / Nodes |
| 15760 | Kubernetes / Views / Pods |

## 说明

- `values.yaml` 设置了 `*SelectorNilUsesHelmValues: false`，Prometheus 会加载所有命名空间的 PrometheusRule 和 ServiceMonitor。之前的 `alert-rules.yaml` 没有 `release` 标签，在 chart 默认配置下不会被加载。
- Prometheus 官方不支持把 TSDB 放在 NFS 上。新集群建议把 `storageClassName` 改为 `local-path` 或 `longhorn`；已有的 StatefulSet 不能直接改 StorageClass，需要迁移数据或重建。

## 卸载

```bash
helm uninstall prometheus -n monitoring
```

CRD 不会随 chart 删除，需要时手动清理：

```bash
kubectl get crd -o name | grep monitoring.coreos.com | xargs kubectl delete
```

官方文档：https://github.com/prometheus-community/helm-charts/tree/main/charts/kube-prometheus-stack

## 本文清单文件

以下文件位于仓库的 [`labs/observability/prometheus/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/prometheus)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/observability/prometheus
```

::: details alert-rules.yaml

````yaml [alert-rules.yaml]
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule
metadata:
  name: custom-alerts
  namespace: monitoring
  labels:
    # values.yaml 已设置 ruleSelectorNilUsesHelmValues: false；
    # 如果你沿用 chart 默认值，这个标签必须与 release 名一致规则才会被加载
    release: prometheus
spec:
  groups:
    - name: node-alerts
      rules:
        - alert: HighNodeCPU
          # 按节点计算，原先的 avg() 把所有节点平均成一个值，单个节点打满也不会告警
          expr: 1 - avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) > 0.8
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "节点 {{ $labels.instance }} CPU 使用率过高"
            description: "CPU 使用率 {{ $value | humanizePercentage }}，持续 5 分钟"
        - alert: NodeMemoryUsageHigh
          expr: (node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes) / node_memory_MemTotal_bytes > 0.9
          for: 5m
          labels:
            severity: critical
          annotations:
            summary: "节点 {{ $labels.instance }} 内存使用率过高"
            description: "内存使用率 {{ $value | humanizePercentage }}"
        - alert: NodeDiskAlmostFull
          expr: (node_filesystem_avail_bytes{fstype!~"tmpfs|overlay"} / node_filesystem_size_bytes{fstype!~"tmpfs|overlay"}) < 0.1
          for: 10m
          labels:
            severity: warning
          annotations:
            summary: "节点 {{ $labels.instance }} 磁盘 {{ $labels.mountpoint }} 剩余不足 10%"
            description: "剩余比例 {{ $value | humanizePercentage }}"
    - name: pod-alerts
      rules:
        - alert: PodRestartHigh
          expr: increase(kube_pod_container_status_restarts_total[15m]) > 3
          for: 5m
          labels:
            severity: warning
          annotations:
            summary: "{{ $labels.namespace }}/{{ $labels.pod }} 频繁重启"
            description: "容器 {{ $labels.container }} 15 分钟内重启 {{ $value | humanize }} 次"
        - alert: PodNotReady
          # 原先的 kube_pod_status_phase{phase="Running"} == 0 会对每个已完成的 Job Pod 告警
          expr: sum by (namespace, pod) (kube_pod_status_phase{phase=~"Pending|Unknown|Failed"}) > 0
          for: 10m
          labels:
            severity: critical
          annotations:
            summary: "{{ $labels.namespace }}/{{ $labels.pod }} 未就绪超过 10 分钟"
            description: "Pod 处于 Pending、Unknown 或 Failed 状态"
````

:::

::: details ingressroute-grafana.yaml

````yaml [ingressroute-grafana.yaml]
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: grafana
  namespace: monitoring
spec:
  entryPoints:
    - web
  routes:
    - match: Host(`grafana.home.arpa`)
      kind: Rule
      services:
        - name: prometheus-grafana   # Service 名
          port: 80              # 对应 ClusterIP port
````

:::

::: details values.yaml

````yaml [values.yaml]
# kube-prometheus-stack Helm values（chart 94.x）
# 安装：helm upgrade --install prometheus prometheus-community/kube-prometheus-stack --version 94.5.0 -n monitoring --create-namespace -f values.yaml
# release 名请保持为 prometheus：Grafana 的 IngressRoute 指向 Service "prometheus-grafana"。

# --- Prometheus Server ---
prometheus:
  enabled: true
  prometheusSpec:
    # 镜像版本交给 chart 管理，不要用 latest（原先这里的 image 缩进错误，会导致 repository/tag 写到错误层级）
    retention: 15d
    retentionSize: 8GB

    # 让 Prometheus 选中所有命名空间里的 PrometheusRule / ServiceMonitor / PodMonitor，
    # 而不只是带 release=prometheus 标签的。否则 alert-rules.yaml 和其他组件的 ServiceMonitor 不会生效。
    ruleSelectorNilUsesHelmValues: false
    serviceMonitorSelectorNilUsesHelmValues: false
    podMonitorSelectorNilUsesHelmValues: false
    probeSelectorNilUsesHelmValues: false

    # 存储：沿用 nfs-client。Prometheus 官方不支持 NFS 上的 TSDB，
    # 新装集群建议改为 local-path 或 longhorn（已存在的 StatefulSet 不能直接修改 StorageClass）。
    storageSpec:
      volumeClaimTemplate:
        spec:
          storageClassName: nfs-client
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 10Gi

# --- Alertmanager ---
alertmanager:
  enabled: true
  alertmanagerSpec:
    retention: 120h
    storage:
      volumeClaimTemplate:
        spec:
          storageClassName: nfs-client
          accessModes: ["ReadWriteOnce"]
          resources:
            requests:
              storage: 2Gi

# --- Grafana ---
grafana:
  enabled: true
  # 使用 chart 默认的 OSS 镜像和固定版本；企业版镜像不带 license 时与 OSS 功能相同
  # 管理员密码：默认 prom-operator。建议用 Secret 管理：
  # admin:
  #   existingSecret: grafana-admin
  #   userKey: admin-user
  #   passwordKey: admin-password
  persistence:
    enabled: true
    storageClassName: nfs-client
    size: 5Gi
  service:
    type: ClusterIP
    port: 80
  # 通过 ingressroute-grafana.yaml 暴露，chart 自带的 Ingress 关闭
  # （Traefik 未开启 Ingress provider 时它也不会生效）
  ingress:
    enabled: false
  # Loki 数据源由 observability/loki/grafana-datasource.yaml 通过 sidecar 自动加载
  sidecar:
    datasources:
      enabled: true
    dashboards:
      enabled: true

prometheusOperator:
  enabled: true
````

:::
