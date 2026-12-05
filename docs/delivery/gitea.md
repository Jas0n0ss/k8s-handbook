---
level: "L4 · 实战"
difficulty: "进阶"
duration: "55 分钟"
prereq: "StatefulSet、PVC、Service、PostgreSQL 基础"
---

# Gitea：把 Git 服务搬回集群

> GitLab 很强，但它对 Homelab 来说通常太重：一套 Omnibus 镜像动辄 4 GB 内存，升级还要看一堆后台任务。Gitea 是单二进制 + 数据库的轻量替代，内存占用小一个数量级，却保留了仓库、Issue、PR、Webhook、Packages 和 Actions。这一章把它跑成一个真正可用的 Git 服务，包含 HTTP 与 SSH 两个入口。

```mermaid
%% title: Gitea 的请求、SSH 与数据链路
flowchart TB
  browser("浏览器"):::external --> traefik("Traefik<br/>gitea.home.arpa"):::frontend
  git("git push<br/>ssh :2222"):::external --> sshsvc("gitea-ssh<br/>LoadBalancer"):::cloud
  traefik --> http("gitea-http<br/>:3000"):::backend
  sshsvc --> app("gitea<br/>Deployment"):::backend
  http --> app
  app --> pg[("PostgreSQL<br/>gitea-pg")]:::database
  app --> data[("PVC /data<br/>仓库 · LFS · 配置")]:::database
```

> 图：HTTP 走 Traefik，SSH 走独立的 LoadBalancer；仓库文件与配置在 `/data`，元数据在 PostgreSQL。

## 你将学到

- 为什么 Gitea 用 Deployment + RWO PVC，而数据库用 StatefulSet
- 用 `GITEA__section__KEY` 环境变量生成 `app.ini`，避免手工改配置
- 把 HTTP 和 SSH 拆成两个 Service：一个走 Ingress，一个走 MetalLB
- 完成首次安装、关闭公开注册、创建仓库并用 SSH 推送
- 用 `pg_dump` + `gitea dump --skip-db` 备份数据库与仓库，并设计升级回滚顺序

## 为什么需要它

自建 Git 是 Homelab 里少数「用了就回不去」的服务：

- **代码和 CI 都在自己手里**：Webhook 可以直接打到集群内的 Jenkins、Argo CD 或 n8n，不用把内网地址暴露给 SaaS。
- **仓库是 GitOps 的事实源**：本手册的 Argo CD 实验、Kyverno 策略、Homelab values，都可以放在自己的 Gitea 里。
- **资源友好**：Gitea 空载约 100–200 MB 内存，一台 4 GB 的小主机就能同时跑它和 PostgreSQL。

和 GitLab 的取舍：

| 维度 | Gitea | GitLab |
| --- | --- | --- |
| 资源 | 单进程 + 数据库 | 多进程，起步 4 GB+ |
| CI | Gitea Actions（兼容 GitHub Actions 语法） | GitLab CI，功能更完整 |
| 升级 | 换镜像，自动迁移 | 需要按版本路径升级，后台迁移耗时长 |
| 适合 | Homelab、小团队、轻量 GitOps | 企业级 DevSecOps 平台 |

## 核心概念

### 三个数据位置

| 位置 | 内容 | 丢失后果 |
| --- | --- | --- |
| PostgreSQL | 用户、仓库元数据、Issue、PR、Webhook | 仓库目录还在，但页面全空 |
| `/data/git/repositories` | Git 裸仓库、LFS 对象 | 代码没了，元数据成孤儿 |
| `/data/gitea/conf/app.ini` | 实例配置、密钥、SMTP、OAuth | 实例身份变化，登录态与集成失效 |

所以备份必须同时覆盖数据库和 `/data`；只备份 PVC 或只 `pg_dump` 都不完整。

### 配置从环境变量来

Gitea 支持 `GITEA__<section>__<key>` 形式的环境变量，容器启动时由 `environment-to-ini` 写入 `app.ini`。例如：

```text
GITEA__database__HOST=gitea-pg:5432
GITEA__server__ROOT_URL=http://gitea.home.arpa/
GITEA__service__DISABLE_REGISTRATION=true
```

这比把 `app.ini` 塞进 ConfigMap 更好维护：升级镜像时不会覆盖配置，敏感值还能从 Secret 注入。

### 为什么应用用 Deployment

数据库需要稳定的 Pod 名和独立的 PVC，所以用 StatefulSet；Gitea 本身是无状态的，仓库数据在共享 PVC 上，用 Deployment 就够。副本数只能为 1，因为 `/data` 是 RWO，而且多个 Gitea 实例同时写同一个仓库目录没有意义。

滚动策略用 `Recreate`：RWO 卷在跨节点滚动时会出现 `Multi-Attach error`，先停后起更稳。升级会有几十秒不可用，对 Homelab 可以接受。

