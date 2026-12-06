---
level: "L4 · 实战"
difficulty: "实战"
duration: "70 分钟"
prereq: "StatefulSet、PVC、StorageClass、Operator 基础"
---

# 数据与存储：MySQL、Redis、Kafka 与 Longhorn

> 应用可以随时重建，数据不行。这一章把四类有状态组件放到位：事务库 MySQL、缓存/库存/幂等 Redis、事件流 Kafka、队列 RabbitMQ，底座是 Longhorn。重点在搞清楚每个 Operator 创建了哪些 Service、持久化边界在哪、丢一个 Pod 会怎样、备份怎么验证。

## 你将学到

- MySQL Operator 的 InnoDB Cluster 拓扑、Service 命名与连接方式
- Redis Sentinel 的选主过程，以及应用该连哪个地址
- Kafka KRaft 模式下 controller/broker 合一与分离的取舍
- RabbitMQ quorum queue 的适用场景
- Longhorn 的副本数、快照与备份目标
- 四类故障演练：杀主库、杀 Redis master、杀 Kafka broker、删 PVC

## 数据版图

```mermaid
%% title: 数据组件的依赖与消费者
flowchart TB
  subgraph shop["shop"]
    ord("order"):::backend
    pay("payment"):::backend
    inv("inventory"):::backend
  end
  subgraph data["data 命名空间"]
    mysql[("MySQL<br/>InnoDB Cluster")]:::database
    redis[("Redis<br/>Sentinel")]:::database
    kafka[("Kafka<br/>KRaft")]:::messagebus
    rabbit[("RabbitMQ<br/>quorum")]:::messagebus
  end
  lh[("Longhorn")]:::cloud
  ord --> mysql
  ord -->|"事件"| kafka
  pay --> redis
  inv --> redis
  inv -.->|"未来扩展"| mysql
  rabbit -.->|"延迟任务"| ord
  mysql & redis & kafka & rabbit --> lh
```

> 图：order 同时依赖 MySQL 与 Kafka，payment 与 inventory 共用 Redis；RabbitMQ 预留给延迟/优先级任务。

## Longhorn：先有存储再谈有状态

```bash
helm repo add longhorn https://charts.longhorn.io
helm upgrade --install longhorn longhorn/longhorn --version 1.13.0 -n longhorn-system --create-namespace \
  -f labs/delivery/fullstack/data/longhorn/values.yaml
kubectl -n longhorn-system rollout status deploy/longhorn-driver-deployer --timeout=10m
```

```bash
kubectl get sc
```

```text
NAME                 PROVISIONER          RECLAIMPOLICY   VOLUMEBINDINGMODE
longhorn (default)   driver.longhorn.io   Delete          Immediate
```

关键值：

```yaml
persistence:
  defaultClassReplicaCount: 2
defaultSettings:
  defaultReplicaCount: 2
```

- 单节点集群只能 `replicaCount=1`，否则 PVC 永远 Pending。
- 生产至少 3 节点，每节点一块独立盘；不要把 Longhorn 的数据盘和系统盘混在一起。
- `reclaimPolicy: Delete` 适合实验；生产用 `Retain`，避免误删 PVC 把数据一起带走。

## MySQL：InnoDB Cluster

```bash
helm repo add mysql-operator https://mysql.github.io/mysql-operator/
helm upgrade --install mysql-operator mysql-operator/mysql-operator --version 2.3.2 \
  -n mysql-operator --create-namespace --wait
kubectl apply -f labs/delivery/fullstack/data/mysql/cluster.yaml
```

拓扑：3 个 MySQL 实例（1 主 2 从）+ 1 个 Router。Operator 负责组复制、选主、故障切换。

```bash
kubectl -n data get innodbcluster
kubectl -n data get pods -l mysql.oracle.com/cluster=shop-mysql
```

预期：

```text
NAME         STATUS   INSTANCES   READY
shop-mysql   ONLINE   3           3
```

### 连哪个地址

