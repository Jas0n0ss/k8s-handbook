---
level: "L4 · 实战"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Helm、Ingress、Prometheus 基础"
---

# 面板与监控：一个入口看全部

> 服务装多了之后，问题会从「怎么装」变成「怎么知道它还活着」。这一章用 Homepage 做统一入口，用 Uptime Kuma 做可用性告警，用 VictoriaMetrics + Grafana 做指标底座，最后用 Headlamp / Kubevious 补上集群内部的可视化。

| 工具 | 定位 | 资源 | 数据 | 备注 |
| --- | --- | --- | --- | --- |
| Homepage | 导航页，聚合所有服务入口 | 128 MB | ConfigMap | 支持 Ingress 注解自动发现 |
| Uptime Kuma | HTTP/TCP/Ping/DNS 可用性监控 | 256 MB | SQLite PVC | 告警渠道多，适合接飞书/Telegram |
| VictoriaMetrics | 时序数据库，Prometheus 兼容 | 512 MB–2 GB | PVC | 比 Prometheus 省内存与磁盘 |
| Grafana | 指标看板 | 256 MB | PVC 或 SQLite | 随 VM stack 一起装 |
| Headlamp | K8s 图形面板 | 128 MB | 无 | 已在[集群面板](/delivery/dashboards)章节部署 |
| Kubevious | 资源依赖与拓扑可视化 | 1 GB+ | MySQL | 图表自带 MySQL，按需装 |

## 你将学到

- 用 Homepage 的注解发现机制，让新服务自动出现在导航页
- 用 Uptime Kuma 监控「用户视角」的可用性，而不是只看 Pod Running
- 用 `victoria-metrics-k8s-stack` 一次拿到指标、告警、Grafana 与默认看板
- 区分「集群面板」和「业务监控」：Headlamp 看对象，Grafana 看趋势
- 给监控栈自己加监控，避免「监控挂了没人知道」

## 核心概念

### 三层可观测性

| 层 | 回答的问题 | 工具 |
| --- | --- | --- |
| 入口层 | 用户能不能打开 | Uptime Kuma、Homepage 状态 |
| 集群层 | 节点、Pod、控制器是否健康 | VictoriaMetrics、Grafana、kube-state-metrics |
| 对象层 | 这个 Deployment 为什么没起来 | Headlamp、kubectl、事件 |

三层不能互相替代。Pod `Running` 不代表 Ingress 通；Ingress 通也不代表数据库能写。告警要尽量贴近用户路径，集群指标用来定位原因。

### Homepage 的发现机制

Homepage 支持两种发现方式：

- **静态配置**：在 `services.yaml` 里手写分组和链接。
- **注解发现**：给 Ingress 或 Service 加 `gethomepage.dev/enabled: "true"`、`gethomepage.dev/name`、`gethomepage.dev/group` 等注解，Homepage 自动抓取。

注解发现需要 Homepage 有读取 Ingress 的 RBAC；本章的 chart values 打开了 `enableRbac`。如果只想要静态页面，可以关掉 RBAC，把服务写死在 ConfigMap 里。

## 实验一：Homepage 导航页

**目标**：部署 Homepage，聚合基础设施与应用入口，并显示节点资源用量；通过 `home.home.arpa` 访问。

