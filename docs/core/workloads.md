---
level: "L2 · 核心"
difficulty: "基础到进阶"
duration: "55 分钟"
prereq: "Pod 与容器"
---

# 工作负载

> Pod 是最小单元，但你不应该直接管理 Pod。工作负载控制器负责副本数、发布策略、稳定身份和任务生命周期——选错控制器，后面的存储、网络、升级都会别扭。

## 你将学到

- 五种工作负载的适用边界，以及如何选
- Deployment 的滚动更新参数与回滚机制
- ReplicaSet 的所有权与蓝绿发布切换
- StatefulSet 的稳定身份、有序启停与卷模板
- DaemonSet 的节点覆盖与更新策略
- Job / CronJob 的完成语义与并发控制
- PDB、HPA 与工作负载的配合

## 怎么选

| 工作负载 | 适合 | 身份 | 存储 | 典型例子 |
| --- | --- | --- | --- | --- |
| Deployment | 无状态、可水平扩展 | 随机 | 共享或无 | Web、API |
| StatefulSet | 有状态、需要稳定身份 | 固定序号 | 每副本独立 PVC | 数据库、消息队列 |
| DaemonSet | 每个节点一个 | 跟随节点 | 节点本地 | 日志、CNI、监控代理 |
| Job | 运行到完成 | 随机 | 通常无 | 迁移、批处理 |
| CronJob | 定时任务 | 随机 | 通常无 | 备份、报表 |

```mermaid
%% title: 选择工作负载类型
flowchart LR
  subgraph L_q["判断"]
    q1("<b>需要长期运行？</b>"):::security
    q2("<b>一次性任务？</b>"):::security
    q3("<b>每个节点都要？</b>"):::security
    q4("<b>需要稳定身份 /<br/>独立存储？</b>"):::security
  end
  subgraph L_ans["控制器"]
    job("<b>Job</b>"):::backend
    cron("<b>CronJob</b>"):::backend
    ds("<b>DaemonSet</b>"):::cloud
    sts[("<b>StatefulSet</b>")]:::database
    dep("<b>Deployment</b>"):::frontend
  end
  q1 -- "否" --> q2
  q1 -- "是" --> q3
  q2 -- "是" --> job
  q2 -- "定时" --> cron
  q3 -- "是" --> ds
  q3 -- "否" --> q4
  q4 -- "是" --> sts
  q4 -- "否" --> dep
```

> 图：工作负载选型的最简决策树。

## Deployment

Deployment 管理 ReplicaSet，ReplicaSet 管理 Pod。这种三层结构让「滚动发布」和「回滚」成为可能。

```yaml [deployment-demo.yaml]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: deployment-demo
spec:
  replicas: 4
  revisionHistoryLimit: 5
  progressDeadlineSeconds: 300
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 1
      maxUnavailable: 1
  selector:
    matchLabels:
      app: demoapp
      release: stable
  template:
    metadata:
      labels:
        app: demoapp
        release: stable
    spec:
      containers:
        - name: demoapp
          image: ikubernetes/demoapp:v1.0
          ports:
            - containerPort: 80
              name: http
          readinessProbe:
            httpGet:
              path: /readyz
              port: http
            initialDelaySeconds: 5
```

### 发布策略

| 策略 | 行为 | 适用 |
| --- | --- | --- |
| `RollingUpdate` | 逐步替换旧 Pod，服务不中断 | 大多数无状态服务 |
| `Recreate` | 先删光旧 Pod，再创建新 Pod | 不能并存两个版本的应用 |

`maxSurge` 和 `maxUnavailable` 可以是绝对值或百分比：

- `maxSurge: 1`：最多多出 1 个 Pod；
- `maxUnavailable: 1`：最多有 1 个 Pod 不可用；
- 两者不能同时为 0。

发布过程：

