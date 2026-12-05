---
level: "L4 · 实战"
difficulty: "进阶"
duration: "45 分钟"
prereq: "StatefulSet、PVC、MySQL 基础"
---

# Ghost：单容器博客与内容订阅

> WordPress 用 PHP 把「博客」做成了一个插件生态；Ghost 则把「写作、主题、会员、Newsletter」收进一个 Node.js 容器。它没有插件市场，升级路径短，适合想把内容留在自己手里、又不想维护一整套 LAMP 的人。

```mermaid
%% title: Ghost 的请求与数据
flowchart TB
  reader("读者 / 作者"):::external --> traefik("Traefik<br/>ghost.home.arpa"):::frontend
  traefik --> ghost("ghost<br/>Node.js · :2368"):::backend
  ghost --> mysql[("MySQL<br/>文章 · 用户 · 设置")]:::database
  ghost --> content[("PVC<br/>主题 · 图片 · 文件")]:::database
```

> 图：Ghost 只有一个应用容器；结构化数据进 MySQL，主题与上传文件进 `/var/lib/ghost/content`。

## 你将学到

- Ghost 与 WordPress 的取舍：单容器、无插件、内置会员与 Newsletter
- 为什么 Ghost 的 `url` 必须与外部访问地址完全一致
- 用 `fsGroup` 解决 Node.js 容器写 PVC 的权限问题
- 首次在 `/ghost` 创建 owner、发文章、上传图片
- 备份 MySQL 与 content 两个数据源，并完成一次恢复演练

## 为什么需要它

Ghost 的定位是「专业发布」，不是「万能建站」：

- **写作体验好**：编辑器、卡片、成员、订阅、邮件 Newsletter 都在一个后台里。
- **升级简单**：一个镜像 + 一个数据库，没有 PHP 扩展和插件兼容问题。
- **主题即代码**：主题是 Handlebars 模板，放进 `content/themes` 就能切换。

代价是生态小：没有 WooCommerce、没有成千上万的插件；需要复杂表单、电商或论坛时，WordPress 或独立应用更合适。

## 核心概念

### Ghost 的两个数据源

| 数据 | 位置 | 内容 |
| --- | --- | --- |
| 结构化数据 | MySQL | 文章、页面、标签、用户、设置、会员 |
| 文件与主题 | `/var/lib/ghost/content` | 上传图片、主题、重定向、公开文件 |

两者必须一起备份。只备份 MySQL，图片会全部 404；只备份 content，文章和用户都不见了。

### `url` 是硬约束

Ghost 会用配置里的 `url` 生成绝对链接、RSS、后台跳转和邮件里的地址。把它写成 `http://localhost:2368`，你从 `ghost.home.arpa` 打开后台时会被重定向到 localhost，登录直接失败。

本实验在 Deployment 里设置：

```yaml
- name: url
  value: http://ghost.home.arpa
```

换成 HTTPS 时改成 `https://ghost.home.arpa`，并给 Ingress 配好证书；不要只改 Ingress 不改 `url`。

### 为什么需要 fsGroup

官方 Ghost 镜像以 `node` 用户（UID 1000）运行。`local-path` 创建的 PVC 默认属于 root，容器写 `content` 时会报 `EACCES`。Pod 级 `securityContext.fsGroup: 1000` 会让 kubelet 把卷的组改成 1000，并给组读写权限，这是最省事的做法。

### 数据库为什么用 MySQL

Ghost 官方只支持 MySQL 8（不再支持 SQLite 作为生产数据库，也不支持 MariaDB）。MySQL 8.4 是当前 LTS，`mysql:8.4.13` 与 WordPress 实验用的是同一套初始化逻辑：

- `MYSQL_DATABASE` / `MYSQL_USER` / `MYSQL_PASSWORD` 只在数据目录为空时生效；
- 改 Secret 不会改已经初始化的数据库密码；
- 备份用 `mysqldump --single-transaction`。

## 动手实验

### 实验：部署 Ghost，写作、破坏、备份、升级

**目标**：`ghost.home.arpa` 打开前台；`/ghost` 创建 owner 并发布一篇文章；删 Pod 后文章和图片都在；能导出数据库与 content。

