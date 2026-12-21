---
level: "L4 · 实战"
difficulty: "实战"
duration: "75 分钟"
prereq: "Chaos Mesh、k6、MySQL 备份、Velero 基础"
---

# 韧性验证：Chaos Mesh、k6 与恢复演练

> 前面几章证明了「正常路径能跑通」：下单、幂等、outbox、告警。但没有证明两件事：系统在依赖变慢/实例被杀时会不会雪崩，以及数据真的能从备份恢复。韧性靠可重复的实验证明失败边界，配置 `PodDisruptionBudget` 只是其中一步。

## 你将学到

- Chaos Mesh 的安装与三类实验：Pod kill、网络延迟、CPU 压力
- 用 k6 做恒定到达率压测，并把阈值写进 CI
- 从 mysqldump / Velero 恢复，并对比恢复前后的行数
- 把「演练」变成 Job/脚本，而不是一次性手工操作
- 哪些指标能证明系统在故障中仍然健康

## 为什么需要它

手工演练的问题是：

1. **不可重复**：每次操作不一样，结果无法比较；
2. **没有基线**：不知道正常 P95 是多少，故障时无法判断是否退化；
3. **没有恢复验证**：只备份不恢复，等于没有备份。

Chaos Mesh 把故障变成 CRD，k6 把负载变成脚本，恢复脚本把「备份可用」变成可验证的事实。

## 核心概念

```mermaid
%% title: 韧性验证的三条线
flowchart TB
  chaos("Chaos Mesh<br/>Pod / Network / Stress"):::security --> svc("shop 服务"):::backend
  k6("k6<br/>恒定到达率"):::cloud --> svc
  svc --> obs("Prometheus / Grafana"):::backend
  backup("mysqldump / Velero"):::database --> restore("恢复到 shop_restore"):::security
  restore --> check("行数与校验和"):::frontend
```

| 实验 | 观察点 | 通过标准 |
| --- | --- | --- |
| Pod kill | 重建时间、错误率 | 1 分钟内恢复，P95 不持续超标 |
| 网络延迟 | 超时、重试、熔断 | 延迟注入期间错误率可控，移除后恢复 |
| CPU 压力 | HPA、排队、P99 | 扩容触发，未出现雪崩 |
| 备份恢复 | 恢复耗时、行数 | 行数一致，应用能连恢复库 |

## 动手实验

