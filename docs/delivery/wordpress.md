---
level: "L4 · 实战"
difficulty: "进阶"
duration: "60 分钟"
prereq: "StatefulSet、PVC、Service、Secret"
---

# WordPress 综合实战

> WordPress 是最好的「全对象练习」：它足够简单，却同时需要无状态前端、有状态数据库、共享存储、初始化密码和外部入口。本章把六个清单按依赖顺序跑通，再故意删掉 Pod、备份并恢复数据库、滚动更新，看数据到底在谁手里。

## 你将学到

- MySQL 为什么用 StatefulSet + headless Service，`WORDPRESS_DB_HOST` 该填什么
- RWX 与 RWO 的真实差别，以及它们如何影响副本数和滚动更新策略
- 用 CronJob 做每日备份，并完整演练一次恢复

## 为什么需要它

单跑一个 `kubectl run` 只能验证镜像能启动。真实应用有一串依赖：数据库要先于应用就绪，密码不能写进镜像，上传的文件必须活过 Pod 重建，外部域名要能进来。这些依赖任何一环错位，表现都是「页面打不开」，而原因可能藏在 Secret、PVC 或 DNS 里。

本章的部署由六个清单组成，放在 [`labs/delivery/wordpress/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/wordpress)：

| 文件 | 对象 | 解决的依赖 |
| --- | --- | --- |
| `01-namespace.yaml` | Namespace `blog` | 隔离 |
| `02-secret.yaml` | Secret `mysql` | 凭据不进镜像 |
| `03-mysql.yaml` | headless Service + StatefulSet | 稳定标识、独立数据卷 |
| `04-wordpress.yaml` | RWX PVC + Deployment（2 副本）+ Service | 无状态前端、共享上传目录 |
| `05-ingress.yaml` | Ingress（Traefik） | 外部域名 `blog.home.arpa` |
| `06-backup-cronjob.yaml` | PVC + CronJob | 每日数据库备份 |

另一种常见拆法是 nginx + `wordpress:*-fpm` + MySQL 三层，原理部分会讲它的差异。

```mermaid
%% title: WordPress + MySQL 的请求与存储
flowchart LR
  subgraph L_entry["入口"]
    b("<b>浏览器</b>"):::external
    i("<b>Traefik<br/>Ingress</b><br/>blog.home.arpa"):::frontend
  end
  subgraph L_app["应用"]
    w("<b>wordpress × 2</b><br/>Deployment"):::backend
    m[("<b>mysql-0</b><br/>headless mysql")]:::database
  end
  subgraph L_data["存储"]
    u[("<b>wordpress-html</b><br/>RWX · nfs-csi")]:::database
    p[("<b>data-mysql-0</b><br/>RWO")]:::database
    bk("<b>备份 CronJob</b><br/>mysqldump"):::messagebus
  end
  b --> i
  i --> w
  w -- "mysql-0.mysql:3306" --> m
  w -. "/var/www/html" .-> u
  m -.-> p
  bk -- "每日导出" --> m
```

> 图：单容器路径的请求与存储关系。应用 Pod 无状态，状态分别落在 MySQL 数据卷和 WordPress 上传目录。

## 核心概念

### 为什么 MySQL 是 StatefulSet

StatefulSet 给 Pod 三样 Deployment 给不了的东西：稳定的名字（`mysql-0`）、稳定的网络标识（`mysql-0.mysql`）、以及每个副本独立的 PVC（`volumeClaimTemplates`）。数据库需要「这个 Pod 永远对应这份数据」，所以用 StatefulSet。

配套的 Service 是 headless（`clusterIP: None`），它不做负载均衡，只为每个 Pod 提供 DNS 记录。于是：

- `mysql` 解析到所有就绪 Pod 的 IP 列表；
- `mysql-0.mysql` 精确解析到 0 号 Pod。

清单里 `WORDPRESS_DB_HOST: mysql-0.mysql` 就是后者。它依赖一个前提：应用和数据库在**同一个 namespace**（这里是 `blog`）。跨 namespace 必须写全 `mysql-0.mysql.blog.svc.cluster.local`，否则 DNS 直接失败。

### 初始化只发生一次

`MYSQL_ROOT_PASSWORD`、`MYSQL_DATABASE`、`MYSQL_USER` 这些环境变量只在**数据目录为空**时生效。`/var/lib/mysql` 里已经有数据时，镜像会跳过初始化，你改 Secret 里的密码不会同步到数据库。

这是一个高频事故：有人发现密码错了，改完 Secret 重启 Pod，结果应用还是连不上。要么进库改密码，要么连 PVC 一起删掉重来。

### RWX 与 RWO 的差别

| 访问模式 | 含义 | 本案例用在哪 | 用错的后果 |
| --- | --- | --- | --- |
| `ReadWriteOnce` | 单节点可读写，同节点多 Pod 可挂 | MySQL 数据卷 | 滚动更新时新 Pod 调度到别的节点 → `Multi-Attach error` |
| `ReadWriteMany` | 多节点同时读写 | WordPress 上传目录 | 后端不支持 RWX 时 PVC 永远 `Pending` |

本章 WordPress 跑两副本，两个 Pod 大概率在不同节点，所以上传目录必须 RWX（实验环境用 `nfs-csi`）。只跑一个副本时 RWO 也行，但滚动更新策略要跟着改，见下文。三层拆分路径则是**必须** RWX：nginx 和 php-fpm 两个 Pod 都要挂 `/var/www/html`，而且它们通常不在同一节点。

三层拆分的关键在 nginx 配置：ConfigMap 里 `fastcgi_pass wordpress:9000` 把 PHP 请求转给 fpm，静态文件由 nginx 直接返回；fpm 的 `WORDPRESS_DB_HOST` 既可以写 `mysql-0.mysql`，也可以写 `mysql`（单副本时两者解析到同一个 IP）。

清单的滚动策略是 `maxSurge: 1`、`maxUnavailable: 0`：先起新 Pod 再杀老的。这对可用性友好，但对存储有要求——如果上传目录是 RWO，新 Pod 落到另一节点会卡在 `Multi-Attach error`，更新永远不完成。所以 RWO 必须配 `strategy.type: Recreate`（先停后起，有短暂中断），RWX 才能无中断滚动。

## 动手实验

### 实验：部署、破坏、备份、恢复、更新

**目标**：把六个清单串起来，用删除 Pod 验证持久化，用 CronJob 产出备份并恢复一次被删掉的文章，最后无中断滚动更新。

**环境**：统一实验环境，需要 `nfs-csi` StorageClass（见[存储扩展](/platform/storage-addons)）、Traefik（入口 192.168.2.210）。没有 NFS 时按步骤 1 的说明改成 RWO。

**步骤 1 · 检查存储类**

```bash
kubectl get storageclass
```

```console
NAME                   PROVISIONER             RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION
local-path (default)   rancher.io/local-path   Delete          WaitForFirstConsumer   false
nfs-csi                nfs.csi.k8s.io          Delete          Immediate              true
```

没有 `nfs-csi` 时，修改 `04-wordpress.yaml`：删掉 `storageClassName`、`accessModes` 改成 `["ReadWriteOnce"]`、`replicas: 1`、`strategy` 整段换成 `type: Recreate`。

**步骤 2 · 改密码**

```yaml [labs/delivery/wordpress/02-secret.yaml]
apiVersion: v1
kind: Secret
metadata:
  name: mysql
  namespace: blog
type: Opaque
stringData:
  root-password: "ChangeMe-Root-2026"
  database: wpdb
  user: wpuser
  password: "ChangeMe-WP-2026"
```

`stringData` 写明文，API Server 存储时会转成 base64 的 `data`。这份文件不要带着真实密码提交回 Git。

**步骤 3 · 看懂 MySQL 清单**

```yaml [labs/delivery/wordpress/03-mysql.yaml（节选）]
apiVersion: v1
kind: Service
metadata:
  name: mysql
  namespace: blog
spec:
  clusterIP: None          # headless
  selector:
    app: mysql
  ports:
    - name: mysql
      port: 3306
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: mysql
  namespace: blog
spec:
  serviceName: mysql       # 必须和 headless Service 同名，才会生成 mysql-0.mysql 记录
  replicas: 1
  template:
    spec:
      containers:
        - name: mysql
          image: mysql:8.4.13
          env:
            - name: MYSQL_ROOT_PASSWORD
              valueFrom:
                secretKeyRef: {name: mysql, key: root-password}
            # MYSQL_DATABASE / MYSQL_USER / MYSQL_PASSWORD 同理
          startupProbe:
            exec:
              command: ["sh", "-c", "mysqladmin ping -uroot -p\"$MYSQL_ROOT_PASSWORD\""]
            periodSeconds: 5
            failureThreshold: 60
          volumeMounts:
            - name: data
              mountPath: /var/lib/mysql
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 5Gi
```

**步骤 4 · 部署**

```bash
cd labs/delivery/wordpress
kubectl apply -k .
kubectl -n blog rollout status statefulset/mysql
kubectl -n blog rollout status deployment/wordpress
kubectl -n blog get pods,pvc,svc,ingress -o wide
```

```console
NAME                             READY   STATUS    NODE
pod/mysql-0                      1/1     Running   worker-2
pod/wordpress-7d9c6b8f5d-4xk2p   1/1     Running   worker-1
pod/wordpress-7d9c6b8f5d-qm7zr   1/1     Running   worker-3

NAME                                     STATUS   CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/data-mysql-0       Bound    5Gi        RWO            local-path
persistentvolumeclaim/wordpress-backup   Pending                            local-path
persistentvolumeclaim/wordpress-html     Bound    5Gi        RWX            nfs-csi

NAME                TYPE        CLUSTER-IP     PORT(S)
service/mysql       ClusterIP   None           3306/TCP
service/wordpress   ClusterIP   10.96.88.14    80/TCP

NAME                                  CLASS     HOSTS            ADDRESS
ingress.networking.k8s.io/wordpress   traefik   blog.home.arpa   192.168.2.210
```

`wordpress-backup` 是 `Pending` 很正常：`local-path` 是 `WaitForFirstConsumer`，等第一次备份 Job 调度后才会绑定。两个 WordPress Pod 在不同节点却挂着同一个 RWX 卷。

**步骤 5 · 验证 DNS 与数据库连通**

```bash
kubectl -n blog exec deploy/wordpress -- getent hosts mysql-0.mysql
kubectl -n blog exec mysql-0 -- sh -c 'mysql -uwpuser -p"$MYSQL_PASSWORD" -e "SHOW DATABASES;"'
```

```console
10.244.2.17     mysql-0.mysql.blog.svc.cluster.local
Database
information_schema
performance_schema
wpdb
```

**步骤 6 · 完成安装**

```bash
echo "192.168.2.210 blog.home.arpa" | sudo tee -a /etc/hosts
curl -sI http://blog.home.arpa/ | head -3
```

```console
HTTP/1.1 302 Found
Location: http://blog.home.arpa/wp-admin/install.php
```

浏览器打开 `http://blog.home.arpa`，选语言、填站点标题和管理员账号，完成安装。登录后台发一篇标题为「第一篇」的文章，并在媒体库上传一张图片。

**步骤 7 · 破坏一：删掉 WordPress Pod**

```bash
kubectl -n blog delete pod -l app=wordpress
kubectl -n blog get pods -l app=wordpress -w
kubectl -n blog exec deploy/wordpress -- ls /var/www/html/wp-content/uploads
```

两个新 Pod 重建后，`wp-config.php` 和上传的图片都还在，因为 `/var/www/html` 在 `wordpress-html` 上。刷新页面仍是已安装状态。

**步骤 8 · 破坏二：删掉 MySQL Pod**

```bash
kubectl -n blog get pvc data-mysql-0 -o jsonpath='{.spec.volumeName}{"\n"}'
kubectl -n blog delete pod mysql-0
kubectl -n blog rollout status statefulset/mysql
kubectl -n blog get pvc data-mysql-0 -o jsonpath='{.spec.volumeName}{"\n"}'
```

前后两次输出同一个 PV 名：StatefulSet 用**同一个 PVC** 重建了 `mysql-0`。MySQL 不可用的这几十秒里，前台会显示 `Error establishing a database connection`，就绪后自动恢复，文章还在。

**步骤 9 · 立刻跑一次备份**

CronJob 每天 02:00 才跑，用 `kubectl create job --from` 手动触发一次：

```yaml [labs/delivery/wordpress/06-backup-cronjob.yaml（节选）]
          containers:
            - name: dump
              image: mysql:8.4.13
              env:
                - name: MYSQL_PWD
                  valueFrom:
                    secretKeyRef: {name: mysql, key: root-password}
              command:
                - sh
                - -c
                - |
                  set -eu
                  f=/backup/wpdb-$(date +%Y%m%d-%H%M%S).sql.gz
                  mysqldump -h mysql-0.mysql -uroot --single-transaction --databases wpdb | gzip > "$f"
                  ls -1t /backup/wpdb-*.sql.gz | tail -n +8 | xargs -r rm -f
                  ls -lh /backup
```

```bash
kubectl -n blog create job backup-manual --from=cronjob/mysql-backup
kubectl -n blog wait --for=condition=complete job/backup-manual --timeout=120s
kubectl -n blog logs job/backup-manual
```

```console
total 52K
-rw-r--r-- 1 root root 48K Dec  1 10:42 wpdb-20261201-104230.sql.gz
```

`MYSQL_PWD` 环境变量让 `mysqldump` 不用在命令行写密码（不会出现在 `ps` 里）；`--single-transaction` 让 InnoDB 在不锁表的情况下导出一致快照。

上传目录不在数据库里，要单独打包拷到集群外：

```bash
kubectl -n blog exec deploy/wordpress -- tar czf - -C /var/www/html wp-content/uploads > uploads-$(date +%F).tar.gz
ls -lh uploads-*.tar.gz
```

**步骤 10 · 恢复演练**

在后台把「第一篇」移到回收站并永久删除，确认前台已经看不到。然后起一个临时 Pod 挂载备份 PVC，把最新的备份导回去：

```bash
kubectl -n blog run restore --rm -it --restart=Never --image=mysql:8.4.13 \
  --overrides='{
    "spec": {
      "containers": [{
        "name": "restore",
        "image": "mysql:8.4.13",
        "stdin": true, "tty": true,
        "command": ["sh", "-c", "f=$(ls -1t /backup/wpdb-*.sql.gz | head -1); echo restoring $f; gunzip -c $f | mysql -h mysql-0.mysql -uroot && echo done"],
        "env": [{"name": "MYSQL_PWD", "valueFrom": {"secretKeyRef": {"name": "mysql", "key": "root-password"}}}],
        "volumeMounts": [{"name": "backup", "mountPath": "/backup"}]
      }],
      "volumes": [{"name": "backup", "persistentVolumeClaim": {"claimName": "wordpress-backup"}}]
    }
  }'
```

```console
restoring /backup/wpdb-20261201-104230.sql.gz
done
pod "restore" deleted
```

备份是用 `--databases` 导出的，文件里带 `DROP TABLE IF EXISTS` 和 `USE wpdb`，直接覆盖回去即可。刷新前台，「第一篇」回来了。

::: warning local-path 的备份 PVC 和 MySQL 可能在同一块盘
实验里备份 PVC 用的是默认的 `local-path`，如果它和 `data-mysql-0` 落在同一节点，节点坏了两份一起没。真实环境要把备份推到集群外（对象存储、NFS），或者用 [Velero](/platform/velero) 连同 PVC 一起备份。
:::

**步骤 11 · 无中断滚动更新**

另开一个终端持续探测：

```bash
while true; do
  printf '%s ' "$(date +%T)"
  curl -s -o /dev/null -w '%{http_code}\n' http://blog.home.arpa/
  sleep 0.5
done
```

在原终端更新镜像：

```bash
kubectl -n blog set image deployment/wordpress wordpress=wordpress:7.1.5-php8.4-apache
kubectl -n blog rollout status deployment/wordpress
kubectl -n blog rollout history deployment/wordpress
```

```console
Waiting for deployment "wordpress" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "wordpress" rollout to finish: 1 old replicas are pending termination...
deployment "wordpress" successfully rolled out
```

探测终端应该全程都是 `200`。WordPress 镜像启动时只在 `/var/www/html` 为空时才复制程序文件，所以镜像升级不会覆盖卷里已有的 WordPress 核心文件；核心升级要在后台「更新」页面完成。镜像升级换的是 PHP 和 Apache。

出问题就回滚：

```bash
kubectl -n blog rollout undo deployment/wordpress
```

**步骤 12 · 故障演练：把密码改错**

```bash
kubectl -n blog patch secret mysql -p '{"stringData":{"password":"wrong-password"}}'
kubectl -n blog rollout restart deployment/wordpress
curl -s http://blog.home.arpa/ | grep -o "Error establishing a database connection"
```

WordPress 用新的错误密码连库失败。注意 MySQL 侧没有任何变化——它的账号密码只在初始化时写入过一次。改回来：

```bash
kubectl -n blog patch secret mysql -p '{"stringData":{"password":"ChangeMe-WP-2026"}}'
kubectl -n blog rollout restart deployment/wordpress
```

**步骤 13 · 清理**

```bash
kubectl delete -k labs/delivery/wordpress
kubectl -n blog delete pvc --all
kubectl delete namespace blog
```

### 验证清单

- [ ] `mysql-0` 与两个 wordpress Pod 均 `1/1 Running`，且 wordpress 分布在不同节点
- [ ] `wordpress-html` 为 `RWX`、`data-mysql-0` 为 `RWO`，均 `Bound`
- [ ] 删除任意 Pod 后文章和图片都在
- [ ] `backup-manual` Job 完成，备份 PVC 里有 `.sql.gz`
- [ ] 删掉的文章经恢复后重新出现
- [ ] 滚动更新期间探测全部为 `200`

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| PVC 一直 `Pending` | StorageClass 名不存在；后端不支持 RWX | `kubectl describe pvc`；把 SC 换成集群已有的 |
| `Error establishing a database connection` | `WORDPRESS_DB_HOST` 写错；Secret 键名不匹配 | 在 Pod 内 `getent hosts mysql-0.mysql`；核对 `secretKeyRef` |
| Pod 卡在 `ContainerCreating` | RWO 卷多节点挂载冲突 | `kubectl describe pod` 找 `Multi-Attach`；改用 RWX 或 `Recreate` |
| 重启后图片丢失 | 用了 `emptyDir` 的临时路径 | 检查 Deployment 的 `volumes` 是否真挂了 PVC |
| 备份 Job 报 `Access denied` | Secret 里的 root 密码被改过，和库里不一致 | 用初始化时的密码，或进库 `ALTER USER` 后同步 Secret |
| 滚动更新卡住 | RWO 卷 + `RollingUpdate` 触发 `Multi-Attach` | 改用 RWX，或策略改为 `Recreate` |

## 进阶挑战

1. 把 WordPress 扩到 2 副本，验证 RWX 卷共享上传目录；再故意换成 RWO，观察两个 Pod 的调度结果。
2. 改造备份 CronJob：导出后用 `amazon/aws-cli` 镜像把文件传到 SeaweedFS 的 S3 bucket（部署方式见 [Velero](/platform/velero)），本地只留最近一份。
3. 改成 nginx + `wordpress:*-php8.4-fpm` 三层：nginx 的 ConfigMap 里 `fastcgi_pass wordpress:9000`，两个 Deployment 共同挂载 `wordpress-html`，验证静态文件由 nginx 直接返回。

## 小结

- 应用链路的价值不在「装起来」，而在每个对象解决一个具体依赖：Secret 解决凭据、headless Service 解决稳定标识、PVC 解决状态。
- MySQL 必须用 StatefulSet + `volumeClaimTemplates`，Pod 名与 PVC 名一一对应，删 Pod 不删数据。
- `MYSQL_*` 初始化变量只在空数据目录生效，改密码要进库改，别指望重启。
- RWX 是「多 Pod 共享上传目录」的前提，也是滚动更新不触发 `Multi-Attach` 的前提。

## 延伸阅读

- [MySQL 官方 Docker 镜像](https://hub.docker.com/_/mysql)
- [StatefulSet 官方文档](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
- [WordPress 官方 Docker 镜像](https://hub.docker.com/_/wordpress)
- 相关章节：[微服务商城实战](microservices)、[集群面板：Headlamp 与 Kuboard](dashboards)
