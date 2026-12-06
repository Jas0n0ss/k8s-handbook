---
level: "L4 · 实战"
difficulty: "实战"
duration: "90 分钟"
prereq: "完成前八章，具备三节点集群"
---

# 部署、验收与故障演练

> 前面八章分别把组件装好，这一章按真实顺序把它们跑起来，并用六类故障验证：链路是通的，不是看起来通。每一步都有预期输出；失败时先看「排错顺序」，再动手改。

## 你将学到

- 从空集群到可下单的完整顺序，以及每一步的前置依赖
- 一份可以打勾的验收清单（而不是「页面能打开」）
- 六类故障的复现、观测与恢复：库存不足、支付拒绝、Pod 被杀、入口限流、Kafka 中断、灰度不达标
- 回滚的三条路径与各自的代价
- 清理顺序，避免删了 namespace 留下 PV/CRD
- 生产加固清单

## 前置检查

```bash
kubectl version --short
helm version --short
kubectl get nodes -o wide
kubectl get sc
```

需要：

- Kubernetes 1.30+，至少 3 个节点（完整平台）
- 默认 StorageClass（Longhorn 或 local-path）
- 节点能访问 `harbor.home.arpa`、`gitlab.home.arpa`
- `/etc/hosts` 已把域名指向 `192.168.2.220`

```bash
getent hosts shop.home.arpa || echo "先配置 hosts"
```

资源不够时只跑本地轨道：

```bash
cd labs/delivery/fullstack
./scripts/local-kind.sh up
```

## 部署顺序

```mermaid
%% title: 依赖顺序：后面的每一步都依赖前面的产物
flowchart TB
  base("0 集群 + CNI + StorageClass"):::external --> plat("1 MetalLB · cert-manager"):::frontend
  plat --> mesh("2 Istio · Higress"):::security
  plat --> repo("3 GitLab · Harbor<br/>ArgoCD · Tekton"):::cloud
  mesh --> obs("4 Prometheus<br/>Loki · Tempo"):::backend
  repo --> data[("5 MySQL · Redis · Kafka")]:::database
  data --> nacos("6 Nacos 集群<br/>+ 配置"):::cloud
  obs --> shop("7 应用 + Ingress"):::frontend
  nacos --> shop
  shop --> gitops("8 App of Apps"):::cloud
  gitops --> verify("9 验收 + 演练"):::security
```

> 图：数据与 Nacos 必须在应用之前；Prometheus 的 CRD 必须在 ServiceMonitor/PodMonitor 之前。

一键脚本把顺序固化在 `scripts/bootstrap.sh`，也可以按阶段执行：

```bash
cd labs/delivery/fullstack
./scripts/bootstrap.sh platform
./scripts/bootstrap.sh data
./scripts/bootstrap.sh sonar
./scripts/bootstrap.sh nacos
./scripts/bootstrap.sh observability
./scripts/bootstrap.sh images
./scripts/bootstrap.sh ci
./scripts/bootstrap.sh shop
./scripts/bootstrap.sh gitops
```

或者一次执行 `./scripts/bootstrap.sh all`。首次会构建并推送镜像、安装 Sonar，整体需要 30–60 分钟。

### 步骤 1 · 平台

```bash
./scripts/bootstrap.sh platform
```

预期：

```bash
kubectl -n higress-system get svc higress-gateway
kubectl -n argocd get deploy
kubectl -n tekton-pipelines get deploy
```

`higress-gateway` 的 `EXTERNAL-IP` 应为 `192.168.2.220`。如果还是 `<pending>`，先解决 MetalLB，别继续。

### 步骤 2 · 数据

```bash
./scripts/bootstrap.sh data
kubectl -n data get innodbcluster,redisfailover,kafka,rabbitmqcluster
kubectl -n data logs job/mysql-bootstrap --tail=30
```

MySQL 首次拉起需要 3–8 分钟。`InnoDBCluster` 的 `ONLINE` 是唯一可信的就绪信号。

### 步骤 3 · SonarQube

```bash
./scripts/bootstrap.sh sonar
kubectl -n sonar get pods
```

`bootstrap` 会等 Sonar 就绪、改默认密码、生成 `tekton-ci` token，并写入 `tekton-pipelines/sonar-auth`。没有资源时跳过这一步，并把 EventListener 的 `sonar-project` 设为空。

### 步骤 4 · Nacos

```bash
./scripts/bootstrap.sh nacos
kubectl -n nacos get pods
kubectl -n nacos logs job/nacos-bootstrap
curl -s http://nacos.home.arpa/nacos/v1/console/health/readiness
```