清单在 [`labs/delivery/fullstack/hardening/resilience/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/hardening/resilience)。

### 步骤 1 · 安装 Chaos Mesh

```bash
helm repo add chaos-mesh https://charts.chaos-mesh.org
helm repo update
helm upgrade --install chaos-mesh chaos-mesh/chaos-mesh --version 2.8.10 \
  -n chaos-mesh --create-namespace \
  -f labs/delivery/fullstack/hardening/resilience/chaos-mesh-values.yaml \
  --wait --timeout 10m
kubectl -n chaos-mesh get pods
```

> kind / containerd 的 socket 路径是 `/run/containerd/containerd.sock`；Docker 运行时改成 `/var/run/docker.sock`。

### 步骤 2 · Pod kill

```bash
kubectl apply -f labs/delivery/fullstack/hardening/resilience/experiments/pod-kill.yaml
kubectl -n shop get pod -l app=order-service -w
```

预期：每 2 分钟随机杀一个 order Pod，ReplicaSet/Rollout 在 10–30 秒内补回。观察：

```bash
kubectl argo rollouts -n shop get rollout order-service
kubectl -n observability port-forward svc/prometheus-kube-prometheus-prometheus 9090:9090
```

PromQL：

```text
sum(rate(http_server_requests_seconds_count{namespace="shop",application="order-service"}[1m]))
histogram_quantile(0.95, sum(rate(http_server_requests_seconds_bucket{namespace="shop"}[1m])) by (le))
```

停止实验：

```bash
kubectl delete -f labs/delivery/fullstack/hardening/resilience/experiments/pod-kill.yaml
```

### 步骤 3 · 网络延迟与超时

```bash
kubectl apply -f labs/delivery/fullstack/hardening/resilience/experiments/network-delay.yaml
```

预期：payment 延迟 500ms，order 的 P95 上升；如果 `VirtualService` 的 `perTryTimeout` 是 1s，重试可能把延迟放大。检查：

```bash
kubectl -n shop logs deploy/order-service --tail=50 | grep -i 'timeout\|payment'
```

这个实验的目的是暴露「重试风暴」：如果重试次数过多，延迟故障会被放大成容量故障。修正方式是缩短超时、限制重试、加熔断。

### 步骤 4 · CPU 压力与 HPA

```bash
kubectl apply -f labs/delivery/fullstack/hardening/resilience/experiments/stress-cpu.yaml
kubectl -n shop get hpa order-service -w
```

预期：CPU 上升，HPA 扩到 `maxReplicas`；如果没扩，检查 metrics-server 和 HPA 的 `averageUtilization`。

### 步骤 5 · k6 压测

```bash
kubectl apply -k labs/delivery/fullstack/hardening/resilience/k6/
kubectl -n shop logs job/k6-load -f
```

脚本会以 20 req/s 持续 2 分钟下单，阈值：

```text
http_req_failed < 1%
http_req_duration p95 < 800ms
```

如果库存被耗尽，409 被算作「允许的结果」；这验证的是系统在压力下不返回 5xx，而不是所有请求都成功。

### 步骤 6 · 从备份恢复

先启用备份 CronJob：

```bash
kubectl apply -f labs/delivery/fullstack/hardening/resilience/mysql-backup-cronjob.yaml
kubectl -n data create job --from=cronjob/mysql-backup mysql-backup-manual
kubectl -n data logs job/mysql-backup-manual
```

再跑恢复演练：

```bash
cd labs/delivery/fullstack/hardening/resilience
./restore-drill.sh
```

预期输出：

```text
source orders: 6
restored orders: 6
source outbox: 6
restored outbox: 6
```

行数一致只是最低标准；生产还要比对校验和、关键业务字段，并让应用连到恢复库跑一次只读查询。

Velero 的恢复演练：

```bash
velero backup create shop-drill --include-namespaces shop,data
velero restore create --from-backup shop-drill --namespace-mappings shop:shop-restore
kubectl -n shop-restore get pods
```

### 步骤 7 · 验收

```bash
kubectl -n shop get pods
kubectl -n observability get prometheusrule
```

- [ ] Pod kill 后 1 分钟内恢复
- [ ] 网络延迟期间没有持续 5xx
- [ ] CPU 压力触发 HPA 扩容
- [ ] k6 阈值通过
- [ ] 恢复库行数与源库一致
- [ ] 演练结束后清理 Chaos 实验

## 生产边界

- Chaos Mesh 的 `chaosDaemon` 需要访问容器运行时 socket，权限很高；只装在专用实验集群，不要和生产控制面混跑。
- 实验窗口要短、有自动停止；加 `duration`，并在 CI 里设置超时。
- 不要在生产直接跑 `pod-kill`；先在 staging 用相同拓扑验证。
- 备份要异地/对象存储，并定期做恢复演练；只备份不恢复等于没有备份。
- 压测要单独环境，避免把生产配额打满；k6 的 `constant-arrival-rate` 比 `vus` 更接近真实流量。

## 常见问题与排错

**Chaos Mesh 实验一直 `NotInjected`**

看 `kubectl -n chaos-mesh logs ds/chaos-daemon`；多数是 socket 路径或权限问题。kind 的 containerd socket 在宿主机节点内，不是 macOS 上。

**k6 全部 409**

库存被前面的测试耗尽。重置库存或换 SKU；409 不是失败，但会让成功率指标失真。

**恢复库建表失败**

dump 里包含 `CREATE DATABASE shop` 时，恢复脚本需要 `--no-create-db` 或去掉 `--databases`；当前脚本用 `mysqldump ... shop`，不包含建库语句。

**Velero 恢复后 Pod 起不来**

镜像、StorageClass、Secret 没有一起恢复；备份范围要包含依赖的命名空间和 PV。

## 进阶挑战

1. 把 Chaos 实验放进 Argo Workflows，失败自动清理。
2. 用 Prometheus 的 SLO burn-rate 作为 k6 的停止条件。
3. 做一次跨可用区故障演练，验证 MySQL/Kafka 的选主时间。
4. 把恢复演练做成每周 CronJob，结果推到飞书。

## 小结

韧性验证要留下三份可复用资产，「跑过一次故障」不算产出：

- 一组 Chaos 实验 CR；
- 一份带阈值的 k6 脚本；
- 一个能对比行数的恢复脚本。

下一章进入云上：用 Terraform 管理 AKS，用 Azure DevOps 跑同一条交付链路。