```bash
kubectl apply -f deployment-demo.yaml
kubectl rollout status deploy/deployment-demo
kubectl rollout history deploy/deployment-demo

kubectl set image deploy/deployment-demo demoapp=ikubernetes/demoapp:v1.1
kubectl rollout status deploy/deployment-demo

kubectl rollout undo deploy/deployment-demo
```

::: tip 发布失败自动停住

`progressDeadlineSeconds` 控制「多久没有进展就标记失败」。配合 `kubectl rollout status --timeout=120s`，可以让 CI 在发布卡住时及时失败，而不是一直等。
:::

### 常见的「发布卡住」

1. 新 Pod readiness 一直失败；
2. 资源不足，新 Pod `Pending`；
3. 镜像拉取失败；
4. `maxUnavailable` 太小，旧 Pod 不退，新 Pod 起不来。

排查：

```bash
kubectl rollout status deploy/deployment-demo
kubectl get rs -l app=demoapp
kubectl describe pod <新 Pod>
kubectl logs <新 Pod>
```

## ReplicaSet 与蓝绿发布

Deployment 管理 ReplicaSet，ReplicaSet 管理 Pod。日常不需要直接操作 ReplicaSet，但理解它可以解释两件事：为什么改镜像会出现新的 ReplicaSet，以及如何用两个 ReplicaSet 做蓝绿发布。

```yaml [replicaset-blue-green.yaml]
apiVersion: apps/v1
kind: ReplicaSet
metadata:
  name: demoapp-stable
spec:
  replicas: 3
  selector:
    matchLabels:
      app: demoapp
      track: stable
  template:
    metadata:
      labels:
        app: demoapp
        track: stable
        version: v1.0
    spec:
      containers:
        - name: demoapp
          image: ikubernetes/demoapp:v1.0
          ports:
            - containerPort: 80
---
apiVersion: apps/v1
kind: ReplicaSet
metadata:
  name: demoapp-canary
spec:
  replicas: 3
  selector:
    matchLabels:
      app: demoapp
      track: canary
  template:
    metadata:
      labels:
        app: demoapp
        track: canary
        version: v2.0
    spec:
      containers:
        - name: demoapp
          image: ikubernetes/demoapp:v2.0
          ports:
            - containerPort: 80
```

蓝绿的关键在 Service 的 selector：先让 Service 只选 `track: stable`，验证新版本 ReplicaSet 就绪后，再 patch selector 切到 `track: canary`。

```bash
kubectl apply -f replicaset-blue-green.yaml
kubectl expose rs demoapp-stable --name=demoapp-svc --port=80
kubectl get pods -l app=demoapp --show-labels
kubectl patch svc demoapp-svc -p '{"spec":{"selector":{"app":"demoapp","track":"canary"}}}'
```

切流前确认：

- 新 ReplicaSet 的 `READY` 等于期望副本数；
- 新旧版本使用兼容的数据库 schema 与 API；
- 观察错误率与延迟，再决定保留或回滚；
- 回滚只需把 selector 切回 `track: stable`。

::: tip ReplicaSet 的 selector 不可变
`spec.selector` 创建后不可修改；标签不匹配时，ReplicaSet 可能“收养”已有 Pod。直接使用 ReplicaSet 时务必确保 selector 足够精确，生产环境优先用 Deployment。
:::

对应原书第 8 章的 `replicaset-blue-green.yaml`、`service-blue-green.yaml`、`replicaset-demo.yaml`。

## StatefulSet

StatefulSet 为每个副本提供：

- **稳定网络标识**：`<pod-name>.<service-name>.<namespace>.svc.cluster.local`；
- **稳定存储**：`volumeClaimTemplates` 为每个序号创建独立 PVC；
- **有序生命周期**：默认按 0 → N-1 创建，按 N-1 → 0 删除。