三个 Nacos Pod 都是 `1/1 Running`，Job 输出 `publish order-service.yaml`。

### 步骤 5 · 可观测

```bash
./scripts/bootstrap.sh observability
kubectl -n observability get pods
```

首次拉镜像较慢，尤其是 Prometheus。等所有 Pod `Running` 再做下一步。

### 步骤 6 · 初始镜像

```bash
./scripts/bootstrap.sh images
docker images | grep harbor.home.arpa/shop
```

预期看到四个服务 `:bootstrap` 与 `feishu-bridge:1.0.0`。如果 `docker login` 失败，先在宿主机信任 Harbor 证书：

```bash
sudo mkdir -p /etc/docker/certs.d/harbor.home.arpa
kubectl -n higress-system get secret home-arpa-tls -o jsonpath='{.data.tls\.crt}' | base64 -d |   sudo tee /etc/docker/certs.d/harbor.home.arpa/ca.crt
```

### 步骤 7 · CI 与凭证

```bash
./scripts/bootstrap.sh ci
kubectl -n tekton-pipelines get tasks,pipelines,eventlisteners
kubectl -n tekton-pipelines get secret ci-secrets harbor-push sonar-auth gitlab-webhook
```

这些 Secret 都应由前面的 bootstrap 自动创建。缺 `git-token` 或 `gitlab-webhook` 时，重新运行 `platform/gitlab/bootstrap.sh`。

### 步骤 8 · 应用

```bash
./scripts/bootstrap.sh shop
kubectl -n shop get pods
```

预期四个服务 + sidecar，每个 `2/2`：

```text
web-...                 2/2   Running
order-service-...       2/2   Running
payment-service-...     2/2   Running
inventory-service-...   2/2   Running
```

如果 `0/2` 或 `1/2`，先看 `kubectl -n shop describe pod` 的 Events。最常见的是 `ImagePullBackOff`（Harbor 证书/凭证）和 `CreateContainerConfigError`（Secret 缺失）。

### 步骤 9 · GitOps

```bash
./scripts/bootstrap.sh gitops
kubectl -n argocd get applications
```

`shop-dev` 应为 `Synced/Healthy`。此时集群的期望状态已经由 Git 接管，后续改动不要再手工 `kubectl apply`。

## 验收清单

### 业务链路

```bash
curl -k -s -X POST https://shop.home.arpa/api/orders \
  -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: accept-001' \
  -d '{"sku":"SKU-001","qty":1,"amount":299.00}' | jq
```

再发一次同一个 key，预期 `id` 与 `paymentTxId` 不变：

```bash
curl -k -s -X POST https://shop.home.arpa/api/orders \
  -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: accept-001' \
  -d '{"sku":"SKU-001","qty":1,"amount":299.00}' | jq '.id, .paymentTxId'
```

- [ ] 返回 `201`，`status=CONFIRMED`，有 `paymentTxId`
- [ ] 用同一个 `Idempotency-Key` 连发两次，返回同一个 `id` 与 `paymentTxId`，库存只扣一次
- [ ] 超量下单返回 `409`，带 `remaining`
- [ ] 非法 SKU 返回 `422`
- [ ] `GET /api/orders?limit=10` 能看到刚创建的订单

### 制品链路

- [ ] Harbor 的 `shop/order-service` 有新的 SHA tag
- [ ] 部署仓库多了一个只改 `newTag` 的 commit
- [ ] `kubectl -n shop get rollout order-service -o jsonpath='{.spec.template.spec.containers[0].image}'` 与新 tag 一致
- [ ] PipelineRun 的 `scan` Task 成功（没有可修复的 HIGH/CRITICAL）

### 流量与网格

```bash
kubectl -n shop get peerauthentication
istioctl proxy-status
kubectl -n shop exec deploy/web -- wget -qO- http://order-service:8080/healthz
```

- [ ] `default` 是 STRICT，`web-permissive` 是 PERMISSIVE
- [ ] `istioctl proxy-status` 所有 sidecar 都是 `SYNCED`
- [ ] 网格内访问 200，网格外访问被拒
- [ ] `curl -k https://shop.home.arpa` 返回页面

### 可观测

- [ ] Grafana「Shop 全链路」有请求曲线
- [ ] Loki 能查到 `order-service` 日志
- [ ] Tempo 能查到一个完整 trace，包含 inventory 与 payment 两段
- [ ] 手工触发测试告警，飞书收到卡片
- [ ] `kubectl -n observability get alertmanager` 显示 1 个副本 Ready

