---
level: "L4 · 实战"
difficulty: "入门"
duration: "45 分钟"
prereq: "Deployment、StatefulSet、Secret、Ingress"
---

# MoonTV Plus：自托管影视聚合

> MoonTV Plus 是一个 Next.js 写的影视聚合站点：自己不存视频，只按配置去各资源站的苹果 CMS V10 接口搜索、拉取剧集，再在浏览器里播放。它很适合练「无状态应用 + 有状态存储」的拆分：应用随时可以删了重建，用户、收藏与播放记录全在 Kvrocks 里。

```mermaid
%% title: MoonTV Plus 的请求与数据
flowchart TB
  user("浏览器"):::external --> traefik("Traefik<br/>tv.home.arpa"):::frontend
  traefik --> app("moontvplus<br/>Next.js · :3000"):::backend
  app --> kv[("Kvrocks<br/>用户 · 收藏 · 播放记录")]:::database
  app -.->|"苹果 CMS V10 API"| src("资源站<br/>站长自行配置"):::cloud
```

> 图：应用只有一个无状态容器；数据进 Kvrocks（兼容 Redis 协议、落盘到 RocksDB），视频内容来自站长在后台配置的资源站。

::: warning 部署后是空壳
上游镜像不带任何播放源和直播源，需要站长在管理后台自行填写配置。上游还声明不希望在国内社交平台和「科技周刊」类站点宣传该项目，本章只把它当作 Kubernetes 部署练习。
:::

## 你将学到

- 把「应用 + 存储」拆成 Deployment 与 StatefulSet，并说清楚各自为什么这么选
- 用 Secret 的 `envFrom` 注入站长账号，不把密码写进 Deployment
- 处理 Kvrocks 数据目录的写权限问题
- 在管理后台导入配置文件，并验证数据确实落在 PVC 上
- 用 `kubectl set image` 升级，并在升级前备份 Kvrocks

## 为什么需要它

- **结构简单**：一个应用容器加一个 KV 存储，十分钟能跑起来，适合作为第一个「自己的」家庭服务。
- **存储可选**：上游支持 Kvrocks、Redis、SQLite、Postgres、Upstash 等多种存储。本章选 Kvrocks：协议兼容 Redis，数据默认落盘，比 Redis 少了丢数据的担心。
- **更新频繁**：上游几乎每周都会发版，正好练习固定版本、备份和滚动升级。

## 核心概念

### 为什么应用用 Deployment、Kvrocks 用 StatefulSet

| 组件 | 控制器 | 原因 |
| --- | --- | --- |
| moontvplus | Deployment | 不在本地保存状态，Pod 可随时替换，滚动升级 |
| Kvrocks | StatefulSet | 需要稳定的 PVC；Pod 重建后必须挂回同一块盘 |

应用通过 `redis://kvrocks:6666` 访问存储，这个地址是 Service 的 DNS 名，与 Pod IP 无关。

### 环境变量

| 变量 | 作用 | 本章取值 |
| --- | --- | --- |
| `USERNAME` / `PASSWORD` | 站长账号，必填 | 来自 Secret `moontv-auth` |
| `NEXT_PUBLIC_STORAGE_TYPE` | 存储类型，必填 | `kvrocks` |
| `KVROCKS_URL` | Kvrocks 连接地址 | `redis://kvrocks:6666` |
| `CRON_PASSWORD` | 保护 `/api/cron` 定时任务端点 | 来自 Secret |
| `NEXT_PUBLIC_SITE_NAME` | 站点名称 | `MoonTV` |

### Kvrocks 的写权限

kvrocks 镜像以非 root 用户运行，上游文档要求挂载的数据目录可写。块存储可以用 `fsGroup` 解决；NFS 等不支持 `fsGroup` 的存储，用一个 initContainer 先把目录权限放开。本章清单两种存储都能用。

## 动手实验

### 实验：部署、配置、破坏、升级

**目标**：`tv.home.arpa` 打开登录页；站长登录后导入配置文件；删掉两个 Pod 后配置与账号都还在；完成一次备份和升级。