```yaml [statefulset-demo.yaml]
apiVersion: v1
kind: Service
metadata:
  name: demoapp-sts
spec:
  clusterIP: None
  selector:
    app: demoapp
    controller: sts-demo
  ports:
    - name: http
      port: 80
---
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: sts-demo
spec:
  serviceName: demoapp-sts
  replicas: 2
  podManagementPolicy: OrderedReady
  selector:
    matchLabels:
      app: demoapp
      controller: sts-demo
  template:
    metadata:
      labels:
        app: demoapp
        controller: sts-demo
    spec:
      containers:
        - name: demoapp
          image: ikubernetes/demoapp:v1.0
          ports:
            - containerPort: 80
              name: web
          volumeMounts:
            - name: appdata
              mountPath: /app/data
  volumeClaimTemplates:
    - metadata:
        name: appdata
      spec:
        accessModes: ["ReadWriteOnce"]
        storageClassName: "nfs-csi"
        resources:
          requests:
            storage: 2Gi
```

创建后：

```bash
kubectl apply -f statefulset-demo.yaml
kubectl get pod -l controller=sts-demo -w
kubectl get pvc -l app=demoapp
```

预期 Pod 名为 `sts-demo-0`、`sts-demo-1`，PVC 为 `appdata-sts-demo-0`、`appdata-sts-demo-1`。

### 稳定身份验证

```bash
kubectl run -it --rm dns-test --image=busybox:1.36 --restart=Never -- \
  nslookup sts-demo-0.demoapp-sts
```

预期解析到 `sts-demo-0` 的 Pod IP。删除 `sts-demo-0` 后重建，名字和 PVC 都不变。

::: warning Headless Service 不是可选的

`serviceName` 必须指向一个 `clusterIP: None` 的 Service。没有它，StatefulSet 的稳定 DNS 不成立，Pod 之间无法通过序号互相发现。
:::

### 扩缩容与更新

```bash
kubectl scale sts sts-demo --replicas=3
kubectl rollout status sts/sts-demo
kubectl rollout history sts/sts-demo
```

StatefulSet 默认从最后一个序号开始缩容，并保留 PVC（`persistentVolumeClaimRetentionPolicy` 可配置删除策略）。这意味着「缩容再扩容」通常能拿回原数据。

## DaemonSet

DaemonSet 保证每个（符合条件的）节点运行一个 Pod。典型用途：日志采集、监控代理、CNI、kube-proxy。

```yaml [daemonset-demo.yaml]
apiVersion: apps/v1
kind: DaemonSet
metadata:
  name: node-agent
spec:
  selector:
    matchLabels:
      app: node-agent
  updateStrategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 1
  template:
    metadata:
      labels:
        app: node-agent
    spec:
      tolerations:
        - key: node-role.kubernetes.io/control-plane
          operator: Exists
          effect: NoSchedule
      containers:
        - name: agent
          image: busybox:1.36
          command: ["sh", "-c", "while true; do date; sleep 30; done"]
          resources:
            requests:
              cpu: 10m
              memory: 16Mi
```

```bash
kubectl apply -f daemonset-demo.yaml
kubectl get ds node-agent
kubectl get pod -l app=node-agent -o wide
```

`DESIRED` 应该等于可调度节点数。如果某个节点没有 Pod，检查污点与 tolerations。

## Job 与 CronJob

### Job

Job 保证指定数量的 Pod 成功完成。

```yaml [job-demo.yaml]
apiVersion: batch/v1
kind: Job
metadata:
  name: job-demo
spec:
  completions: 3
  parallelism: 2
  backoffLimit: 3
  activeDeadlineSeconds: 120
  ttlSecondsAfterFinished: 300
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: task
          image: busybox:1.36
          command: ["sh", "-c", "echo processing $HOSTNAME; sleep 5"]
```

| 字段 | 含义 |
| --- | --- |
| `completions` | 需要成功完成多少个 Pod |
| `parallelism` | 最多并行多少个 |
| `backoffLimit` | 失败重试次数 |
| `activeDeadlineSeconds` | 整个 Job 的超时 |
| `ttlSecondsAfterFinished` | 完成后保留多久自动删除 |

### CronJob