| Service | 端口 | 用途 |
| --- | --- | --- |
| `shop-mysql` | 3306 | 实例直连（实验用） |
| `shop-mysql-router` | 6446 / 6447 | Router 读写 / 只读（生产推荐） |
| `shop-mysql-instances` | 3306 | Headless，运维排查 |

本文的应用连 `shop-mysql`：

```yaml [services/order-service/src/main/resources/application.yml]
url: jdbc:mysql://${MYSQL_HOST:shop-mysql.data.svc.cluster.local}:3306/${MYSQL_DB:shop}
```

如果 Operator 版本创建的服务名不同（`kubectl -n data get svc` 确认），改 `MYSQL_HOST` 即可。

### 初始化库与账号

```bash
kubectl -n data logs job/mysql-bootstrap --tail=50
```

Job 做三件事：建 `shop` / `nacos` 库、建同名用户、导入 Nacos 2.5.5 的表结构。表结构从 GitHub 拉取，离线环境先下载到本地再挂 ConfigMap。

`order-service` 的表由 Flyway 管理：

```sql
CREATE TABLE IF NOT EXISTS orders (
    id            VARCHAR(36)    NOT NULL PRIMARY KEY,
    sku           VARCHAR(64)    NOT NULL,
    qty           INT            NOT NULL,
    amount        DECIMAL(12, 2) NOT NULL,
    status          VARCHAR(16)  NOT NULL,
    payment_tx_id   VARCHAR(64)  NULL,
    idempotency_key VARCHAR(64)  NULL UNIQUE,
    created_at    DATETIME(3)    NOT NULL,
    ...
);
```

应用启动时 `ddl-auto: validate` 会校验实体与表是否一致，不一致直接失败——这是有意的，避免 Hibernate 在生产偷偷改表。

### 事务性 outbox

订单确认和事件入队必须同一个事务。`outbox_events` 与 `orders` 同库：

```sql
CREATE TABLE outbox_events (
    id              VARCHAR(36)  NOT NULL PRIMARY KEY,
    aggregate_type  VARCHAR(64)  NOT NULL,
    aggregate_id    VARCHAR(36)  NOT NULL,
    event_type      VARCHAR(64)  NOT NULL,
    payload         VARCHAR(4000) NOT NULL,
    published_at    DATETIME(3)  NULL,
    next_attempt_at DATETIME(3)  NOT NULL,
    attempts        INT          NOT NULL DEFAULT 0,
    last_error      VARCHAR(512) NULL,
    ...
);
```

relay 每 2 秒用 `FOR UPDATE SKIP LOCKED` 抢一批未发送事件，同步发 Kafka；失败写 `attempts` 和指数退避时间。多副本不会抢同一行，但投递语义是**至少一次**，消费端要按 `orderId` 去重。

集成测试 `OutboxIntegrationTest` 用 Testcontainers 起真实 `mysql:8.4` 和 `apache/kafka:3.9.0`，验证 Flyway 建表、`SKIP LOCKED` 查询、订单确认与 outbox 同事务、以及 relay 最终把事件写到 `order-events`。

### 故障演练：杀主库

```bash
PRIMARY=$(kubectl -n data get pod -l mysql.oracle.com/cluster=shop-mysql,role=primary -o name | head -1)
kubectl -n data delete $PRIMARY
kubectl -n data get innodbcluster shop-mysql -w
```

预期：30–60 秒内选出新主，`ONLINE` 恢复；应用侧会出现短暂连接错误，HikariCP 重连后恢复。观察：

```bash
kubectl -n shop logs deploy/order-service --tail=100 | grep -i 'connection\|failover'
```

## Redis：Sentinel 与幂等

```bash
helm repo add redis-operator https://spotahome.github.io/redis-operator
helm upgrade --install redis-operator redis-operator/redis-operator --version 3.3.0 \
  -n redis-operator --create-namespace --wait
kubectl apply -f labs/delivery/fullstack/data/redis/redisfailover.yaml
```

拓扑：3 个 Redis + 3 个 Sentinel。Operator 创建三个 Service：