### 安全与策略

```bash
kubectl -n shop get networkpolicy
kubectl -n shop get authorizationpolicy
kubectl -n shop get pod -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.securityContext.runAsNonRoot}{"\n"}{end}'
```

- [ ] 默认拒绝 + 逐条放行
- [ ] 每个服务独立 ServiceAccount
- [ ] 容器 `runAsNonRoot: true`、`allowPrivilegeEscalation: false`、`drop ALL`
- [ ] 镜像来自 Harbor，没有 `latest`

## 故障演练

### 演练一：库存不足

```bash
curl -k -s -o /tmp/409.json -w '%{http_code}\n' -X POST https://shop.home.arpa/api/orders \
  -H 'Content-Type: application/json' -d '{"sku":"SKU-003","qty":5,"amount":9999}'
cat /tmp/409.json
```

预期 `409`，响应里有 `remaining`。订单状态是 `REJECTED`，不应产生扣款。

**观测**：Grafana 的 5xx 不会明显变化（409 不是 5xx），但 `inventory_reserve_total{result="insufficient"}` 会上升。

**恢复**：不需要操作；库存本来就该拒绝。

### 演练二：支付拒绝与库存补偿

先记录库存：

```bash
kubectl -n shop port-forward svc/inventory-service 18081:8080 &
sleep 1
BEFORE=$(curl -s localhost:18081/stock/SKU-001 | jq -r .remaining)
echo "before=$BEFORE"
```

把支付失败率调到 1：

```bash
TOKEN=$(curl -s -X POST http://nacos.home.arpa/nacos/v1/auth/login \
  -d 'username=nacos&password=ChangeMe-Nacos' | jq -r .accessToken)
curl -s -X POST http://nacos.home.arpa/nacos/v1/cs/configs \
  --data-urlencode 'dataId=payment-service.properties' \
  --data-urlencode 'group=DEFAULT_GROUP' \
  --data-urlencode 'tenant=shop' \
  --data-urlencode 'content=payment.max_amount=100000
payment.currency=CNY
payment.chaos_fail_rate=1' \
  --data-urlencode "accessToken=$TOKEN" >/dev/null
kubectl -n shop rollout restart deploy/payment-service
kubectl -n shop rollout status deploy/payment-service --timeout=3m
```

下单：

```bash
curl -k -s -o /tmp/402.json -w '%{http_code}\n' -X POST https://shop.home.arpa/api/orders \
  -H 'Content-Type: application/json' -d '{"sku":"SKU-001","qty":2,"amount":598}'
cat /tmp/402.json
```

预期 `402`，`reason=simulated gateway failure`。检查库存已回补：

```bash
AFTER=$(curl -s localhost:18081/stock/SKU-001 | jq -r .remaining)
echo "after=$AFTER"; [ "$BEFORE" = "$AFTER" ] && echo "补偿成功"
```

**恢复**：把 `payment.chaos_fail_rate` 改回 `0`，重启 payment，再下一单确认成功。

> 这个演练同时验证了「Nacos 配置生效」和「Saga 补偿」。如果库存没回补，看 order 日志里的 `release` 调用与 payment 的 402 响应。

### 演练三：Pod 被杀

```bash
kubectl -n shop delete pod -l app=order-service --wait=false
kubectl -n shop get pod -l app=order-service -w
```

预期：10–30 秒内重建，Rollout 保持 `Healthy`。期间请求可能 502/503，但不会雪崩（HPA 最少 2 副本，PDB 保证至少 1 个可用）。

**观测**：`ShopPodRestarting` 告警会在 15 分钟内触发（如果继续重启）；Grafana 的容器重启面板有数值。

### 演练四：入口限流

```bash
seq 1 300 | xargs -P 50 -I{} curl -k -s -o /dev/null -w '%{http_code}\n' \
  https://shop.home.arpa/api/orders?limit=1 | sort | uniq -c
```

预期出现 `429`。如果全是 200，检查 Ingress 注解是否生效：

```bash
kubectl -n shop get ingress shop -o yaml | grep route-limit
```

**观测**：Higress 的 `istio_requests_total{response_code="429"}` 上升。429 不应触发业务 SLO 告警（它不是 5xx），但应有一条「限流触发」的运营告警。

### 演练五：Kafka 中断

```bash
kubectl -n data delete pod -l strimzi.io/cluster=shop-kafka --wait=false
```

立刻下一单：