```yaml [cronjob-demo.yaml]
apiVersion: batch/v1
kind: CronJob
metadata:
  name: cronjob-demo
spec:
  schedule: "*/2 * * * *"
  timeZone: "Asia/Shanghai"
  concurrencyPolicy: Forbid
  startingDeadlineSeconds: 60
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 2
      ttlSecondsAfterFinished: 600
      template:
        spec:
          restartPolicy: OnFailure
          containers:
            - name: task
              image: busybox:1.36
              command: ["sh", "-c", "date; echo hello from cronjob"]
```

::: warning 仓库中的旧 API

原仓库的 `examples/jobs_and_cronjobs/cronjob-demo.yaml` 使用 `batch/v1beta1`，该版本在 Kubernetes 1.25 已移除。请改用 `batch/v1`，字段结构基本一致。
:::

`concurrencyPolicy`：

- `Allow`：允许并发（默认）；
- `Forbid`：上一次没跑完就跳过本次；
- `Replace`：取消上一次，启动本次。

## PDB 与 HPA

### PodDisruptionBudget

PDB 限制「自愿中断」时同时不可用的 Pod 数，例如节点维护、`kubectl drain`：

```yaml [pdb.yaml]
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: demoapp-pdb
spec:
  minAvailable: 2
  selector:
    matchLabels:
      app: demoapp
```

注意：PDB 不阻止节点故障、OOM、删除 Pod 等非自愿中断。

### HorizontalPodAutoscaler

```yaml [hpa.yaml]
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: demoapp-hpa
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: deployment-demo
  minReplicas: 2
  maxReplicas: 10
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 60
```

HPA 需要 metrics-server 或自定义指标适配器，详见 [调度与弹性](../platform/scheduling)。

## 动手实验

