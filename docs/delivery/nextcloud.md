---
level: "L4 · 实战"
difficulty: "进阶"
duration: "70 分钟"
prereq: "PVC、Redis、PostgreSQL、Ingress"
---

# Nextcloud：自建网盘、日历与协作

> Nextcloud 是「传统应用」里最像基础设施的一个：PHP 单体、外部数据库、Redis 文件锁、后台任务、可信域名，任何一环配错都表现为「页面打不开」或「一直转圈」。把这一套跑通，你对有状态 Web 应用的理解会完整很多。

```mermaid
%% title: Nextcloud 的请求、缓存与后台任务
flowchart TB
  client("浏览器 / 客户端"):::external --> traefik("Traefik<br/>cloud.home.arpa"):::frontend
  traefik --> app("nextcloud<br/>Apache · PHP"):::backend
  app --> pg[("PostgreSQL<br/>元数据")]:::database
  app --> redis[("Redis<br/>文件锁 · 缓存")]:::messagebus
  app --> data[("PVC /var/www/html<br/>config · data · apps")]:::database
  cron("cron sidecar<br/>每 5 分钟"):::security --> app
```

> 图：Web 容器处理请求，Redis 负责文件锁与缓存，cron sidecar 跑后台任务；代码、配置和用户文件都在同一个 PVC 里。

## 你将学到

- Nextcloud 的目录结构：代码、`config/`、`data/` 分别是什么，备份要备哪些
- 为什么没有 Redis 会出现「文件锁定」警告，甚至并发写坏文件
- 用 sidecar 跑 `cron.php`，替代默认的 AJAX 后台任务
- 可信域名、反代协议与 `OVERWRITEPROTOCOL` 的关系
- 首次安装、`occ` 运维命令、备份与升级顺序

## 为什么需要它

Nextcloud 不只同步文件，它把日历、联系人、Talk、Office、照片都做成应用：

- **客户端全**：Windows/macOS/Linux、iOS/Android 都有官方客户端，支持虚拟文件与按需同步。
- **数据在自己手里**：文件、日历、通话记录不经过第三方。
- **可扩展**：应用商店里有 Collabora、OnlyOffice、外部存储、LDAP/OIDC 等插件。

代价是资源与复杂度：空载约 1 GB 内存，首次安装要几分钟，升级要跑数据库迁移；它更适合有一台 24 小时在线小主机的人。

## 核心概念

### 一个 PVC，三个目录

| 路径 | 内容 | 备份优先级 |
| --- | --- | --- |
| `/var/www/html/config` | `config.php`、密钥、应用配置 | 必须 |
| `/var/www/html/data` | 用户文件、缩略图、日志 | 必须 |
| `/var/www/html/apps` | 官方与第三方应用代码 | 可重装，建议留 |
| `/var/www/html/core`、`lib` | 镜像自带的代码 | 不需要 |

很多人只备份 `data`，恢复后 `config.php` 里的实例 ID、secret、数据库密码全变了，用户会话和加密应用都会失效。至少备份 `config` + `data` + 数据库。

### Redis 不是可选项

Nextcloud 用 Redis 做两件事：

- **事务性文件锁**：防止两个客户端同时写同一个文件导致损坏。
- **分布式缓存**：多副本或高并发时降低数据库压力。

没有 Redis 时，Nextcloud 会在管理后台报「未配置事务性文件锁定」，并退化成数据库锁或不做锁。单用户也许感觉不到，多端同时同步就会出问题。Docker 镜像在检测到 `REDIS_HOST` 后会自动写入 `memcache.locking` 与 `memcache.distributed` 配置。

### 可信域名与反代

Nextcloud 只接受 `config.php` 中 `trusted_domains` 列表里的 Host 头。用 Traefik 转发时：

- `NEXTCLOUD_TRUSTED_DOMAINS=cloud.home.arpa` 让容器在首次安装时写入该域名；
- `OVERWRITEPROTOCOL=http` 让生成的绝对链接使用 HTTP；上 HTTPS 后改成 `https`；
- 如果 Traefik 与 Nextcloud 之间是 HTTP，而外部是 HTTPS，还要让 Nextcloud 信任反代（`TRUSTED_PROXIES`），否则会报「反向代理配置错误」。

本实验先用 HTTP；接 HTTPS 时把 `OVERWRITEPROTOCOL` 改成 `https`，并给 Ingress 加证书。

### 后台任务：cron 而不是 AJAX

