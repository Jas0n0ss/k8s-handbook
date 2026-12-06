# 数据底座：MySQL / Redis / Kafka / RabbitMQ / Longhorn

对应文章：[数据与存储](/delivery/fullstack/data)

## 安装顺序

```bash
# 1. Longhorn（若集群已有默认 StorageClass 可跳过）
helm repo add longhorn https://charts.longhorn.io
helm upgrade --install longhorn longhorn/longhorn --version 1.13.0 -n longhorn-system --create-namespace -f longhorn/values.yaml

# 2. MySQL Operator
helm repo add mysql-operator https://mysql.github.io/mysql-operator/
helm upgrade --install mysql-operator mysql-operator/mysql-operator --version 2.3.2 -n mysql-operator --create-namespace

# 3. Redis Operator
helm repo add redis-operator https://spotahome.github.io/redis-operator
helm upgrade --install redis-operator redis-operator/redis-operator --version 3.3.0 -n redis-operator --create-namespace

# 4. Strimzi
helm repo add strimzi https://strimzi.io/charts/
helm upgrade --install strimzi strimzi/strimzi-kafka-operator --version 1.3.1 -n strimzi --create-namespace

# 5. RabbitMQ Operator
kubectl apply -f https://github.com/rabbitmq/cluster-operator/releases/latest/download/cluster-operator.yml
```

## 创建实例

```bash
kubectl apply -f mysql/cluster.yaml
kubectl -n data wait --for=condition=Ready innodbcluster/shop-mysql --timeout=15m
kubectl -n data logs job/mysql-bootstrap

kubectl apply -f redis/redisfailover.yaml
kubectl apply -f kafka/kafka.yaml
kubectl apply -f rabbitmq/cluster.yaml
```

## 验证

```bash
kubectl -n data get pods,svc
kubectl -n data get innodbcluster,redisfailover,kafka,rabbitmqcluster
```

MySQL：

```bash
kubectl -n data run mysql-client --rm -it --image=mysql:8.4 --restart=Never -- \
  mysql -h shop-mysql.data.svc.cluster.local -ushop -p'ChangeMe-MySQL' -e "SHOW DATABASES;"
```

Redis（服务名由 Operator 生成，`rfs-shop-redis` 指向 master）：

```bash
kubectl -n data run redis-client --rm -it --image=redis:7.4 --restart=Never -- \
  redis-cli -h rfs-shop-redis.data.svc.cluster.local ping
```

Kafka：

```bash
kubectl -n data run kafka-cli --rm -it --image=quay.io/strimzi/kafka:latest-kafka-4.0.0 --restart=Never -- \
  bin/kafka-topics.sh --bootstrap-server shop-kafka-kafka-bootstrap:9092 --list
```

## 说明

- 演示用 MySQL 走 Router 之前的 `shop-mysql` Service；生产建议连 Router（读写 6446、只读 6447）并开启 TLS。
- Redis 未开密码，靠 NetworkPolicy 限制来源；生产开启 `spec.auth` 或 ACL。
- Kafka 使用 KRaft，无 ZooKeeper；`order-events` 6 分区、3 副本。
- RabbitMQ 用 quorum queue，三副本；本实战只用 Kafka，RabbitMQ 留给需要延迟队列/优先级的场景。