**环境**：统一实验环境，有默认 StorageClass，Traefik 入口 IP `192.168.2.210`。清单在 [`labs/delivery/moontvplus/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/moontvplus)。

**步骤 1 · 改密码**

```yaml [labs/delivery/moontvplus/03-moontvplus.yaml（节选）]
stringData:
  USERNAME: admin
  PASSWORD: ChangeMe-moontv
  CRON_PASSWORD: ChangeMe-moontv-cron
```

**步骤 2 · 部署**

```bash
kubectl apply -k labs/delivery/moontvplus
kubectl -n moontv rollout status statefulset/kvrocks --timeout=180s
kubectl -n moontv rollout status deploy/moontvplus --timeout=300s
kubectl -n moontv get pod,pvc,svc,ingress
```

```console
NAME                              READY   STATUS    RESTARTS   AGE
pod/kvrocks-0                     1/1     Running   0          1m
pod/moontvplus-6d9f8c7b5d-8kq2x   1/1     Running   0          1m

NAME                                   STATUS   VOLUME          CAPACITY   ACCESS MODES
persistentvolumeclaim/data-kvrocks-0   Bound    pvc-3f1c...     2Gi        RWO

NAME                 TYPE        CLUSTER-IP     PORT(S)
service/kvrocks      ClusterIP   10.96.80.21    6666/TCP
service/moontvplus   ClusterIP   10.96.80.22    3000/TCP
```

**步骤 3 · 访问**

```bash
echo "192.168.2.210 tv.home.arpa" | sudo tee -a /etc/hosts
curl -s -o /dev/null -w '%{http_code}\n' http://tv.home.arpa/login
```

```console
200
```

浏览器打开 `http://tv.home.arpa`，用 Secret 里的站长账号登录。

**步骤 4 · 导入配置文件**

进入「管理后台 → 配置文件」，粘贴下面的结构，把 `api` 换成你自己的资源站地址后保存：

```json
{
  "cache_time": 7200,
  "api_site": {
    "example": {
      "api": "https://example.invalid/api.php/provide/vod",
      "name": "示例资源"
    }
  },
  "custom_category": [
    { "name": "华语", "type": "movie", "query": "华语" }
  ]
}
```

`api_site` 的键只能用小写字母和数字；`custom_category` 用 `type + query` 在导航里加分类，`type` 支持 `movie` 与 `tv`。

**步骤 5 · 确认数据在 Kvrocks 里**

```bash
kubectl -n moontv exec kvrocks-0 -- redis-cli -p 6666 dbsize
```

```console
(integer) 3
```

数字大于 0 就说明账号与配置已经写进 Kvrocks。数字会随使用增长，不必和示例一致。

**步骤 6 · 破坏：删掉两个 Pod**

```bash
kubectl -n moontv delete pod -l app=moontvplus
kubectl -n moontv delete pod kvrocks-0
kubectl -n moontv rollout status statefulset/kvrocks
kubectl -n moontv rollout status deploy/moontvplus
```

重新登录，配置文件和收藏都还在：`kvrocks-0` 重建后挂回同一个 PVC `data-kvrocks-0`，应用本身没有状态。

**步骤 7 · 备份**

```bash
kubectl -n moontv exec kvrocks-0 -- redis-cli -p 6666 bgsave
kubectl -n moontv exec kvrocks-0 -- tar czf - -C /var/lib/kvrocks/db . > kvrocks-$(date +%F).tar.gz
ls -lh kvrocks-*.tar.gz
```

恢复时先把 `moontvplus` 缩到 0，再把归档解回 `kvrocks-0` 的数据目录，重启 Kvrocks 后扩回 1。

**步骤 8 · 升级**

```bash
# 把 v227.2.0 换成目标版本；版本号见上游仓库的 VERSION.txt，镜像 tag 带 v 前缀
kubectl -n moontv set image deploy/moontvplus moontvplus=ghcr.io/mtvpls/moontvplus:v227.2.0
kubectl -n moontv rollout status deploy/moontvplus --timeout=300s
```

镜像 tag 与上游 `VERSION.txt` 一致。不要在生产里用 `latest`：`kubectl rollout undo` 只能回到上一个 ReplicaSet 的镜像，`latest` 回滚后拉到的仍是新镜像。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 应用日志报连接 `kvrocks:6666` 失败 | Kvrocks 未就绪或 Service 名错 | `kubectl -n moontv get endpoints kvrocks` |
| `kvrocks-0` CrashLoopBackOff，日志提示无法创建数据库 | 数据目录不可写 | 确认 initContainer 执行成功；换存储后检查目录属主 |
| 登录后搜索没有结果 | 没有配置资源站，或资源站不可达 | 检查配置文件的 `api`；在 Pod 里 `wget -qO- <api>` 测试 |
| 502 Bad Gateway | Ingress 后端或端口错 | `kubectl -n moontv describe ingress moontvplus` |
| 改了 Secret 不生效 | 环境变量只在容器启动时读取 | `kubectl -n moontv rollout restart deploy/moontvplus` |

## 清理

```bash
kubectl delete -k labs/delivery/moontvplus
```

命名空间删除会连同 PVC 一起删除，先确认备份已经拷出集群。

## 进阶挑战

1. 把 Kvrocks 换成 Postgres（`NEXT_PUBLIC_STORAGE_TYPE=postgres`），对比两种存储的备份方式。
2. 用 cert-manager 给 `tv.home.arpa` 签发证书，并把入口改成只走 HTTPS。
3. 用 Argo CD 管理这个目录，升级只改 Git 里的镜像 tag。

## 小结

- 应用无状态、存储有状态：Deployment 管应用，StatefulSet 加 PVC 管 Kvrocks。
- 账号密码放在 Secret，用 `envFrom` 注入；改 Secret 后要重启 Pod。
- 固定镜像版本，升级前先备份 Kvrocks 数据目录。

## 延伸阅读

- [MoonTV Plus](https://github.com/mtvpls/moontvplus)
- [Apache Kvrocks](https://kvrocks.apache.org/)
- [Ghost：单容器博客与内容订阅](./ghost)

## 本文清单文件

以下文件位于仓库的 [`labs/delivery/moontvplus/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/moontvplus)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/delivery/moontvplus
```

::: details 01-namespace.yaml

````yaml [01-namespace.yaml]
apiVersion: v1
kind: Namespace
metadata:
  name: moontv
````

:::

::: details 02-kvrocks.yaml

````yaml [02-kvrocks.yaml]
# Kvrocks：兼容 Redis 协议、数据落盘到 RocksDB，MoonTV Plus 用它保存用户、播放记录与配置。
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: kvrocks
  namespace: moontv
spec:
  serviceName: kvrocks
  replicas: 1
  selector:
    matchLabels:
      app: kvrocks
  template:
    metadata:
      labels:
        app: kvrocks
    spec:
      initContainers:
        # kvrocks 镜像以非 root 用户运行；上游要求数据目录可写，NFS 等不支持 fsGroup 的存储上先放开权限
        - name: fix-perm
          image: busybox:1.37
          command: ["sh", "-c", "chmod 777 /var/lib/kvrocks/db"]
          volumeMounts:
            - name: data
              mountPath: /var/lib/kvrocks/db
      containers:
        - name: kvrocks
          image: apache/kvrocks:2.17.0
          ports:
            - name: redis
              containerPort: 6666
          readinessProbe:
            tcpSocket:
              port: redis
            periodSeconds: 5
          resources:
            requests:
              cpu: 50m
              memory: 128Mi
            limits:
              memory: 512Mi
          volumeMounts:
            - name: data
              mountPath: /var/lib/kvrocks/db
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 2Gi
---
apiVersion: v1
kind: Service
metadata:
  name: kvrocks
  namespace: moontv
spec:
  selector:
    app: kvrocks
  ports:
    - name: redis
      port: 6666
      targetPort: redis
````

:::

::: details 03-moontvplus.yaml

````yaml [03-moontvplus.yaml]
# 站长账号，部署前修改
apiVersion: v1
kind: Secret
metadata:
  name: moontv-auth
  namespace: moontv
type: Opaque
stringData:
  USERNAME: admin
  PASSWORD: ChangeMe-moontv
  # 保护 /api/cron 定时任务端点
  CRON_PASSWORD: ChangeMe-moontv-cron
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: moontvplus
  namespace: moontv
spec:
  replicas: 1
  selector:
    matchLabels:
      app: moontvplus
  template:
    metadata:
      labels:
        app: moontvplus
    spec:
      containers:
        - name: moontvplus
          # 上游每次发布同时推送 vX.Y.Z 与 latest 两个 tag，这里固定版本
          image: ghcr.io/mtvpls/moontvplus:v227.2.0
          ports:
            - name: http
              containerPort: 3000
          envFrom:
            - secretRef:
                name: moontv-auth
          env:
            - name: NEXT_PUBLIC_STORAGE_TYPE
              value: kvrocks
            - name: KVROCKS_URL
              value: redis://kvrocks:6666
            - name: NEXT_PUBLIC_SITE_NAME
              value: MoonTV
          readinessProbe:
            tcpSocket:
              port: http
            initialDelaySeconds: 5
            periodSeconds: 5
          livenessProbe:
            tcpSocket:
              port: http
            initialDelaySeconds: 30
            periodSeconds: 20
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              memory: 1Gi
---
apiVersion: v1
kind: Service
metadata:
  name: moontvplus
  namespace: moontv
spec:
  selector:
    app: moontvplus
  ports:
    - name: http
      port: 3000
      targetPort: http
````

:::

::: details 04-ingress.yaml

````yaml [04-ingress.yaml]
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: moontvplus
  namespace: moontv
spec:
  ingressClassName: traefik
  rules:
    - host: tv.home.arpa
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: moontvplus
                port:
                  number: 3000
````

:::

::: details kustomization.yaml

````yaml [kustomization.yaml]
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - 01-namespace.yaml
  - 02-kvrocks.yaml
  - 03-moontvplus.yaml
  - 04-ingress.yaml
````

:::
