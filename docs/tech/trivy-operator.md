---
level: "L4 · 技术栈"
difficulty: "入门"
duration: "30 分钟"
prereq: "Helm、镜像与 CVE 基础"
---

# Trivy Operator：持续安全扫描

::: info 本文清单
所有 YAML 与脚本位于 [`labs/security/trivy-operator/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/security/trivy-operator)，文末「本文清单文件」一节有完整内容。
:::

在集群里常驻运行 Trivy，自动扫描每个工作负载的镜像漏洞、配置问题、RBAC 风险和泄露的密钥，结果以 CRD 报告的形式保存，可以直接用 kubectl 查看，也能接入 Prometheus。

| 报告类型 | CRD | 内容 |
| --- | --- | --- |
| 镜像漏洞 | `vulnerabilityreports` | 每个容器镜像的 CVE |
| 配置审计 | `configauditreports` | 缺少 securityContext、以 root 运行等 |
| 密钥泄露 | `exposedsecretreports` | 镜像里打包进去的密钥、Token |
| RBAC 评估 | `rbacassessmentreports` | 权限过大的 Role / ClusterRole |
| 合规 | `clustercompliancereports` | CIS、NSA 等基线 |

先看扫描结果怎么流转：

```mermaid
%% title: Trivy Operator 的扫描与报告链路
flowchart TD
  wl["工作负载<br/>Pod / Deployment"]:::cloud
  op["trivy-operator<br/>监听工作负载"]:::backend
  job[["扫描 Job<br/>并发上限 2"]]:::messagebus
  trivy["Trivy scanner<br/>HIGH / CRITICAL"]:::security
  crd[("报告 CRD<br/>漏洞 / 配置 / 密钥")]:::database
  dev["kubectl / jq<br/>查看明细"]:::external
  prom["Prometheus<br/>抓取指标"]:::backend
  sm[("ServiceMonitor<br/>release: prometheus")]:::database
  graf["Grafana 看板<br/>可视化"]:::frontend

  wl -->|"监听"| op
  op -->|"创建"| job
  job -->|"运行"| trivy
  trivy -->|"返回结果"| op
  op -->|"写入报告"| crd
  crd -.->|"kubectl get"| dev
  prom -->|"按标签抓取"| op
  sm -.->|"声明抓取"| prom
  graf -->|"查询漏洞数"| prom
```

## 安装

```bash
helm repo add aqua https://aquasecurity.github.io/helm-charts/ && helm repo update
```

```bash
helm upgrade --install trivy-operator aqua/trivy-operator --version 0.38.1 -n trivy-system --create-namespace -f values.yaml
```

首次安装后 Operator 会为每个工作负载创建扫描 Job，几分钟后报告陆续生成。

## 查看报告

```bash
kubectl get vulnerabilityreports -A -o wide
```

```bash
kubectl get configauditreports -A -o wide
```

```bash
kubectl get exposedsecretreports -A
```

查看某个 Deployment 的高危漏洞明细：

```bash
kubectl -n apps get vulnerabilityreports -o json | jq -r '.items[].report.vulnerabilities[] | select(.severity=="CRITICAL") | [.vulnerabilityID, .resource, .installedVersion, .fixedVersion] | @tsv'
```

## Grafana 看板

`values.yaml` 已开启 ServiceMonitor，标签 `release: prometheus` 需要与 [apps/prometheus](/platform/prometheus-stack) 安装时的 release 名一致才会被抓取（如果你用的是 `my-prometheus`，改成对应名字）。之后在 grafana.com 的看板库搜索 “Trivy Operator” 导入社区看板，即可按命名空间、严重级别查看漏洞数。

## 与其他组件的配合

| 组件 | 配合方式 |
| --- | --- |
| Harbor | Harbor 自带 Trivy，推送镜像时扫描；Trivy Operator 扫描的是正在运行的镜像，两者互补 |
| Kyverno | Kyverno 拦截“写法不对”的资源，Trivy 发现“镜像里有洞”的资源 |

官方文档：https://aquasecurity.github.io/trivy-operator/latest/

## 本文清单文件

以下文件位于仓库的 [`labs/security/trivy-operator/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/security/trivy-operator)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/security/trivy-operator
```

::: details values.yaml

````yaml [values.yaml]
# Trivy Operator Helm values（chart: aqua/trivy-operator 0.38.x）
# 安装：helm upgrade --install trivy-operator aqua/trivy-operator --version 0.38.1 -n trivy-system --create-namespace -f values.yaml

operator:
  # 同时扫描的 Job 数，家用集群调小避免占满节点
  scanJobsConcurrentLimit: 2
  # 报告保留时间，过期后重新扫描
  scannerReportTTL: 24h
  # 打开的报告类型
  vulnerabilityScannerEnabled: true
  configAuditScannerEnabled: true
  rbacAssessmentScannerEnabled: true
  exposedSecretScannerEnabled: true
  infraAssessmentScannerEnabled: true
  clusterComplianceEnabled: true

trivy:
  # 只报告高危和严重漏洞，减少噪音
  severity: HIGH,CRITICAL
  ignoreUnfixed: true
  resources:
    requests:
      cpu: 100m
      memory: 128M
    limits:
      memory: 1Gi

# 给 kube-prometheus-stack 抓取指标
serviceMonitor:
  enabled: true
  labels:
    release: prometheus
````

:::