```bash
curl -k -s -o /tmp/kafka.json -w '%{http_code}\n' -X POST https://shop.home.arpa/api/orders \
  -H 'Content-Type: application/json' -d '{"sku":"SKU-002","qty":1,"amount":1999}'
cat /tmp/kafka.json
```

预期订单仍然 `201`（先落库、后发事件），但 order 日志出现：

```text
publish order ... failed: ...
```

Kafka 恢复后，outbox relay 会按退避重试，事件最终补发；`shop_outbox_pending` 会先升后降。验证：

```bash
kubectl -n data run mysql-client --rm -it --image=mysql:8.4 --restart=Never -- \
  mysql -h shop-mysql -ushop -p'ChangeMe-MySQL' shop \
  -e "SELECT attempts, published_at IS NULL AS pending, last_error FROM outbox_events ORDER BY created_at DESC LIMIT 5;"
```

**观测**：`ShopOutboxBacklog` 会在积压超过 100 条且持续 10 分钟时触发；Kafka 恢复后 `shop_outbox_pending` 应回到 0。

### 演练六：灰度指标不达标

先构造一个高失败率的版本（例如把 `CHAOS_FAIL_RATE` 打进镜像并发布），然后：

```bash
kubectl argo rollouts -n shop set image order-service \
  order-service=harbor.home.arpa/shop/order-service:<bad-sha>
kubectl argo rollouts -n shop get rollout order-service --watch
```

预期：

```text
Progressing  10%  ...  AnalysisRun order-service-xxxx  Failed
Degraded
```

Rollout 自动 abort，权重回到 100/0。查看原因：

```bash
kubectl -n shop describe analysisrun -l rollouts.argoproj.io/rollout=order-service
```

**恢复**：

```bash
kubectl argo rollouts -n shop undo order-service
kubectl argo rollouts -n shop get rollout order-service
```

## GitHub Actions 的 kind 数据流

`.github/workflows/e2e-kind.yml` 在 GitHub 托管的 kind 里跑真实业务链路：

```text
web → order → inventory/payment → MySQL/Redis → outbox → Kafka
```

该工作流已在 `main` 上实际通过，关键输出：

```text
-- 首页
-- 正常下单
-- 幂等重放
-- 库存不足（SKU-003 初始库存 20，每单 5 件，第 5 单应失败）
-- outbox -> Kafka
outbox 全部已发布：total=6
kafka 收到订单 <uuid> 的事件
本地冒烟通过（含 outbox -> Kafka）
```

它验证的是**代码与数据流**，不是控制面组件：

- 四个服务镜像真实构建、加载进 kind；
- MySQL 8.4、Redis、Nacos standalone、Kafka KRaft 都以真实容器运行；
- 下单成功、`Idempotency-Key` 重放、库存不足 409、参数校验 422；
- `outbox_events.published_at` 被写入；
- 用 `kafka-console-consumer` 从 `order-events` 读到该订单事件。

不覆盖 Harbor、GitLab、Tekton、Argo CD、Istio、Higress：这些控制面不在一次下单的数据路径上，硬塞进单 runner 只会拖长构建时间，并不能证明业务代码正确。它们的清单由 Kustomize 渲染和独立章节的实测覆盖。

本地等价命令：

```bash
cd labs/delivery/fullstack
make e2e-kind
```

## NetworkPolicy 实测

kind 默认的 kindnet **不执行** NetworkPolicy，所以不能用它验证「拒绝」是否生效。用 Calico 起一个专用集群：

```bash
cd labs/delivery/fullstack
./scripts/networkpolicy-test.sh
```

脚本会：

1. 创建 `shop-np` kind 集群（关闭默认 CNI）；
2. 安装 Calico，并把 IP 池改成 kind 的 `10.244.0.0/16`；
3. 建一个 `np-test` 命名空间，服务端监听 8080，带 readiness/liveness 探针；
4. 应用与生产等价的策略：默认拒绝 + 同命名空间放行 + `higress-system` 放行；
5. 分别从同命名空间、`higress-system`、`np-denied` 访问，预期是「放行 / 放行 / 拒绝」；
6. 同时检查服务端 Pod 是否 Ready，这等价于验证 kubelet 探针有没有被默认拒绝挡住。

预期输出：

```text
[ok] server Ready，kubelet 探针未被 NetworkPolicy 阻断
[ok] 同命名空间客户端放行
[ok] higress-system 跨命名空间放行
[ok] 其他命名空间按预期拒绝
NetworkPolicy 实测通过
```

> 2026-12-04 在 kind v1.37 + Calico v3.30.3 上实际执行过，四项全部通过；kubelet 探针没有被 Calico 的默认拒绝挡住。