**环境**：默认 StorageClass 不是必需；清单在 [`labs/homelab/observability/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/homelab/observability)。

```bash
helm repo add homepage https://jameswynn.github.io/helm-charts
helm repo update homepage
helm install homepage homepage/homepage --version 2.1.0 \
  -n dashboard --create-namespace \
  -f labs/homelab/observability/homepage-values.yaml
```

```yaml [labs/homelab/observability/homepage-values.yaml]
enableRbac: true
env:
  - name: HOMEPAGE_ALLOWED_HOSTS
    value: home.home.arpa
config:
  bookmarks:
    - 常用:
        - GitHub:
            - abbr: GH
              href: https://github.com
        - Kubernetes:
            - abbr: K8s
              href: https://kubernetes.io
  services:
    - 基础设施:
        - Argo CD:
            - href: https://argocd.home.arpa
              description: GitOps 控制面
        - Grafana:
            - href: https://grafana.home.arpa
              description: 指标与日志
    - 应用:
        - Immich:
            - href: https://immich.home.arpa
              description: 照片与视频
        - n8n:
            - href: https://n8n.home.arpa
              description: 自动化工作流
  widgets:
    - resources:
        backend: kubernetes
        expanded: true
        cpu: true
        memory: true
    - search:
        provider: duckduckgo
        target: _blank
ingress:
  main:
    enabled: true
    ingressClassName: traefik
    hosts:
      - host: home.home.arpa
        paths:
          - path: /
            pathType: Prefix
```

`HOMEPAGE_ALLOWED_HOSTS` 必填，否则 Homepage 会拒绝来自 Ingress 域名的请求并返回 400。`widgets.resources.backend: kubernetes` 需要 RBAC；如果不想要集群读权限，把它改成 `backend: resources` 只显示本机资源。

**验收**：

```bash
kubectl -n dashboard rollout status deploy/homepage --timeout=180s
kubectl -n dashboard get pod,ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: home.home.arpa' http://192.168.2.210/
```

打开页面，确认分组、书签和资源卡片都能显示。给一个已有 Ingress 加注解，刷新后应自动出现：

```bash
kubectl -n dns annotate ingress adguard \
  gethomepage.dev/enabled=true \
  gethomepage.dev/name="AdGuard Home" \
  gethomepage.dev/group="网络" --overwrite
```

## 实验二：Uptime Kuma 可用性告警

**目标**：用 Uptime Kuma 监控 Homepage、Immich、AdGuard DNS 的可用性，并在服务不可用时发出通知。

```bash
helm repo add uptime-kuma https://dirsigler.github.io/uptime-kuma-helm
helm repo update uptime-kuma
helm install uptime-kuma uptime-kuma/uptime-kuma --version 4.2.0 \
  -n monitor --create-namespace \
  -f labs/homelab/observability/uptime-kuma-values.yaml
```

```yaml [labs/homelab/observability/uptime-kuma-values.yaml]
volume:
  enabled: true
  size: 4Gi
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: status.home.arpa
      paths:
        - path: /
          pathType: Prefix
```

```bash
kubectl -n monitor rollout status deploy/uptime-kuma --timeout=300s
kubectl -n monitor get pvc,ingress
```

打开 `status.home.arpa` 创建管理员，添加三个监控：

| 监控 | 类型 | 目标 | 间隔 |
| --- | --- | --- | --- |
| Homepage | HTTP(s) | `http://home.home.arpa` | 60s |
| Immich | HTTP(s) | `http://immich.home.arpa/api/server/ping` | 60s |
| AdGuard DNS | DNS / TCP | `192.168.2.240:53` | 60s |

通知渠道按需配置；Telegram、邮件、飞书 Webhook 都有现成模板。告警阈值不要设成「1 次失败就告警」，网络抖动会把你吵到关通知；至少连续 2–3 次失败再发。

**验证告警**：临时把 `homepage` 的副本数改成 0，等 2 个周期，确认收到通知；再改回 1。

```bash
kubectl -n dashboard scale deploy/homepage --replicas=0
kubectl -n dashboard scale deploy/homepage --replicas=1
```

## 实验三：VictoriaMetrics + Grafana

**目标**：用 `victoria-metrics-k8s-stack` 替换默认的 Prometheus 栈，拿到节点、Pod、API Server 指标和一组开箱即用的 Grafana 看板；数据保留 30 天。

**前置**：集群里没有其他 Prometheus Operator 或同名 CRD；chart 会安装 VictoriaMetrics Operator 与 CRD。

```bash
helm repo add vm https://victoriametrics.github.io/helm-charts
helm repo update vm
helm install vm vm/victoria-metrics-k8s-stack --version 0.100.2 \
  -n monitoring --create-namespace \
  -f labs/homelab/observability/victoria-metrics-values.yaml
```

```yaml [labs/homelab/observability/victoria-metrics-values.yaml]
grafana:
  enabled: true
  adminPassword: ChangeMe-grafana
  ingress:
    enabled: true
    ingressClassName: traefik
    hosts:
      - grafana.home.arpa
    path: /
    pathType: Prefix
vmsingle:
  spec:
    retentionPeriod: 30d
    storage:
      accessModes:
        - ReadWriteOnce
      resources:
        requests:
          storage: 20Gi
```

这个 chart 会同时装：VictoriaMetrics Operator、VMSingle（单机时序库）、vmagent（抓取）、Grafana、Alertmanager、node-exporter、kube-state-metrics。按 2 GB 内存、20 GB 磁盘预留。

**验收**：

```bash
kubectl -n monitoring get pod
kubectl -n monitoring get vmsingle,vmagent,vmrule
kubectl -n monitoring get ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: grafana.home.arpa' http://192.168.2.210/
```

登录 Grafana（`admin` / `ChangeMe-grafana`），在 Explore 里执行：

```promql
sum(rate(node_cpu_seconds_total{mode!="idle"}[5m])) by (instance)
```

能看到曲线就说明 vmagent 抓取、VMSingle 存储、Grafana 数据源三者都通了。默认看板在 `Dashboards → Browse` 里，名字带 `Kubernetes` 前缀。

**验证持久化**：删除 VMSingle Pod，重启后历史数据仍在；再检查 PVC：

```bash
kubectl -n monitoring delete pod -l app.kubernetes.io/name=vmsingle
kubectl -n monitoring get pvc
```

## 实验四：Headlamp 与 Kubevious

**Headlamp** 已经在[集群面板：Headlamp 与 Kuboard](/delivery/dashboards)里完整部署过，直接用那一章的清单即可。它回答的是「这个对象是什么、权限够不够、事件是什么」，不适合做长期趋势。

**Kubevious** 更偏「依赖拓扑」：把 Deployment、Service、Ingress、ConfigMap、Secret 的关系画成图，适合排查「改了一个 ConfigMap，为什么三个服务一起挂」。它的 chart 会自带 MySQL，资源占用比 Headlamp 高：

```bash
helm repo add kubevious https://helm.kubevious.io
helm repo update kubevious
helm install kubevious kubevious/kubevious --version 1.2.2 \
  -n dashboard \
  -f labs/homelab/observability/kubevious-values.yaml
```

```yaml [labs/homelab/observability/kubevious-values.yaml]
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: kubevious.home.arpa
      paths:
        - path: /
          pathType: Prefix
```

```bash
kubectl -n dashboard get pod,ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: kubevious.home.arpa' http://192.168.2.210/
```

如果只是想看 Pod 和日志，Headlamp 足够；只有当你需要「跨对象关系图」时再装 Kubevious。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Homepage 返回 400 | `HOMEPAGE_ALLOWED_HOSTS` 没包含访问域名 | 改成实际域名，多个域名用逗号分隔 |
| Homepage 看不到服务 | 没开 RBAC 或注解拼错 | `kubectl -n dashboard logs deploy/homepage`，核对注解前缀 |
| Uptime Kuma 一直 `Pending` | PVC 没绑定 | `kubectl -n monitor describe pvc` |
| Uptime Kuma 告警风暴 | 重试次数太少、间隔太短 | 增加 retries，或对同组服务用依赖监控 |
| Grafana 无数据 | vmagent 没抓取或数据源地址错 | 查 `vmagent` 日志与 Grafana Data Sources 的测试按钮 |
| VM stack 安装卡住 | 已有 Prometheus Operator 的 CRD 冲突 | 先卸掉旧栈，或改用独立命名空间并确认 CRD 归属 |
| Kubevious Pod 重启 | MySQL 内存不足 | 给 MySQL 加资源，或改用 Headlamp |

## 清理

```bash
helm -n dashboard uninstall homepage kubevious
helm -n monitor uninstall uptime-kuma
helm -n monitoring uninstall vm
kubectl delete namespace dashboard monitor monitoring
```

`victoria-metrics-k8s-stack` 会留下 CRD；如果确定不再使用，按官方文档的顺序删除 CRD，避免影响后续安装。

## 进阶挑战

1. 用 Homepage 的注解发现替代手工 `services` 列表，新增一个 Ingress 后自动出现。
2. 给 Uptime Kuma 配置「维护窗口」，在升级集群时暂停告警。
3. 把 Grafana 的告警接到 Alertmanager，再用 n8n 转发到飞书。
4. 用 `vmagent` 抓取一个业务应用的 `/metrics`，在 Grafana 里画出 P95 延迟。

## 小结

- Homepage 解决「入口找不到」，Uptime Kuma 解决「挂了不知道」，Grafana 解决「为什么挂」。
- VictoriaMetrics 单机栈足够 Homelab；要 HA 再上集群版，不要一开始就上分布式。
- 监控栈自己也要被监控：至少给 Grafana、Uptime Kuma 加一条外部探测。

## 延伸阅读

- [Homepage 文档](https://gethomepage.dev/)
- [Uptime Kuma](https://github.com/louislam/uptime-kuma)
- [VictoriaMetrics 文档](https://docs.victoriametrics.com/)
- [Grafana 文档](https://grafana.com/docs/)
- [集群面板：Headlamp 与 Kuboard](/delivery/dashboards)
- [kube-prometheus-stack](/platform/prometheus-stack)
