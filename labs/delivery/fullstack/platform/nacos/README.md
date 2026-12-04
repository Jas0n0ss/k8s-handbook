# Nacos 集群：3 副本 + MySQL 存储

对应文章：[服务注册与配置中心](/delivery/fullstack/nacos)

## 部署

```bash
kubectl apply -f platform/nacos/nacos.yaml
kubectl -n nacos rollout status statefulset/nacos --timeout=5m
```

MySQL 初始化（库、账号、Nacos 表结构）由数据底座的 Job 完成，必须先执行 [`data/mysql/`](../data/mysql/)。

```bash
kubectl apply -f platform/nacos/configmap.yaml
kubectl apply -f platform/nacos/bootstrap-job.yaml
kubectl -n nacos logs job/nacos-bootstrap
```

## 验证

```bash
kubectl -n nacos get pods,svc
curl -s http://nacos.home.arpa/nacos/v1/console/health/readiness
```

控制台：`http://nacos.home.arpa/nacos`，用户名 `nacos`，密码即 `nacos-secrets` 中的 `MYSQL_PASSWORD`（示例为 `ChangeMe-Nacos`，Job 会把默认密码改掉）。

```bash
curl -s "http://nacos.home.arpa/nacos/v1/ns/instance/list?serviceName=order-service&namespaceId=shop&groupName=DEFAULT_GROUP" | jq
```

## 说明

- 三个副本通过 `NACOS_SERVERS` 组成集群，gRPC 端口 9848/9849 必须互通。
- 表结构来自 Nacos 2.5.5 的 `mysql-schema.sql`，升级版本时要重新执行对应版本的 DDL。
- 演示环境关闭了 Nacos 的 TLS；生产在 8848 前加 TLS 或只通过内网 Service 暴露，并轮换 `NACOS_AUTH_TOKEN`（必须是 Base64 编码、解码后至少 32 字节）。