**环境**：统一实验环境，Traefik（`192.168.2.210`）。清单在 [`labs/delivery/ghost/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/ghost)。

**步骤 1 · 改密码**

```yaml [labs/delivery/ghost/02-db.yaml（节选）]
stringData:
  MYSQL_ROOT_PASSWORD: "ChangeMe-ghost-root"
  MYSQL_PASSWORD: "ChangeMe-ghost-db"
```

**步骤 2 · 部署**

```bash
kubectl apply -k labs/delivery/ghost
kubectl -n ghost rollout status statefulset/ghost-mysql --timeout=300s
kubectl -n ghost rollout status deploy/ghost --timeout=300s
kubectl -n ghost get pod,pvc,svc,ingress
```

```console
NAME                          READY   STATUS    RESTARTS   AGE
pod/ghost-5f7c9d8b6d-4xk2p    1/1     Running   0          2m
pod/ghost-mysql-0             1/1     Running   0          2m

NAME                  TYPE        CLUSTER-IP     PORT(S)
service/ghost         ClusterIP   10.96.34.12    2368/TCP
service/ghost-mysql   ClusterIP   10.96.34.13    3306/TCP
```

MySQL 首次启动要初始化数据目录，Ghost 会在这期间重试连接并打印 `ECONNREFUSED`，等 MySQL Ready 后自动恢复。用 `kubectl -n ghost logs deploy/ghost -f` 观察即可。

**步骤 3 · 配置域名并打开后台**

```bash
echo "192.168.2.210 ghost.home.arpa" | sudo tee -a /etc/hosts
curl -s -o /dev/null -w '%{http_code}\n' http://ghost.home.arpa/
```

```console
200
```

浏览器打开 `http://ghost.home.arpa/ghost`，创建 owner 账号（邮箱、姓名、密码），进入 Ghost Admin。发一篇标题为「第一篇」的文章，插入一张图片，然后点 Publish。

**步骤 4 · 验证前后台**

```bash
curl -s -o /dev/null -w 'home %{http_code}\n' http://ghost.home.arpa/
curl -s -o /dev/null -w 'admin %{http_code}\n' http://ghost.home.arpa/ghost
kubectl -n ghost exec deploy/ghost -- ls -l /var/lib/ghost/content/images
```

前台 `200`、后台 `200`（或 302 到登录页）都正常；`content/images` 里能看到你上传的图片。文章正文存在 MySQL 里，图片存在 PVC 上。

**步骤 5 · 破坏：删掉 Ghost Pod**

```bash
kubectl -n ghost delete pod -l app=ghost
kubectl -n ghost rollout status deploy/ghost --timeout=300s
```

刷新前台，文章和图片都还在：Deployment 重建了 Pod，`ghost-content` 这个 PVC 被重新挂载。再删一次 MySQL Pod：

```bash
kubectl -n ghost delete pod ghost-mysql-0
kubectl -n ghost rollout status statefulset/ghost-mysql
```

StatefulSet 会复用同一个 PVC，文章不会丢。

**步骤 6 · 备份数据库与 content**

```bash
kubectl -n ghost exec ghost-mysql-0 -- \
  sh -c 'mysqldump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction ghost' \
  | gzip > ghost-db-$(date +%F).sql.gz

POD=$(kubectl -n ghost get pod -l app=ghost -o jsonpath='{.items[0].metadata.name}')
kubectl -n ghost exec "$POD" -- tar czf - -C /var/lib/ghost/content . \
  > ghost-content-$(date +%F).tar.gz

ls -lh ghost-db-*.sql.gz ghost-content-*.tar.gz
```

恢复顺序：

1. 停掉 Ghost Deployment（`kubectl -n ghost scale deploy/ghost --replicas=0`）。
2. 用 `gunzip -c ghost-db-*.sql.gz | mysql -h ... -uroot -p ghost` 恢复数据库。
3. 把 content 解回 PVC。
4. 把 Deployment 扩回 1。

恢复后如果图片 404，先检查 `content/images` 的权限与 `fsGroup`。

**步骤 7 · 升级**

```bash
# 把 6.81.2 换成目标版本
kubectl -n ghost set image deploy/ghost ghost=ghost:6.81.2-alpine
kubectl -n ghost rollout status deploy/ghost --timeout=300s
```

Ghost 启动时会自动跑数据库迁移；跨大版本升级前先备份，并看 [Ghost 升级文档](https://ghost.org/docs/update/)。升级失败时，回滚镜像不一定能回滚已迁移的数据库，所以备份比回滚更重要。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Ghost 反复 `ECONNREFUSED 3306` | MySQL 未就绪或 Service 名错 | 查 `ghost-mysql` Pod 与 Secret |
| 后台一直跳 localhost | `url` 配成了 localhost | 改成实际域名后重启 |
| 上传图片 `EACCES` | PVC 权限不足 | 确认 `fsGroup: 1000` 与 PVC |
| 502 Bad Gateway | Service 端口或 Ingress 后端错 | `kubectl -n ghost get endpoints ghost` |
| 登录后空白页 | 反代协议/域名不一致 | 统一 `url` 与访问协议 |
| MySQL 初始化失败 | 数据目录已有旧数据、密码不一致 | 改 Secret 或删除 MySQL PVC 重来 |
| 升级后启动失败 | 数据库迁移不兼容 | 用备份恢复，按版本路径升级 |

## 清理

```bash
kubectl delete -k labs/delivery/ghost
```

命名空间删除会连同 PVC 一起删除；确认备份已经拷出集群。

## 进阶挑战

1. 配置 SMTP，开启 Ghost 的会员与 Newsletter，给自己发一封订阅邮件。
2. 写一个自定义主题，放进 `content/themes`，在后台切换并验证。
3. 把 `url` 改成 HTTPS，用 cert-manager 签发证书，验证后台不再跳 HTTP。
4. 用 n8n 每天把 Ghost 的新文章同步到 Mastodon 或 Telegram。

## 小结

- Ghost 的简单来自「一个容器 + 一个数据库」，但 `url`、`content` 权限和 MySQL 初始化是三个高频坑。
- 文章在数据库，主题与图片在 PVC，备份必须两边都覆盖。
- 单副本 + RWO + `Recreate` 足够 Homelab；要横向扩展时，先把 content 换成 RWX 或对象存储。
- 与 WordPress 相比，Ghost 少了插件生态，多了可预测的升级路径。

## 延伸阅读

- [Ghost 官方文档](https://ghost.org/docs/)
- [Ghost Docker 镜像](https://hub.docker.com/_/ghost)
- [WordPress 综合实战](wordpress)
- [Gitea：把 Git 服务搬回集群](gitea)
