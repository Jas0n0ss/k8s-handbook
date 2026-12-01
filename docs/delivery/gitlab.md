---
level: "L4 · 实战"
difficulty: "进阶"
duration: "60 分钟"
prereq: "工作负载、Service 与 Ingress、存储与持久化"
---

# GitLab 平台部署

> GitLab 不只是一个 Git 仓库，它把代码托管、合并请求、CI 流水线和制品仓库塞进了一套应用。本章用官方 Omnibus 镜像在集群里跑一个单实例 GitLab，接上 Traefik 和 MetalLB，再装一个 Kubernetes executor 的 Runner 跑通流水线，最后做一次备份和恢复演练。

## 你将学到

- GitLab 的 webservice、sidekiq、gitaly、postgresql、redis、runner 各自负责什么，Omnibus 和官方 Chart 怎么取舍
- 哪些目录必须持久化，`gitlab-secrets.json` 为什么比数据库还要紧
- 用 StatefulSet + Traefik Ingress + MetalLB 暴露 Web 与 SSH
- 注册 Kubernetes executor 的 Runner，跑通一条 `.gitlab-ci.yml`
- 备份、拷出与恢复演练

## 为什么需要它

自建 GitLab 的动机通常不是「省钱」，而是代码不能出内网、CI Runner 要跑在自有硬件上、审计日志要自己留。一旦这个平台承载了团队每天的 push 和 merge，它就从「一个 Web 应用」变成了有状态的基础设施：**仓库数据丢了，代码就没了；数据库丢了，issue 和 MR 历史就没了。**

| 组件 | 职责 | 官方 Chart 中的形态 | 本章 Omnibus 形态 |
| --- | --- | --- | --- |
| webservice | Rails/Puma，提供 Web UI、API、Git HTTP | 独立 Deployment，可多副本 | 同一容器内，由 runit 拉起 |
| sidekiq | 异步任务：流水线调度、邮件、清理 | 独立 Deployment | 同一容器 |
| gitaly | Git 仓库的实际存储与 RPC 服务 | StatefulSet + 独立 PVC | 同一容器，数据在 `/var/opt/gitlab/git-data` |
| postgresql | 用户、项目、issue、MR 等元数据 | 建议外置 | 同一容器，`/var/opt/gitlab/postgresql` |
| redis | 缓存、Sidekiq 队列 | 建议外置 | 同一容器 |
| gitlab-runner | 执行 CI Job | 独立 chart | 独立 chart `gitlab/gitlab-runner` |

## 核心概念

### Omnibus 还是官方 Chart

GitLab 官方给 Kubernetes 的正式答案是 `gitlab/gitlab` Helm Chart（或 GitLab Operator）。它把十几个组件拆成独立工作负载，能水平扩展、能滚动升级，代价是复杂：默认要外置对象存储、证书、PostgreSQL，光 values 文件就有几千行，单机实验资源也吃不消。

Omnibus 镜像 `gitlab/gitlab-ce` 是把所有组件塞进一个容器的「发行版」，和在虚拟机里 `apt install gitlab-ce` 完全一样，只是换成了容器。本章选它的理由：一个 StatefulSet 就能跑起来，配置方式和虚拟机部署通用，适合学习和几十人的小团队。它的天花板也很清楚——单 Pod、不能多副本、升级必须停机。

::: tip 曾经流行的 sameersbn/gitlab
旧教程常用 `sameersbn/gitlab` 加独立的 PostgreSQL、Redis 三件套，靠一堆环境变量配置。这个镜像是社区维护、版本滞后，新部署不要再用。
:::

### 哪些数据必须持久化

Omnibus 有三个目录：

| 路径 | 内容 | 本章处理 |
| --- | --- | --- |
| `/etc/gitlab` | `gitlab.rb`、**`gitlab-secrets.json`**、SSH host key | PVC `config`，1Gi |
| `/var/opt/gitlab` | 仓库、PostgreSQL、Redis、上传文件、备份 | PVC `data`，20Gi |
| `/var/log/gitlab` | 日志 | emptyDir（日志交给 Loki 收集） |