默认模式是 AJAX：用户打开页面时才触发后台任务，关掉浏览器就停。正确做法是用系统 cron 每 5 分钟跑一次 `cron.php`。本实验用同一个镜像做 sidecar：

```yaml
command:
  - /bin/sh
  - -c
  - while true; do su -s /bin/sh www-data -c "php -f /var/www/html/cron.php"; sleep 300; done
```

`su` 切到 `www-data`，避免 cron 以 root 写文件导致权限混乱。

## 动手实验

### 实验：部署 Nextcloud，上传文件、验证 Redis 与 cron、备份恢复

**目标**：`cloud.home.arpa` 完成安装，管理员能登录；`occ status` 显示 `installed: true`；文件锁走 Redis；删 Pod 后文件还在；能导出数据库与配置。

**环境**：统一实验环境，Traefik（`192.168.2.210`），至少 2 GB 可用内存。清单在 [`labs/delivery/nextcloud/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/nextcloud)。

**步骤 1 · 改密码**

```yaml [labs/delivery/nextcloud/02-db.yaml（节选）]
stringData:
  POSTGRES_PASSWORD: "ChangeMe-nextcloud-db"
  ADMIN_PASSWORD: "ChangeMe-nextcloud-admin"
```

**步骤 2 · 部署**

```bash
kubectl apply -k labs/delivery/nextcloud
kubectl -n cloud rollout status statefulset/nextcloud-pg --timeout=180s
kubectl -n cloud rollout status deploy/nextcloud-redis --timeout=120s
kubectl -n cloud rollout status deploy/nextcloud --timeout=900s
```

首次安装会下载/解压应用、建表、初始化管理员，5–10 分钟都正常。如果 `rollout status` 超时，先看日志再决定是否重试：

```bash
kubectl -n cloud logs deploy/nextcloud -c nextcloud --tail=50
```

```console
NAME                            READY   STATUS    RESTARTS   AGE
pod/nextcloud-7c8d9f6b5d-2xj9p  2/2     Running   0          6m
pod/nextcloud-pg-0              1/1     Running   0          6m
pod/nextcloud-redis-...         1/1     Running   0          6m

NAME                                STATUS   CAPACITY
persistentvolumeclaim/nextcloud-data Bound   20Gi
persistentvolumeclaim/data-nextcloud-pg-0 Bound 10Gi
```

**步骤 3 · 配置域名并验证安装**

```bash
echo "192.168.2.210 cloud.home.arpa" | sudo tee -a /etc/hosts
curl -s http://cloud.home.arpa/status.php | jq '{installed, maintenance, version: .versionstring}'
```

```json
{
  "installed": true,
  "maintenance": false,
  "version": "35.0.3"
}
```

浏览器打开 `http://cloud.home.arpa`，用 `admin` / `ChangeMe-nextcloud-admin` 登录。新建一个文件夹，上传一个文件，确认页面和客户端都能看到。

**步骤 4 · 用 occ 检查状态与文件锁**

```bash
kubectl -n cloud exec deploy/nextcloud -c nextcloud -- runuser -u www-data -- php occ status
kubectl -n cloud exec deploy/nextcloud -c nextcloud -- \
  runuser -u www-data -- php occ config:system:get memcache.locking
```

```console
  - installed: true
  - version: 35.0.3.2
  - versionstring: 35.0.3
  - edition:
  - maintenance: false
  - needsDbUpgrade: false
  - productname: Nextcloud
  - extendedSupport: false

\OC\Memcache\Redis
```

第二行返回 `\OC\Memcache\Redis`，说明 `REDIS_HOST` 被入口脚本识别并写入了文件锁配置。看不到的话，检查 Redis Service 与 `REDIS_HOST` 环境变量。

**步骤 5 · 验证 cron sidecar**

```bash
kubectl -n cloud logs deploy/nextcloud -c cron --tail=20
```

sidecar 每 5 分钟执行一次 `cron.php`；没有输出也正常，说明没有报错。更直接的验证是看后台任务是否在跑：

```bash
kubectl -n cloud exec deploy/nextcloud -c nextcloud -- runuser -u www-data -- php occ background-job:list | head
```

子命令名随大版本略有差异；找不到时用 `php occ list | grep background` 查当前版本支持的命令。

**步骤 6 · 破坏：删掉 Nextcloud Pod**

```bash
kubectl -n cloud delete pod -l app=nextcloud
kubectl -n cloud rollout status deploy/nextcloud --timeout=600s
```

新 Pod 会重新挂载 `nextcloud-data`，用户文件、`config.php` 和已安装应用都还在。注意 `Recreate` 策略会先停旧 Pod，重建期间页面短暂 502。

**步骤 7 · 备份**

```bash
kubectl -n cloud exec deploy/nextcloud -c nextcloud -- runuser -u www-data -- php occ maintenance:mode --on

kubectl -n cloud exec nextcloud-pg-0 -- \
  pg_dump -U nextcloud nextcloud | gzip > nextcloud-db-$(date +%F).sql.gz

POD=$(kubectl -n cloud get pod -l app=nextcloud -o jsonpath='{.items[0].metadata.name}')
kubectl -n cloud exec "$POD" -c nextcloud -- \
  tar czf - -C /var/www/html config data \
  > nextcloud-data-$(date +%F).tar.gz

kubectl -n cloud exec deploy/nextcloud -c nextcloud -- runuser -u www-data -- php occ maintenance:mode --off
ls -lh nextcloud-db-*.sql.gz nextcloud-data-*.tar.gz
```

恢复顺序：停 Deployment → 恢复 PostgreSQL → 把 `config` 与 `data` 解回 PVC → 启动 → `occ maintenance:mode --off`。不要只恢复 `data`，否则实例 ID 和加密密钥不匹配。

**步骤 8 · 升级**

Nextcloud 的大版本升级需要跑 `occ upgrade`，不能只换镜像：

```bash
kubectl -n cloud exec deploy/nextcloud -c nextcloud -- runuser -u www-data -- php occ maintenance:mode --on
# 把 35.0.3 换成目标版本
kubectl -n cloud set image deploy/nextcloud nextcloud=nextcloud:35.0.3-apache
kubectl -n cloud rollout status deploy/nextcloud --timeout=900s
kubectl -n cloud exec deploy/nextcloud -c nextcloud -- runuser -u www-data -- php occ upgrade
kubectl -n cloud exec deploy/nextcloud -c nextcloud -- runuser -u www-data -- php occ maintenance:mode --off
```

跨多个大版本时按官方支持的升级路径逐级升，不要从 33 直接跳到 35；升级前必须备份数据库和 `config`。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `Access through untrusted domain` | 域名不在 `trusted_domains` | 加 `NEXTCLOUD_TRUSTED_DOMAINS`，重启 |
| 安装一直转圈或 504 | 资源不足、数据库慢 | 看日志；给 2 GB 内存与足够 CPU |
| 后台提示「文件锁定未配置」 | Redis 未连接 | 检查 `REDIS_HOST` 与 Redis Pod |
| 上传大文件 413 | Apache/Ingress 请求体限制 | 设 `APACHE_BODY_LIMIT=0`，调大 Ingress |
| `Permission denied` 写 data | PVC 权限不对 | 确认 `fsGroup: 33` 与目录属主 |
| cron 不执行 | sidecar 命令失败或时区错 | 看 `-c cron` 日志，手动执行 cron.php |
| 升级后 `needsDbUpgrade` | 只换了镜像没跑 `occ upgrade` | 执行 `php occ upgrade` |
| 502 且 Pod Ready | Ingress 后端端口错 | 检查 Service `nextcloud:80` 与 Endpoints |

## 清理

```bash
kubectl delete -k labs/delivery/nextcloud
```

删除命名空间会连同 20 GiB 的 `nextcloud-data` 一起删；确认备份已经拷出集群。

## 进阶挑战

1. 用 Authentik 给 Nextcloud 配 OIDC 登录，保留本地管理员作为应急入口。
2. 把用户文件放到 NFS 或 S3 主存储，PVC 只保留 `config` 与 `apps`。
3. 接入 Collabora Online，在浏览器里编辑文档。
4. 用 Velero 或 restic 做一次「删 PVC → 恢复」演练，记录 RTO。

## 小结

- Nextcloud 的复杂度来自四个依赖：PostgreSQL、Redis、PVC、cron；缺一个就会在某个功能上出问题。
- 备份要覆盖数据库、`config` 和 `data`，恢复顺序不能反。
- Redis 文件锁属于数据安全的一部分，不是性能优化。
- 大版本升级必须走 `occ upgrade`，升级前先进入维护模式并备份。

## 延伸阅读

- [Nextcloud 官方文档](https://docs.nextcloud.com/)
- [Nextcloud Docker 镜像](https://hub.docker.com/_/nextcloud)
- [Gitea：把 Git 服务搬回集群](gitea)
- [Ghost：单容器博客与内容订阅](ghost)
- [NFS subdir external provisioner](../platform/nfs-provisioner)