| Service | 用途 |
| --- | --- |
| `rfs-shop-redis` | 当前 master |
| `rfs-shop-redis-sentinel` | Sentinel，客户端做选主 |
| `rfs-shop-redis-readonly` | 只读副本 |

应用连 master Service：

```yaml
env:
  - name: REDIS_ADDR
    value: rfs-shop-redis.data.svc.cluster.local:6379
```

### 库存扣减

inventory 的多副本共享同一份库存，key 是 `shop:stock:<sku>`，扣减用 Lua 保证「检查 + DECRBY」原子：

```lua
local v = redis.call('GET', KEYS[1])
if not v then return {-1, 0} end
local n = tonumber(v)
if n < tonumber(ARGV[1]) then return {0, n} end
return {1, redis.call('DECRBY', KEYS[1], ARGV[1])}
```

启动时用 `SETNX` 播种初始库存，不会覆盖已有值；补偿走 `INCRBY`。没有配置 `REDIS_ADDR` 时服务退回进程内 map，那种模式只能跑单副本，否则会各扣各的。

### 幂等键

payment 用 Redis 存幂等结果：

```go
key := "pay:idem:" + req.OrderID
// SET key <response-json> EX 86400
```

同一订单重复扣款返回同一个 `txId`，并标记 `duplicate: true`。支付幂等只能防「同一张订单重复扣款」；订单服务自己还要处理客户端重试，用 `Idempotency-Key` + 数据库唯一索引保证「同一个 key 只创建一张订单」，否则服务端换一个 UUID 就能绕过支付幂等。

### 故障演练：杀 master

```bash
MASTER=$(kubectl -n data get pod -l redisfailover/shop-redis,redis-role=master -o name | head -1)
kubectl -n data delete $MASTER
kubectl -n data get redisfailover shop-redis -w
```

预期：Sentinel 在 10–30 秒内提升新 master，`rfs-shop-redis` 的 Endpoints 指向新 Pod。期间支付会短暂失败，订单侧会补偿库存。

## Kafka：KRaft 三节点

```bash
helm repo add strimzi https://strimzi.io/charts/
helm upgrade --install strimzi strimzi/strimzi-kafka-operator --version 1.3.1 \
  -n strimzi --create-namespace --wait
kubectl apply -f labs/delivery/fullstack/data/kafka/kafka.yaml
```

```bash
kubectl -n data get kafka,kafkatopic,kafkanodepool
```

预期：

```text
NAME         DESIRED KAFKA REPLICAS   DESIRED ZK REPLICAS   READY
shop-kafka   3                                               True

NAME           PARTITIONS   REPLICATION FACTOR
order-events   6            3
```

KRaft 下没有 ZooKeeper；三个节点同时是 controller 和 broker，适合中小集群。更大规模应把 controller 与 broker 拆成两个 NodePool，避免选举影响数据面。

应用侧：

```yaml
env:
  - name: KAFKA_BOOTSTRAP
    value: shop-kafka-kafka-bootstrap.data.svc.cluster.local:9092
```

order 不再直接同步发 Kafka。订单确认与 outbox 入队在一个事务里提交，relay 从 `outbox_events` 取事件后发布，key 是订单号，保证同一订单落到同一分区：

```java
kafka.send("order-events", event.getAggregateId(), event.getPayload());
```

Kafka 不可用时 relay 记录 `attempts` 与 `last_error`，按 2/4/8… 秒退避；Kafka 恢复后继续补发。订单接口不会因为 Kafka 慢而阻塞，`shop_outbox_pending` 是指标上的第一信号。

### 故障演练：杀 broker

```bash
kubectl -n data delete pod shop-kafka-dual-role-1
kubectl -n data get kafka shop-kafka -w
```

预期：分区 leader 重新选举，生产者在重试窗口内恢复。消费端若开启了 `enable.auto.commit`，可能重复消费；生产消费者要幂等。

## RabbitMQ：留给延迟任务

```bash
kubectl apply -f https://github.com/rabbitmq/cluster-operator/releases/latest/download/cluster-operator.yml
kubectl apply -f labs/delivery/fullstack/data/rabbitmq/cluster.yaml
```