`gitlab-secrets.json` 存着加密数据库敏感字段（CI 变量、2FA、Runner token）的密钥。**`gitlab-backup create` 不会把它打进备份包**，丢了它，就算数据库备份完整，恢复出来的 CI 变量和 2FA 也全部解不开。所以备份永远是「备份包 + gitlab-secrets.json + gitlab.rb」三件套。

```mermaid
%% title: GitLab Omnibus on Kubernetes
flowchart LR
  subgraph L_entry["入口"]
    u("<b>浏览器 / git</b>"):::external
    ing("<b>Traefik<br/>Ingress</b><br/>gitlab.home.arpa"):::frontend
    ssh("<b>gitlab-ssh</b><br/>192.168.2.211:22"):::messagebus
  end
  subgraph L_app["GitLab"]
    g("<b>gitlab-0</b><br/>Omnibus<br/>StatefulSet"):::backend
    r("<b>gitlab-runner</b><br/>K8s executor"):::cloud
  end
  subgraph L_data["持久化"]
    cfg[("<b>PVC config</b><br/>/etc/gitlab")]:::database
    dat[("<b>PVC data</b><br/>/var/opt/gitlab")]:::database
    job("<b>Job Pod</b><br/>每个 Job 一个"):::frontend
  end
  u -- "HTTP" --> ing
  ing --> g
  u -- "SSH" --> ssh
  ssh --> g
  g -.-> cfg
  g -.-> dat
  r -- "轮询任务" --> g
  r -- "创建" --> job
```

> 图：Web 请求经 Traefik 进入 gitlab Pod，SSH 走 MetalLB 单独分配的地址；状态全部落在两个 PVC 上。

### 配置是怎么注入的

Omnibus 读 `/etc/gitlab/gitlab.rb`，但容器启动时还会把环境变量 `GITLAB_OMNIBUS_CONFIG` 的内容当作 Ruby 代码追加执行。本章把这段配置放进 ConfigMap，改配置只需改 ConfigMap 再重启 Pod，不必进容器编辑文件。

关键几行：

- `external_url`：决定页面上的链接和 HTTP 克隆地址。写 `http://` 时容器内 nginx 只听 80，TLS 交给 Traefik。
- `gitlab_ssh_host` 与 `gitlab_shell_ssh_port`：决定页面上显示的 SSH 克隆地址。
- `monitoring_whitelist`：`/-/readiness` 和 `/-/liveness` 默认只允许 127.0.0.1 访问，kubelet 探针从节点 IP 发起，不放行就会一直 404。
- `GITLAB_ROOT_PASSWORD`（环境变量）：首次初始化时的 root 密码，只生效一次。

### 资源评估

| 规模 | CPU | 内存 | 存储 | 说明 |
| --- | --- | --- | --- | --- |
| 实验 / 10 人 | 2 核 | 4–6 Gi | 20 Gi | 本章配置，关掉内置 Prometheus |
| 百人以内 | 4 核 | 8–16 Gi | 50 Gi+ | puma worker 按核数，sidekiq 并发 20 |

内存低于 4Gi 时，首次 reconfigure 会被 OOMKill，表现为 Pod 反复重启、日志停在 `Running handlers`。

### 生产化建议

单实例 Omnibus 离生产差四件事：备份落到集群外的对象存储并定期演练恢复、PostgreSQL 外置（或换官方 Chart）、TLS（cert-manager 签证书挂到 Traefik）、Runner 隔离（Job 跑在独立 namespace 甚至独立节点池）。团队变大、需要零停机升级时，再迁到官方 Chart。

## 动手实验

### 实验：部署 GitLab，跑通 CI，再做一次备份恢复

**目标**：能登录、能用 HTTP 和 SSH 推代码、Runner 能跑流水线、删掉 Pod 数据不丢、备份能拷出并恢复。