如果第一项失败，说明 CNI 把节点到 Pod 的探针也纳入策略。在该 CNI 上需要为节点 CIDR 放行健康检查端口，例如：

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: allow-node-probes
spec:
  podSelector: {}
  policyTypes: ["Ingress"]
  ingress:
    - from:
        - ipBlock:
            cidr: 192.168.2.0/24
      ports:
        - protocol: TCP
          port: 8080
```

这是按环境变化的配置，不能直接写死进 base；先在目标 CNI 上跑脚本，再把结果回填到 `21-networkpolicy.yaml`。

失败时脚本会保留 `shop-np` 集群，方便看 `kubectl describe pod` 和 Calico 日志；排查完 `kind delete cluster --name shop-np`。

## 回滚

| 场景 | 命令 | 注意 |
| --- | --- | --- |
| 部署仓库的 bump 有误 | `git revert <sha>` + push | 等 Argo CD 同步，审计最清晰 |
| 紧急止血 | `argocd app rollback shop-dev <revision>` | 不改 Git，事后必须补 revert |
| 单个 Rollout | `kubectl argo rollouts undo order-service` | 只影响这一服务 |
| 数据变更 | 还原备份 + 回滚应用 | 先停止写入，再恢复 |

回滚后必须验证：

```bash
kubectl -n shop get rollout order-service
kubectl -n argocd get app shop-dev
curl -k -s https://shop.home.arpa/api/orders?limit=1 | jq
```

## 清理

按依赖倒序删，避免 CRD 删除后留下孤儿资源：

```bash
./scripts/bootstrap.sh --delete shop
./scripts/bootstrap.sh --delete nacos
./scripts/bootstrap.sh --delete observability
./scripts/bootstrap.sh --delete data
```

平台组件（Harbor、GitLab、Argo CD、Higress、Istio）默认保留：

- Harbor 里有镜像，GitLab 里有代码，误删代价高；
- CRD 删除会连带删除自定义资源，确认后再删。

检查残留：

```bash
kubectl get pv | grep -E 'shop|data|nacos'
kubectl get crd | grep -E 'longhorn|strimzi|mysql|redis|rabbitmq|argoproj|istio|higress'
```

本地轨道：

```bash
./scripts/local-kind.sh down
```

## 生产加固清单

| 项 | 现状 | 生产建议 |
| --- | --- | --- |
| 镜像 tag | commit SHA | SHA + digest，签名 + 准入校验 |
| 密钥 | `ChangeMe-*` | External Secrets + 定期轮换 |
| mTLS | web PERMISSIVE | Istio Gateway 或 Higress mTLS，全链路 STRICT |
| 构建特权 | Buildah privileged | 专用节点池或外部 runner |
| Nacos 配置 | 启动时读取 | 长轮询/监听 + 灰度发布 |
| MySQL | 单集群 | 跨可用区、备份到对象存储、定期恢复演练 |
| Kafka | 3 副本 | 跨机架、min.insync=2、监控 ISR |
| 告警 | 飞书单通道 | 分级路由、抑制、值班表、升级策略 |
| 审计 | Argo CD 历史 | 开启 API 审计日志、镜像签名、SBOM 归档 |
| 成本 | 固定副本 | HPA + VPA + 集群自动伸缩，监控 idle 成本 |

## 第一次跑不通时

按这个顺序缩小范围，不要同时改三个地方：

1. **Pod 起不来** → `describe pod` 的 Events → 镜像/Secret/资源；
2. **Pod 起来但 502** → Service/Endpoints/readiness → NetworkPolicy → mTLS；
3. **下单 500** → order 日志 → MySQL 连接 → Nacos 配置；
4. **下单 402** → payment 日志 → Redis/chaos 配置；
5. **没有指标** → 15020 → PodMonitor 标签 → Prometheus target；
6. **没有日志** → Collector DaemonSet → `/var/log/pods` 挂载 → Loki 标签；
7. **没有 trace** → OTLP endpoint → Collector 日志 → Tempo 查询时间范围。

## 小结

一套平台是否真的可用，不看装了多少组件，而看六个问题能不能回答：

1. 这次发布对应哪个 Git 提交？
2. 线上跑的是哪个镜像 digest？
3. 谁能调用这个服务，传输是否加密？
4. 新版本放量时，指标不达标会不会自动停？
5. 出问题时，指标、日志、链路能不能串起来？
6. 告警有没有到人，恢复后有没有闭环？

这六问都能答上来，这套全链路才算真正跑通。