### SSH 端口怎么映射

官方镜像里 OpenSSH 监听容器内的 `22`，Gitea 对外公布的 SSH 端口由 `GITEA__server__SSH_PORT` 决定。宿主机的 22 通常被占用，所以：

- 容器内仍是 `22`；
- Service `gitea-ssh` 对外暴露 `2222`，`targetPort: 22`；
- 克隆地址变成 `ssh://git@git.home.arpa:2222/owner/repo.git`。

`SSH_DOMAIN` 填 `git.home.arpa`，并给这个域名单独一个 MetalLB IP（`192.168.2.243`）；HTTP 域名继续指向 Traefik。

## 动手实验

### 实验：部署 Gitea，完成安装、推送、破坏与备份

**目标**：`gitea.home.arpa` 能打开并完成安装；`git.home.arpa:2222` 能 SSH 认证；删掉 Pod 后仓库还在；`pg_dump` 与 `gitea dump --skip-db` 能产出可恢复的备份。

**环境**：统一实验环境，Traefik（`192.168.2.210`）与 MetalLB 地址池（`192.168.2.210-250`）。清单在 [`labs/delivery/gitea/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/gitea)。

**步骤 1 · 改数据库密码**

```yaml [labs/delivery/gitea/02-db.yaml（节选）]
stringData:
  POSTGRES_PASSWORD: "ChangeMe-gitea-db"
```

同时把 `03-gitea.yaml` 里的域名改成你的域名；本文用 `gitea.home.arpa` 和 `git.home.arpa`。

**步骤 2 · 部署**

```bash
kubectl apply -k labs/delivery/gitea
kubectl -n gitea rollout status statefulset/gitea-pg --timeout=180s
kubectl -n gitea rollout status deploy/gitea --timeout=300s
kubectl -n gitea get pod,pvc,svc,ingress
```

```console
NAME                        READY   STATUS    RESTARTS   AGE
pod/gitea-6c9f7b8d5d-x2k9p  1/1     Running   0          2m
pod/gitea-pg-0              1/1     Running   0          2m

NAME                 TYPE           CLUSTER-IP     EXTERNAL-IP     PORT(S)
service/gitea-http   ClusterIP      10.96.12.34    <none>          3000/TCP
service/gitea-ssh    LoadBalancer   10.96.56.78    192.168.2.243   2222:31222/TCP

NAME                                     STATUS   VOLUME                                     CAPACITY
persistentvolumeclaim/data-gitea-pg-0    Bound    pvc-...                                    10Gi
persistentvolumeclaim/gitea-data         Bound    pvc-...                                    10Gi
```

**步骤 3 · 配置域名**

```bash
echo "192.168.2.210 gitea.home.arpa" | sudo tee -a /etc/hosts
echo "192.168.2.243 git.home.arpa"   | sudo tee -a /etc/hosts
curl -sI http://gitea.home.arpa/ | head -3
```

```console
HTTP/1.1 200 OK
Content-Type: text/html; charset=utf-8
```

第一次打开会进入安装页（`/install`）。数据库类型选 PostgreSQL，主机填 `gitea-pg:5432`，用户 `gitea`，密码是 Secret 里的值；这些字段已经由环境变量预填。展开「管理员账号设置」，创建管理员，然后点「立即安装」。

安装完成后 Gitea 会把 `INSTALL_LOCK=true` 写进 `/data/gitea/conf/app.ini`，之后重启不会再进安装页。

**步骤 4 · 关闭注册并创建仓库**

`DISABLE_REGISTRATION=true` 已经通过环境变量生效，普通用户不能自助注册；管理员可以在「站点管理 → 用户账号」里建人。

在页面上新建一个仓库 `demo`，然后在本机推送：

```bash
git clone http://gitea.home.arpa/gitea/demo.git
cd demo
echo "# demo" > README.md
git add README.md && git commit -m "init"
git push
```

HTTP 推送会要求输入用户名和密码（或访问令牌）。生产环境建议关掉 HTTP 基本认证，统一用 SSH 或 Token。

**步骤 5 · 验证 SSH**

把本机的公钥加到 Gitea 的「SSH / GPG 密钥」，然后：

```bash
ssh-keyscan -p 2222 git.home.arpa >> ~/.ssh/known_hosts
ssh -T -p 2222 git@git.home.arpa
```

```console
Hi there, gitea! You've successfully authenticated, but Gitea does not provide shell access.
```

能返回这句话，说明 SSH 入口、`authorized_keys` 和 Gitea 的 SSH 认证链路都通了。再把 remote 换成 SSH 推一次：

```bash
git remote set-url origin ssh://git@git.home.arpa:2222/gitea/demo.git
git push
```

**步骤 6 · 破坏：删掉 Gitea Pod**

```bash
kubectl -n gitea delete pod -l app=gitea
kubectl -n gitea rollout status deploy/gitea --timeout=300s
kubectl -n gitea exec deploy/gitea -- ls /data/git/repositories
```

Pod 重建后仓库还在，因为 `/data` 挂在 `gitea-data` 上；数据库也没有被重建。开一个页面刷新，仓库和提交记录都还在。

再删一次数据库 Pod，验证 StatefulSet 复用同一个 PVC：

```bash
kubectl -n gitea delete pod gitea-pg-0
kubectl -n gitea rollout status statefulset/gitea-pg
```

**步骤 7 · 用 pg_dump + gitea dump 备份**

```bash
kubectl -n gitea exec gitea-pg-0 -- \
  pg_dump -U gitea gitea | gzip > gitea-db-$(date +%F).sql.gz

kubectl -n gitea exec deploy/gitea -- \
  gitea dump --config /data/gitea/conf/app.ini --skip-db \
  --file /data/gitea-files.zip --tempdir /tmp

POD=$(kubectl -n gitea get pod -l app=gitea -o jsonpath='{.items[0].metadata.name}')
kubectl -n gitea cp "$POD:/data/gitea-files.zip" ./gitea-files.zip
ls -lh gitea-db-*.sql.gz gitea-files.zip
```

Gitea 官方镜像里没有 `pg_dump`，所以数据库用 PostgreSQL 自己的客户端导出，仓库、配置和附件再用 `gitea dump --skip-db` 打包。恢复顺序是：先停 Gitea，恢复 PostgreSQL，再把 zip 里的仓库与配置解回 `/data`，最后启动；不要只解压 `/data` 而忘了数据库。

**步骤 8 · 升级**

升级前先备份，然后只改镜像版本（下面以当前最新版为例，实际升级时换成目标版本）：

```bash
kubectl -n gitea set image deploy/gitea gitea=gitea/gitea:28.4.0
kubectl -n gitea rollout status deploy/gitea --timeout=300s
```

Gitea 启动时会自动执行数据库迁移。跨大版本升级前看 [Gitea release notes](https://github.com/go-gitea/gitea/releases)，并确认没有跳过必读的 breaking change；回滚需要同时回滚镜像和数据库备份。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 安装页数据库连接失败 | `gitea-pg` 未就绪或密码不一致 | `kubectl -n gitea logs gitea-pg-0`，核对 Secret |
| 打开域名 502 | Ingress 后端 Service/端口不对 | `kubectl -n gitea get endpoints gitea-http` |
| SSH `Permission denied` | 公钥未加到账号，或 `SSH_DOMAIN` 不对 | 看 Gitea 用户 SSH 密钥页；`ssh -v -p 2222` |
| 克隆地址端口是 22 | `SSH_PORT` 没生效 | 检查 `GITEA__server__SSH_PORT`，重启 Deployment |
| 推送大文件失败 | 请求体限制或 LFS 未启用 | 调大 Ingress body 限制，启用 LFS |
| 重启后又进安装页 | `/data` 没持久化或 `INSTALL_LOCK` 丢失 | 检查 PVC 挂载与 `app.ini` |
| 注册按钮还在 | `DISABLE_REGISTRATION` 拼错 | 进「站点管理 → 配置」确认 |

## 清理

```bash
kubectl delete -k labs/delivery/gitea
```

这会删除命名空间及其中的 PVC。确认 `gitea-dump.zip` 已经拷出集群再执行。

## 进阶挑战

1. 部署 `gitea/act_runner`，让 Gitea Actions 跑一个 Go 或 Node 的 CI 任务。
2. 把 Gitea 的 PostgreSQL 换成外部数据库，验证 `pg_dump` + `gitea dump --skip-db` 仍能恢复。
3. 用 Authentik 给 Gitea 配 OIDC 登录，关闭本地密码登录。
4. 把仓库镜像到 GitHub，做一份异地备份。

## 小结

- Gitea 的「轻」来自单进程 + 外部数据库，代价是要自己管 PostgreSQL 和 `/data`。
- HTTP 与 SSH 是两条独立入口：前者走 Ingress，后者走 LoadBalancer + 端口映射。
- 配置用 `GITEA__section__KEY` 注入，升级只换镜像；备份用 `pg_dump` + `gitea dump --skip-db`，同时覆盖数据库与仓库。
- 单副本 + RWO 卷 + `Recreate` 是 Homelab 最稳的组合，不要为了「高可用」强行多副本。

## 延伸阅读

- [Gitea 官方文档](https://docs.gitea.com/)
- [Gitea Actions](https://docs.gitea.com/usage/actions/overview)
- [WordPress 综合实战](wordpress)
- [用 GitOps 管住它们](../homelab/gitops)
- [MetalLB](../platform/metallb)