**环境**：3 个工作节点的集群；清单位于 [`labs/core/workloads/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/core/workloads)。

```bash
cd k8s-handbook/labs/core/workloads
```

```bash
kubectl create namespace wl-lab && kubectl config set-context --current --namespace=wl-lab
```

### 实验一：一次失败的滚动发布

**目标**：把镜像改成一个不存在的版本，观察 `maxSurge` / `maxUnavailable` 如何保护在线服务，然后回滚。

`deployment-demo.yaml` 的关键设置：`replicas: 4`、`maxSurge: 1`、`maxUnavailable: 1`，即更新期间最多 5 个 Pod、至少 3 个可用。

```bash
kubectl apply -f deployment-demo.yaml && kubectl rollout status deploy/deployment-demo
```

```text
deployment "deployment-demo" successfully rolled out
```

```bash
kubectl annotate deploy/deployment-demo kubernetes.io/change-cause="v1.0 baseline" --overwrite
```

改成不存在的镜像：

```bash
kubectl set image deploy/deployment-demo demoapp=ikubernetes/demoapp:v9.9
```

```bash
kubectl rollout status deploy/deployment-demo --timeout=60s
```

```text
Waiting for deployment "deployment-demo" rollout to finish: 2 out of 4 new replicas have been updated...
error: timed out waiting for the condition
```

```bash
kubectl get rs,pods -l app=demoapp
```

```text
NAME                                         DESIRED   CURRENT   READY   AGE
replicaset.apps/deployment-demo-5d4f8b7c9d   3         3         3       3m
replicaset.apps/deployment-demo-7c6b9f8d4e   2         2         0       70s

NAME                                   READY   STATUS             RESTARTS   AGE
pod/deployment-demo-5d4f8b7c9d-4hw2k   1/1     Running            0          3m
pod/deployment-demo-5d4f8b7c9d-9qpzx   1/1     Running            0          3m
pod/deployment-demo-5d4f8b7c9d-tj6vr   1/1     Running            0          3m
pod/deployment-demo-7c6b9f8d4e-b2m8n   0/1     ImagePullBackOff   0          70s
pod/deployment-demo-7c6b9f8d4e-x5r7q   0/1     ImagePullBackOff   0          70s
```

读懂这组数字：新 ReplicaSet 先多建 1 个（`maxSurge`），同时旧的缩掉 1 个（`maxUnavailable`），于是旧 3 + 新 2 = 5。新 Pod 永远不会就绪，滚动停在这里，**3 个旧 Pod 一直在服务**。

等待超过 `progressDeadlineSeconds`（300 秒）后，Deployment 会把这次发布标记为失败，便于监控发现：

```bash
kubectl get deploy deployment-demo -o jsonpath='{.status.conditions[?(@.type=="Progressing")].reason}'; echo
```

```text
ProgressDeadlineExceeded
```

回滚：

```bash
kubectl rollout undo deploy/deployment-demo && kubectl rollout status deploy/deployment-demo
```

```bash
kubectl get rs -l app=demoapp
```

```text
NAME                         DESIRED   CURRENT   READY   AGE
deployment-demo-5d4f8b7c9d   4         4         4       8m
deployment-demo-7c6b9f8d4e   0         0         0       6m
```

回滚并没有新建 ReplicaSet，而是把旧的重新扩到 4、新的缩到 0。

### 实验二：用 ReplicaSet 和 Service 做蓝绿切换

**目标**：两套版本同时在线，靠修改 Service 的 selector 一次性切换流量，回切同样只需要改回 selector。

```bash
kubectl apply -f replicaset-blue-green.yaml -f bluegreen-svc.yaml
```

```bash
kubectl get pods -l app=demoapp -L track,version
```

```text
NAME                   READY   STATUS    RESTARTS   AGE   TRACK    VERSION
demoapp-canary-6fxk2   1/1     Running   0          20s   canary   v2.0
demoapp-canary-lz8wq   1/1     Running   0          20s   canary   v2.0
demoapp-canary-t4n9v   1/1     Running   0          20s   canary   v2.0
demoapp-stable-2wq8r   1/1     Running   0          20s   stable   v1.0
demoapp-stable-8kjcz   1/1     Running   0          20s   stable   v1.0
demoapp-stable-mv7xp   1/1     Running   0          20s   stable   v1.0
...
```

（实验一的 deployment-demo 也带 `app=demoapp` 标签，会一起列出来，不影响本实验，因为 Service 还要求 `track` 标签。）

另开终端持续访问：

```bash
kubectl run bg-client --image=curlimages/curl:8.10.1 --restart=Never -- sh -c 'while true; do curl -s http://demoapp-bg/ | cut -c1-30; sleep 1; done'
```

```bash
kubectl logs -f bg-client
```

```text
iKubernetes demoapp v1.0 !! Cl
iKubernetes demoapp v1.0 !! Cl
```

切到新版本：

```bash
kubectl patch svc demoapp-bg -p '{"spec":{"selector":{"app":"demoapp","track":"canary"}}}'
```

`bg-client` 的输出在 1 秒内全部变成 `v2.0`。回切：

```bash
kubectl patch svc demoapp-bg -p '{"spec":{"selector":{"app":"demoapp","track":"stable"}}}'
```

蓝绿的代价是两套资源同时在线；好处是切换和回切都是瞬间完成的。

```bash
kubectl delete pod bg-client && kubectl delete -f replicaset-blue-green.yaml -f bluegreen-svc.yaml
```

### 实验三：PodDisruptionBudget 阻止驱逐

**目标**：看到 PDB 如何让 `kubectl drain` 停下来，保护服务的最少可用副本。

`pdb.yaml` 要求 `app=demoapp` 的 Pod 至少保持 2 个可用。先把 deployment-demo 缩到 2 个，并找出它们所在的节点：

```bash
kubectl apply -f pdb.yaml && kubectl scale deploy deployment-demo --replicas=2
```

```bash
kubectl get pdb demoapp-pdb
```

```text
NAME          MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
demoapp-pdb   2               N/A               0                     10s
```

`ALLOWED DISRUPTIONS` 为 0：一个都不能驱逐。

```bash
NODE=$(kubectl get pods -l app=demoapp -o jsonpath='{.items[0].spec.nodeName}'); echo $NODE
```

```bash
kubectl drain $NODE --ignore-daemonsets --delete-emptydir-data --timeout=30s
```

```text
node/worker-1 cordoned
evicting pod wl-lab/deployment-demo-5d4f8b7c9d-4hw2k
error when evicting pods/"deployment-demo-5d4f8b7c9d-4hw2k" -n "wl-lab" (will retry after 5s): Cannot evict pod as it would violate the pod's disruption budget.
...
error: unable to drain node "worker-1" due to error: global timeout reached: 30s
```

解决方法是先扩容，让驱逐之后仍满足 PDB：

```bash
kubectl scale deploy deployment-demo --replicas=3
```

```bash
kubectl drain $NODE --ignore-daemonsets --delete-emptydir-data --timeout=120s
```

```text
pod/deployment-demo-5d4f8b7c9d-4hw2k evicted
node/worker-1 drained
```

```bash
kubectl uncordon $NODE
```

PDB 只拦截「自愿中断」（drain、Eviction API）。节点宕机、OOM 这类非自愿中断不受它约束。

### 实验四：DaemonSet 每个节点一个

```bash
kubectl apply -f daemonset-demo.yaml && kubectl rollout status ds/node-agent
```

```bash
kubectl get pods -l app=node-agent -o wide
```

```text
NAME               READY   STATUS    RESTARTS   AGE   IP            NODE
node-agent-7wq2x   1/1     Running   0          15s   10.244.0.9    cp-1
node-agent-b8kz4   1/1     Running   0          15s   10.244.1.30   worker-1
node-agent-q4r7m   1/1     Running   0          15s   10.244.2.25   worker-2
node-agent-z6n2c   1/1     Running   0          15s   10.244.3.18   worker-3
```

4 个节点 4 个 Pod，包括控制面——因为清单里容忍了 `node-role.kubernetes.io/control-plane` 污点。去掉这段 `tolerations` 再 apply，cp-1 上的 Pod 就会消失。

给节点打标签，用 `nodeSelector` 限制 DaemonSet 的范围：

```bash
kubectl label node worker-1 agent=enabled
```

```bash
kubectl patch ds node-agent --type merge -p '{"spec":{"template":{"spec":{"nodeSelector":{"agent":"enabled"}}}}}'
```

```bash
kubectl get pods -l app=node-agent -o wide
```

只剩 worker-1 上的一个。恢复：

```bash
kubectl label node worker-1 agent-
```

### 实验五：Job 与 CronJob

**并行 Job**：`job-demo.yaml` 要求完成 3 次（`completions: 3`），同时最多跑 2 个（`parallelism: 2`）。

```bash
kubectl apply -f job-demo.yaml
```

```bash
kubectl get pods -l job-name=job-demo -w
```

```text
NAME             READY   STATUS              RESTARTS   AGE
job-demo-2kxq7   0/1     ContainerCreating   0          0s
job-demo-v8wzn   0/1     ContainerCreating   0          0s
job-demo-2kxq7   1/1     Running             0          2s
job-demo-v8wzn   1/1     Running             0          2s
job-demo-2kxq7   0/1     Completed           0          8s
job-demo-k4r9m   0/1     ContainerCreating   0          0s
job-demo-v8wzn   0/1     Completed           0          8s
job-demo-k4r9m   0/1     Completed           0          8s
```

先起 2 个，完成一个补一个，直到累计 3 次成功。

```bash
kubectl get job job-demo
```

```text
NAME       STATUS     COMPLETIONS   DURATION   AGE
job-demo   Complete   3/3           17s        30s
```

**失败的 Job**：

```bash
kubectl apply -f job-fail.yaml
```

```bash
kubectl get pods -l job-name=job-fail
```

```text
NAME             READY   STATUS   RESTARTS   AGE
job-fail-6tq2v   0/1     Error    0          40s
job-fail-cr8xz   0/1     Error    0          30s
job-fail-z9w4k   0/1     Error    0          10s
```

```bash
kubectl get job job-fail -o jsonpath='{.status.conditions[?(@.type=="Failed")].reason}'; echo
```

```text
BackoffLimitExceeded
```

首次运行加 `backoffLimit: 2` 次重试，共 3 个失败的 Pod，然后 Job 放弃。

**CronJob**：`cronjob-demo.yaml` 每 2 分钟执行一次。不用等，手动从它创建一次 Job：

```bash
kubectl apply -f cronjob-demo.yaml
```

```bash
kubectl create job manual-run --from=cronjob/cronjob-demo
```

```bash
kubectl logs job/manual-run
```

```text
Mon Dec  1 10:42:00 UTC 2026
hello from cronjob
```

两分钟后查看自动触发的记录：

```bash
kubectl get cronjob cronjob-demo
```

```text
NAME           SCHEDULE      TIMEZONE        SUSPEND   ACTIVE   LAST SCHEDULE   AGE
cronjob-demo   */2 * * * *   Asia/Shanghai   False     0        40s             3m
```

### 清理

```bash
kubectl config set-context --current --namespace=default
```

```bash
kubectl delete namespace wl-lab
```

HPA 需要 metrics-server 提供指标，放在 [调度、资源与弹性](../platform/scheduling) 中实验。

## 排错表

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Deployment 不创建 Pod | selector 与 template labels 不匹配 | `kubectl describe deploy` |
| 滚动更新卡住 | 新 Pod 不 Ready / 资源不足 | `rollout status`、`describe pod` |
| 回滚后仍是新版本 | 回滚到了错误的 revision | `rollout history` 对照 |
| StatefulSet Pod 一直 Pending | PVC 未绑定 / StorageClass 不存在 | `describe pvc` |
| StatefulSet 只起了 0 号 | 0 号未 Ready，后续不创建 | 先修 0 号 |
| DaemonSet 少了某节点 | 污点未容忍 | `describe node` 的 Taints |
| Job 一直不完成 | `completions` 大于可并行数 / 任务失败 | `describe job`、Pod 日志 |
| CronJob 不触发 | `schedule` 时区 / `startingDeadlineSeconds` | `kubectl get cj -o yaml` 看 `lastScheduleTime` |
| PDB 阻止 drain | `minAvailable` 太高 | 调整 PDB 或先扩容 |

## 进阶挑战

1. 把 Deployment 的 `maxSurge` 设为 0、`maxUnavailable` 设为 1，观察发布期间可用副本数。
2. 给 StatefulSet 配置 `podManagementPolicy: Parallel`，对比启动顺序。
3. 用 `kubectl rollout restart` 触发一次滚动重启，解释它与改镜像的区别。
4. 创建一个失败的 Job，观察 `backoffLimit` 与 `activeDeadlineSeconds` 谁先生效。
5. 用 PDB + `kubectl drain` 验证「自愿中断」被阻止的场景。

## 小结

- 无状态用 Deployment，有状态用 StatefulSet，节点级用 DaemonSet，任务用 Job/CronJob。
- Deployment 的核心是 ReplicaSet 历史与滚动策略；StatefulSet 的核心是稳定身份与独立存储。
- 发布不是 `apply` 完就结束，必须用 `rollout status` 验证，并准备好回滚。
- 蓝绿发布用两个 ReplicaSet + Service selector 切换；回滚是切回，不是重建。

## 延伸阅读

- [Deployment](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/)
- [StatefulSet](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
- [Job](https://kubernetes.io/docs/concepts/workloads/controllers/job/)
- 原仓库示例：[examples/deployments](https://github.com/iKubernetes/learning-k8s/tree/master/examples/deployments)、[examples/statefulsets](https://github.com/iKubernetes/learning-k8s/tree/master/examples/statefulsets)
- 下一章：[配置与密钥](config)