**环境**：统一实验环境（见[实验环境](/start/environment)），需要默认 StorageClass、Traefik（入口 192.168.2.210）、MetalLB（地址池含 192.168.2.211）。至少一个 worker 有 4Gi 空闲内存。

清单在仓库 [`labs/delivery/gitlab/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/gitlab)。

**步骤 1 · 检查前置条件**

```bash
kubectl get storageclass
kubectl get ingressclass
kubectl -n metallb-system get ipaddresspool
kubectl top nodes
```

```console
NAME                   PROVISIONER          RECLAIMPOLICY   VOLUMEBINDINGMODE      ...
local-path (default)   rancher.io/local-path   Delete       WaitForFirstConsumer   ...
NAME      CONTROLLER                      PARAMETERS   AGE
traefik   traefik.io/ingress-controller   <none>       3d
```

必须有一个 `(default)` StorageClass 和名为 `traefik` 的 IngressClass。

**步骤 2 · 准备密码与配置**

```yaml [labs/delivery/gitlab/01-secret.yaml]
apiVersion: v1
kind: Secret
metadata:
  name: gitlab-root
  namespace: gitlab
type: Opaque
stringData:
  password: "ChangeMe-GitLab-2026"
```

把 `ChangeMe-GitLab-2026` 换成你自己的密码。GitLab 会拒绝常见弱口令，被拒时它会生成随机密码写进 `/etc/gitlab/initial_root_password`。

```yaml [labs/delivery/gitlab/02-config.yaml]
apiVersion: v1
kind: ConfigMap
metadata:
  name: gitlab-omnibus
  namespace: gitlab
data:
  gitlab.rb: |
    external_url 'http://gitlab.home.arpa'
    gitlab_rails['gitlab_ssh_host'] = 'gitlab-ssh.home.arpa'
    gitlab_rails['gitlab_shell_ssh_port'] = 22
    nginx['listen_port'] = 80
    nginx['listen_https'] = false
    prometheus_monitoring['enable'] = false
    puma['worker_processes'] = 2
    sidekiq['concurrency'] = 10
    gitlab_rails['monitoring_whitelist'] = ['127.0.0.0/8', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16']
    gitlab_rails['backup_keep_time'] = 604800
```

**步骤 3 · 部署 GitLab**

主清单的要点：StatefulSet 用 `volumeClaimTemplates` 生成 `config` 和 `data` 两个 PVC；`startupProbe` 给首次初始化留 20 分钟；SSH 用独立的 LoadBalancer Service 固定到 192.168.2.211。

```yaml [labs/delivery/gitlab/03-gitlab.yaml（节选）]
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: gitlab
  namespace: gitlab
spec:
  serviceName: gitlab
  replicas: 1
  selector:
    matchLabels:
      app: gitlab
  template:
    metadata:
      labels:
        app: gitlab
    spec:
      terminationGracePeriodSeconds: 120
      containers:
        - name: gitlab
          image: gitlab/gitlab-ce:19.5.9-ce.0
          env:
            - name: GITLAB_OMNIBUS_CONFIG
              valueFrom:
                configMapKeyRef:
                  name: gitlab-omnibus
                  key: gitlab.rb
            - name: GITLAB_ROOT_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: gitlab-root
                  key: password
          ports:
            - name: http
              containerPort: 80
            - name: ssh
              containerPort: 22
          resources:
            requests:
              cpu: "1"
              memory: 4Gi
            limits:
              memory: 8Gi
          startupProbe:
            httpGet:
              path: /-/liveness
              port: http
            periodSeconds: 10
            failureThreshold: 120
          readinessProbe:
            httpGet:
              path: /-/readiness
              port: http
            periodSeconds: 10
          volumeMounts:
            - name: config
              mountPath: /etc/gitlab
            - name: data
              mountPath: /var/opt/gitlab
            - name: logs
              mountPath: /var/log/gitlab
            - name: shm
              mountPath: /dev/shm
      volumes:
        - name: logs
          emptyDir: {}
        - name: shm
          emptyDir:
            medium: Memory
            sizeLimit: 256Mi
  volumeClaimTemplates:
    - metadata:
        name: config
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 1Gi
    - metadata:
        name: data
      spec:
        accessModes: ["ReadWriteOnce"]
        resources:
          requests:
            storage: 20Gi
---
apiVersion: v1
kind: Service
metadata:
  name: gitlab-ssh
  namespace: gitlab
  annotations:
    metallb.io/loadBalancerIPs: 192.168.2.211
spec:
  type: LoadBalancer
  selector:
    app: gitlab
  ports:
    - name: ssh
      port: 22
      targetPort: ssh
```

目录里的 `kustomization.yaml` 汇总了四个清单：

```bash
cd labs/delivery/gitlab
kubectl apply -k .
kubectl -n gitlab get pvc,pod,svc,ingress
```

```console
NAME                                  STATUS   VOLUME        CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/config-gitlab-0   Bound    pvc-1c2a...   1Gi        RWO            local-path
persistentvolumeclaim/data-gitlab-0     Bound    pvc-7f3e...   20Gi       RWO            local-path

NAME           READY   STATUS    RESTARTS   AGE
pod/gitlab-0   0/1     Running   0          40s

NAME                 TYPE           CLUSTER-IP      EXTERNAL-IP     PORT(S)
service/gitlab       ClusterIP      10.96.143.20    <none>          80/TCP
service/gitlab-ssh   LoadBalancer   10.96.201.7     192.168.2.211   22:31822/TCP

NAME                               CLASS     HOSTS              ADDRESS         PORTS
ingress.networking.k8s.io/gitlab   traefik   gitlab.home.arpa   192.168.2.210   80
```

**步骤 4 · 等待首次初始化**

```bash
kubectl -n gitlab logs -f gitlab-0 | grep -E "Chef Infra Client finished|gitlab Reconfigured"
kubectl -n gitlab rollout status statefulset/gitlab --timeout=20m
```

首次启动要跑一遍 Chef reconfigure、初始化 PostgreSQL、执行数据库迁移，通常 5–10 分钟。看到 `gitlab Reconfigured!` 后再过一两分钟 Pod 变为 `1/1`。在容器里看各组件状态：

```bash
kubectl -n gitlab exec gitlab-0 -- gitlab-ctl status
```

```console
run: gitaly: (pid 512) 312s; run: log: (pid 498) 315s
run: gitlab-workhorse: (pid 801) 290s; run: log: (pid 790) 292s
run: nginx: (pid 830) 288s; run: log: (pid 822) 289s
run: postgresql: (pid 540) 309s; run: log: (pid 535) 310s
run: puma: (pid 760) 295s; run: log: (pid 742) 297s
run: redis: (pid 470) 320s; run: log: (pid 462) 321s
run: sidekiq: (pid 775) 293s; run: log: (pid 768) 294s
...
```

**步骤 5 · 配置解析并登录**

在你的工作机上把两个域名指向入口（有内网 DNS 的话加两条 A 记录）：

```bash
echo "192.168.2.210 gitlab.home.arpa" | sudo tee -a /etc/hosts
echo "192.168.2.211 gitlab-ssh.home.arpa" | sudo tee -a /etc/hosts
curl -sI http://gitlab.home.arpa | head -3
```

```console
HTTP/1.1 302 Found
Location: http://gitlab.home.arpa/users/sign_in
```

浏览器打开 `http://gitlab.home.arpa`，用 `root` 和 Secret 里的密码登录。如果密码不对，看看是不是被拒后生成了随机密码：

```bash
kubectl -n gitlab exec gitlab-0 -- cat /etc/gitlab/initial_root_password
```

**步骤 6 · 建项目，用 HTTP 和 SSH 各推一次**

在页面上 New project → Create blank project，名称 `demo`，可见性 Private，取消勾选「Initialize repository with a README」。然后：

```bash
mkdir demo && cd demo
git init -b main
echo "# demo" > README.md
git add . && git commit -m "init"
git remote add origin http://gitlab.home.arpa/root/demo.git
git push -u origin main      # 用户名 root，密码同上
```

SSH 方式：先在 User Settings → SSH Keys 粘贴 `~/.ssh/id_ed25519.pub`，再：

```bash
ssh -T git@gitlab-ssh.home.arpa
```

```console
Welcome to GitLab, @root!
```

```bash
git remote set-url origin git@gitlab-ssh.home.arpa:root/demo.git
git commit --allow-empty -m "push via ssh" && git push
```

**步骤 7 · 安装 Runner**

GitLab 16 起改用「先在 UI 创建 Runner、拿到 `glrt-` 开头的认证 token」的流程，旧的 registration token 已废弃。

页面上 Admin → CI/CD → Runners → New instance runner，勾选「Run untagged jobs」，点 Create runner，复制 token。

```bash
kubectl -n gitlab create secret generic gitlab-runner-token \
  --from-literal=runner-token='glrt-xxxxxxxxxxxxxxxxxxxx' \
  --from-literal=runner-registration-token=''
```

```yaml [labs/delivery/gitlab/runner-values.yaml]
gitlabUrl: http://gitlab.gitlab.svc.cluster.local/
concurrent: 4
rbac:
  create: true
serviceAccount:
  create: true
runners:
  secret: gitlab-runner-token
  config: |
    [[runners]]
      clone_url = "http://gitlab.gitlab.svc.cluster.local"
      [runners.kubernetes]
        namespace = "{{ .Release.Namespace }}"
        image = "alpine:3.22"
        cpu_request = "100m"
        memory_request = "128Mi"
```

`gitlabUrl` 和 `clone_url` 都用集群内的 Service 地址：Runner Pod 和 Job Pod 里解析不到 `gitlab.home.arpa`，不这样改，Job 会卡在 `git clone`。

```bash
helm repo add gitlab https://charts.gitlab.io
helm repo update
helm install gitlab-runner gitlab/gitlab-runner --version 0.95.1 \
  -n gitlab -f runner-values.yaml
kubectl -n gitlab logs deploy/gitlab-runner | grep -i "runner"
```

```console
Runner registered successfully. Feel free to start it, but if it's running already the config should be automatically reloaded!
Configuration loaded                                builds=0 max_builds=4
```

回到 Admin → Runners，状态应为绿色 Online。

**步骤 8 · 跑一条流水线**

```yaml [labs/delivery/gitlab/gitlab-ci.yml]
stages:
  - build
  - test

build:
  stage: build
  script:
    - echo "building on $(hostname)"
    - mkdir -p dist && date > dist/build.txt
  artifacts:
    paths:
      - dist/

test:
  stage: test
  script:
    - test -s dist/build.txt
    - cat dist/build.txt
```

```bash
cp ../labs/delivery/gitlab/gitlab-ci.yml .gitlab-ci.yml   # 路径按你的 clone 位置调整
git add .gitlab-ci.yml && git commit -m "ci: add pipeline" && git push
kubectl -n gitlab get pods -w
```

```console
NAME                                                READY   STATUS    RESTARTS   AGE
runner-abcd1234-project-1-concurrent-0-x7k2m        0/2     Pending   0          0s
runner-abcd1234-project-1-concurrent-0-x7k2m        2/2     Running   0          4s
runner-abcd1234-project-1-concurrent-0-x7k2m        2/2     Terminating   0      9s
```

每个 Job 都是一个临时 Pod（`build` 容器跑脚本，`helper` 容器负责 clone 和上传制品），跑完即删。页面上 Build → Pipelines 能看到两个 Job 都是 passed，`test` 的日志里打印出 `build` 阶段写入的时间。

**步骤 9 · 验证持久化：删 Pod**

```bash
kubectl -n gitlab delete pod gitlab-0
kubectl -n gitlab rollout status statefulset/gitlab --timeout=15m
git -C demo pull
```

非首次启动不再初始化数据库，大约两三分钟就绪。项目、流水线记录、SSH key 都还在。

**步骤 10 · 备份并拷出三件套**

```bash
kubectl -n gitlab exec gitlab-0 -- gitlab-backup create STRATEGY=copy
kubectl -n gitlab exec gitlab-0 -- ls -lh /var/opt/gitlab/backups
```

```console
-rw------- 1 git git 1.2M Dec  1 10:21 1764584460_2026_12_01_19.5.9_gitlab_backup.tar
```

备份包和源数据在同一个 PVC 里，必须拷到集群外：

```bash
BK=$(kubectl -n gitlab exec gitlab-0 -- sh -c 'ls -t /var/opt/gitlab/backups | head -1')
mkdir -p gitlab-backup
kubectl -n gitlab cp gitlab-0:/var/opt/gitlab/backups/$BK gitlab-backup/$BK
kubectl -n gitlab cp gitlab-0:/etc/gitlab/gitlab-secrets.json gitlab-backup/gitlab-secrets.json
kubectl -n gitlab cp gitlab-0:/etc/gitlab/gitlab.rb gitlab-backup/gitlab.rb
ls -lh gitlab-backup
```

**步骤 11 · 恢复演练**

模拟「误删项目」：页面上删掉 `demo`（Settings → General → Advanced → Delete project，管理员可立即删除）。然后从备份恢复：

```bash
# 1. 停掉写数据库的进程，PostgreSQL 保持运行
kubectl -n gitlab exec gitlab-0 -- gitlab-ctl stop puma
kubectl -n gitlab exec gitlab-0 -- gitlab-ctl stop sidekiq

# 2. 恢复，BACKUP 参数是文件名去掉 _gitlab_backup.tar
NAME=${BK%_gitlab_backup.tar}
kubectl -n gitlab exec gitlab-0 -- gitlab-backup restore BACKUP=$NAME force=yes

# 3. 重启并自检
kubectl -n gitlab exec gitlab-0 -- gitlab-ctl restart
kubectl -n gitlab exec gitlab-0 -- gitlab-rake gitlab:check SANITIZE=true
```

`gitlab:check` 末尾没有红色的 `no` 即可，刷新页面 `demo` 项目和流水线历史都回来了。

如果是整卷丢失的灾难恢复：重新部署后，先把 `gitlab-secrets.json` 拷回 `/etc/gitlab/`、执行 `gitlab-ctl reconfigure`，再把备份包拷进 `/var/opt/gitlab/backups/`（属主 `git`），然后按上面的步骤恢复。注意恢复要求 **GitLab 版本与备份时完全一致**，镜像 tag 不要用 `latest`。

**步骤 12 · 故障演练：内存不够会怎样**

```bash
kubectl -n gitlab patch statefulset gitlab --type=json \
  -p='[{"op":"replace","path":"/spec/template/spec/containers/0/resources/limits/memory","value":"1536Mi"}]'
kubectl -n gitlab get pod gitlab-0 -w
kubectl -n gitlab describe pod gitlab-0 | grep -A3 "Last State"
```

```console
    Last State:     Terminated
      Reason:       OOMKilled
      Exit Code:    137
```

看到 `OOMKilled` 后改回 8Gi：

```bash
kubectl -n gitlab patch statefulset gitlab --type=json \
  -p='[{"op":"replace","path":"/spec/template/spec/containers/0/resources/limits/memory","value":"8Gi"}]'
```

**步骤 13 · 清理**

```bash
helm -n gitlab uninstall gitlab-runner
kubectl delete -k labs/delivery/gitlab
kubectl -n gitlab delete pvc --all     # StatefulSet 的 PVC 不会随删除自动回收
kubectl delete namespace gitlab
```

### 验证清单

- [ ] `gitlab-0` 为 `1/1 Running`，`config-gitlab-0`、`data-gitlab-0` 两个 PVC 为 `Bound`
- [ ] `gitlab-ssh` 拿到 `192.168.2.211`，`ssh -T git@gitlab-ssh.home.arpa` 返回 Welcome
- [ ] HTTP 与 SSH 两种方式都能 push
- [ ] Admin → Runners 中 Runner 为 Online，`demo` 的流水线两个 Job 均为 passed
- [ ] 删除 `gitlab-0` 后项目仍在
- [ ] 本地 `gitlab-backup/` 下有备份 tar、`gitlab-secrets.json`、`gitlab.rb`，恢复后被删项目回来

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| Pod 反复重启，日志停在 reconfigure | 内存不足被 OOMKill；startupProbe 时间不够 | `describe pod` 看 `Last State`；内存 limit 至少 4Gi |
| Pod 一直 `0/1`，探针 404 | `monitoring_whitelist` 没包含节点网段 | 把 Pod 和节点网段加进白名单，重启 Pod |
| 页面链接跳到 `http://gitlab-0` | `external_url` 没生效 | 检查 ConfigMap 是否挂对、Pod 是否重启过 |
| root 密码登不上 | 密码太弱被拒；数据卷是旧的，密码只在首次初始化生效 | 查 `/etc/gitlab/initial_root_password`；或 `gitlab-rake "gitlab:password:reset[root]"` |
| PVC `Pending` | 没有默认 StorageClass | `kubectl describe pvc`，在 `volumeClaimTemplates` 里写明 `storageClassName` |
| `gitlab-ssh` 的 `EXTERNAL-IP` 是 `<pending>` | MetalLB 未装或 .211 不在地址池 | `kubectl -n metallb-system get ipaddresspool -o yaml` |
| Runner Job 卡在 `Fetching changes` | Job Pod 解析不到 `gitlab.home.arpa` | 确认 `clone_url` 指向集群内 Service |
| Runner 日志 `403 Forbidden` | token 填错或用了旧 registration token | 重新在 UI 创建 Runner，更新 Secret 后重启 Runner |
| 恢复报版本不匹配 | 备份时和当前 GitLab 版本不同 | 先把镜像 tag 换成备份时的版本再恢复 |

## 进阶挑战

1. 用 cert-manager 给 `gitlab.home.arpa` 签证书，Ingress 加 TLS，把 `external_url` 改成 `https://`，同时设置 `nginx['listen_https'] = false` 与 `nginx['proxy_set_headers']` 中的 `X-Forwarded-Proto`，确认克隆地址变为 `https://`。
2. 写一个 CronJob，每天凌晨执行 `gitlab-backup create` 并把备份包和 `gitlab-secrets.json` 上传到 SeaweedFS 的 S3 bucket（参考 [Velero](/platform/velero) 章节里的 SeaweedFS 部署）。
3. 给 Runner 配置独立的 `jobNamespace`，配合 ResourceQuota 限制 CI Job 能用的总资源，并用 NetworkPolicy 禁止 Job Pod 访问 `kube-system`。

## 小结

- Omnibus 单实例适合学习和小团队，官方 Chart 适合需要扩展和零停机升级的场景。
- 必须持久化 `/etc/gitlab` 和 `/var/opt/gitlab`；备份是「备份包 + gitlab-secrets.json + gitlab.rb」三件套，缺一不可。
- 集群内组件（Runner、Job）访问 GitLab 要走 Service 地址，外部用户走 Ingress 域名。
- 恢复要求版本一致，镜像 tag 固定写死。

## 延伸阅读

- [在 Docker 中安装 GitLab](https://docs.gitlab.com/install/docker/)
- [GitLab Helm Chart](https://docs.gitlab.com/charts/)
- [GitLab Runner Helm Chart](https://docs.gitlab.com/runner/install/kubernetes/)
- [备份与恢复](https://docs.gitlab.com/administration/backup_restore/)
- 相关章节：[Jenkins on Kubernetes](jenkins)、[私有云环境综合案例](private-cloud)