三副本 + quorum queue。本实战的主链路不用它，原因很简单：Kafka 适合「事件流、可回放、多消费者」，RabbitMQ 适合「任务分发、延迟、优先级」。下单通知如果用 RabbitMQ，延迟队列会比 Kafka 的定时消费更自然。

## 备份与恢复

| 组件 | 方式 | 验证 |
| --- | --- | --- |
| MySQL | `mysqldump` CronJob 到 S3/MinIO | 恢复到新库，比对行数 |
| Redis | RDB/AOF + PVC 快照 | 杀 Pod 后 key 仍在 |
| Kafka | 跨集群 MirrorMaker 或 Topic 备份 | 消费端能读到历史 |
| Longhorn | VolumeSnapshot + 备份到 S3 | 从快照恢复 PVC |
| 整个命名空间 | Velero | `velero restore` 到新 namespace |

MySQL 的备份 CronJob 示例：

```yaml
schedule: "0 2 * * *"
command:
  - sh
  - -c
  - mysqldump -h shop-mysql -ushop -p"$MYSQL_PASSWORD" --single-transaction shop > /backup/shop-$(date +%F).sql
```

`--single-transaction` 对 InnoDB 是必须的，否则备份期间会锁表。

## 容量与性能

| 组件 | 实验值 | 生产建议 |
| --- | --- | --- |
| MySQL | 20Gi × 3 | 数据量 × 3，binlog 单独盘 |
| Redis | 5Gi × 3 | 热数据 × 2，开启 maxmemory-policy |
| Kafka | 20Gi × 3 | 按「日吞吐 × 保留天数 × 副本数」算 |
| RabbitMQ | 10Gi × 3 | 镜像/仲裁队列看消息体积 |
| Longhorn | 2 副本 | 3 副本 + 独立备份目标 |

Kafka 的磁盘估算：

```text
日增消息 10GB × 保留 7 天 × 副本 3 = 210GB
```

不要只看当前数据量，保留策略和副本数会放大三倍。

## 安全

- MySQL：开启 TLS（Operator 支持 `tls.secretName`），应用账号最小权限，禁止 root。
- Redis：开启 ACL 或 `requirepass`；本文靠 NetworkPolicy 限制来源。
- Kafka：内网 listener 目前是 PLAINTEXT；生产用 TLS + SCRAM/OAuth。
- RabbitMQ：默认用户密码在 Secret 里，管理插件不要暴露到公网。
- 所有 Secret 用 External Secrets / Sealed Secrets 管理，仓库里只放 `ChangeMe-*`。

## 排错

**PVC 一直 Pending**

`kubectl describe pvc` 看 StorageClass 是否存在、Longhorn 节点是否 Ready、副本数是否大于节点数。

**MySQL Pod 起不来，日志 `Access denied`**

`shop-mysql-root` 的 `rootHost` 必须是 `%`；改过密码后 Operator 不会自动同步到已有 Pod。

**Redis 客户端连上就断**

连了 Sentinel 端口（26379）而不是 master 端口（6379），或用了只读 Service 做写操作。

**Kafka `LEADER_NOT_AVAILABLE`**

topic 的副本数大于 broker 数，或 `min.insync.replicas` 大于可用副本。`kubectl -n data get kafkatopic order-events -o yaml` 检查。

**Longhorn 卷 `degraded`**

节点掉线或磁盘满。先腾空间，再等重建；不要在 degraded 时删副本。

## 进阶挑战

1. 给 MySQL 配 Router + TLS，应用改连 6446，验证证书校验。
2. 给 Redis 开 ACL，payment 用最小权限用户。
3. 把 Kafka 拆成 3 controller + 3 broker，比较选举稳定性。
4. 用 Velero 备份 `shop` + `data`，在另一个 namespace 恢复并跑通下单。

## 小结

数据层的关键是「连接地址、持久化边界、故障切换时间」三件事清楚，组件多并不重要。下一章把应用和数据产生的指标、日志、链路收上来，并在异常时把人叫醒。
