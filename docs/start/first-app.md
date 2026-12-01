---
level: "L1 · 入门"
difficulty: "入门"
duration: "45 分钟"
prereq: "集群部署"
---

# 第一个应用

> 这一章不追求覆盖所有字段，而是让你完整走一遍「部署 → 暴露 → 验证 → 变更 → 回滚 → 故障 → 清理」的闭环。走完之后，你会对声明式 API 有一次真实的体感。

## 你将学到

- 用 Namespace 隔离应用
- 用 Deployment 管理 Pod，用 Service 暴露服务
- 用 Ingress 把服务发布到集群外
- 扩缩容、滚动更新、回滚的标准命令
- 用 `get / describe / logs / exec` 建立排错证据链

## 实验准备

| 项 | 要求 |
| --- | --- |
| 集群 | 任意 1.28+ 集群，节点 `Ready`（kind、k3s、kubeadm 均可，见 [集群部署](./cluster-install)） |
| 工具 | 本机 `kubectl` 能访问集群：`kubectl get nodes` 有输出 |
| 镜像 | 能拉取 Docker Hub 的 `ikubernetes/demoapp`、`curlimages/curl`（国内环境先配置镜像加速，见 [环境准备](./environment)） |
| 清单 | 仓库 [`labs/start/first-app/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/start/first-app) |
| 可选 | 入口控制器（步骤 4 用），没有也能完成其余步骤 |

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
```

```bash
cd k8s-handbook/labs/start/first-app
```

```bash
kubectl get nodes
```

预期所有节点 `STATUS` 为 `Ready`：

```text
NAME        STATUS   ROLES           AGE   VERSION
cp-1        Ready    control-plane   2d    v1.37.3
worker-1    Ready    <none>          2d    v1.37.3
worker-2    Ready    <none>          2d    v1.37.3
```

## 应用长什么样

`ikubernetes/demoapp` 是一个用于教学的 HTTP 服务，监听 80 端口，返回处理请求的 Pod 名称和 IP，非常适合观察负载均衡和滚动更新。

| 路径 | 用途 |
| --- | --- |
| `/` | 首页，返回版本、客户端 IP、处理请求的 Pod 名和 IP |
| `/livez` | 存活探针 |
| `/readyz` | 就绪探针 |

最终拓扑：

```mermaid
%% title: 第一个应用：从客户端到 Pod
flowchart LR
  subgraph L_edge["入口"]
    u("<b>客户端</b>"):::external
    ing("<b>Ingress</b><br/>demo.home.arpa"):::frontend
  end
  subgraph L_svc["服务"]
    s("<b>Service</b><br/>demoapp"):::messagebus
  end
  subgraph L_work["工作负载"]
    p1("<b>Pod v1</b><br/>副本 1"):::backend
    p2("<b>Pod v1</b><br/>副本 2"):::backend
    d("<b>Deployment</b><br/>replicas: 2"):::cloud
  end
  u --> ing
  ing -- "Host 路由" --> s
  s -- "负载均衡" --> p1
  s --> p2
  d -. "管理" .-> p1
  d -.-> p2
```

> 图：外部请求经 Ingress → Service → Pod 的路径。

## 步骤 1 · 创建命名空间

Namespace 把一组资源隔离开：名字可以和其他命名空间重复，删除时一起删除，RBAC 和配额也按它划分。

```bash
kubectl create namespace demo
```

```text
namespace/demo created
```

把当前上下文的默认命名空间切到 `demo`，后面的命令就不用每次写 `-n demo`（本文仍然写上，便于复制）：

```bash
kubectl config set-context --current --namespace=demo
```

```bash
kubectl config view --minify -o jsonpath='{..namespace}'; echo
```

```text
demo
```

## 步骤 2 · 创建 Deployment 和 Service

Deployment 声明「要 2 个这样的 Pod」，控制器负责创建和维持；Service 给这组 Pod 一个稳定的虚拟 IP 和 DNS 名。

```yaml [demoapp.yaml]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demoapp
  namespace: demo
  labels:
    app: demoapp
spec:
  replicas: 2
  selector:
    matchLabels:
      app: demoapp
  template:
    metadata:
      labels:
        app: demoapp
        version: v1.0
    spec:
      containers:
        - name: demoapp
          image: ikubernetes/demoapp:v1.0
          imagePullPolicy: IfNotPresent
          ports:
            - name: http
              containerPort: 80
          readinessProbe:
            httpGet:
              path: /readyz
              port: http
            initialDelaySeconds: 3
            periodSeconds: 5
          livenessProbe:
            httpGet:
              path: /livez
              port: http
            initialDelaySeconds: 10
            periodSeconds: 10
          resources:
            requests:
              cpu: 50m
              memory: 64Mi
            limits:
              cpu: 200m
              memory: 128Mi
---
apiVersion: v1
kind: Service
metadata:
  name: demoapp
  namespace: demo
spec:
  selector:
    app: demoapp
  ports:
    - name: http
      port: 80
      targetPort: http
```

先用 `diff` 预览将要创建的对象（第一次全部是新增），再 apply：

```bash
kubectl diff -f demoapp.yaml
```

```bash
kubectl apply -f demoapp.yaml
```

```text
deployment.apps/demoapp created
service/demoapp created
```

等待 Deployment 就绪（就绪探针通过后才算完成）：

```bash
kubectl rollout status deploy/demoapp -n demo --timeout=120s
```

```text
Waiting for deployment "demoapp" rollout to finish: 0 of 2 updated replicas are available...
Waiting for deployment "demoapp" rollout to finish: 1 of 2 updated replicas are available...
deployment "demoapp" successfully rolled out
```

查看创建出来的全部对象：

```bash
kubectl get deploy,rs,pod,svc -n demo -o wide
```

```text
NAME                      READY   UP-TO-DATE   AVAILABLE   AGE   CONTAINERS   IMAGES                     SELECTOR
deployment.apps/demoapp   2/2     2            2           40s   demoapp      ikubernetes/demoapp:v1.0   app=demoapp

NAME                                 DESIRED   CURRENT   READY   AGE
replicaset.apps/demoapp-6c9f7d8b5c   2         2         2       40s

NAME                           READY   STATUS    RESTARTS   AGE   IP            NODE
pod/demoapp-6c9f7d8b5c-2xk9p   1/1     Running   0          40s   10.244.1.12   worker-1
pod/demoapp-6c9f7d8b5c-9m4qz   1/1     Running   0          40s   10.244.2.8    worker-2

NAME              TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)   AGE
service/demoapp   ClusterIP   10.96.123.45    <none>        80/TCP    40s
```

这里能看到三层关系：Deployment 创建了一个 ReplicaSet（名字带模板哈希 `6c9f7d8b5c`），ReplicaSet 创建了两个 Pod（名字再加随机后缀）。调度器把两个 Pod 分到了不同节点。

::: tip selector 必须匹配
Deployment 的 `spec.selector.matchLabels` 必须与 `template.metadata.labels` 匹配，否则 API Server 直接拒绝。Service 的 `selector` 则匹配 Pod 标签，不匹配时 Endpoints 为空，这是「Service 访问不通」的第一大原因。
:::

## 步骤 3 · 在集群内验证

### 3.1 确认 Service 选中了 Pod

```bash
kubectl get endpointslice -n demo -l kubernetes.io/service-name=demoapp
```

```text
NAME            ADDRESSTYPE   PORTS   ENDPOINTS                AGE
demoapp-x7k2p   IPv4          80      10.244.1.12,10.244.2.8   1m
```

`ENDPOINTS` 里的 IP 应与上一步 Pod 的 IP 一致。为空就说明 selector 没选中任何就绪的 Pod。

### 3.2 从集群内访问 Service

启动一个临时 Pod，用 Service 名字访问（集群 DNS 会把 `demoapp` 解析为 Service 的 ClusterIP）：

```bash
kubectl run curl -n demo --image=curlimages/curl:8.10.1 --rm -it --restart=Never -- sh -c 'for i in 1 2 3 4; do curl -s http://demoapp/; done'
```

```text
iKubernetes demoapp v1.0 !! ClientIP: 10.244.1.15, ServerName: demoapp-6c9f7d8b5c-2xk9p, ServerIP: 10.244.1.12!
iKubernetes demoapp v1.0 !! ClientIP: 10.244.1.15, ServerName: demoapp-6c9f7d8b5c-9m4qz, ServerIP: 10.244.2.8!
iKubernetes demoapp v1.0 !! ClientIP: 10.244.1.15, ServerName: demoapp-6c9f7d8b5c-9m4qz, ServerIP: 10.244.2.8!
iKubernetes demoapp v1.0 !! ClientIP: 10.244.1.15, ServerName: demoapp-6c9f7d8b5c-2xk9p, ServerIP: 10.244.1.12!
pod "curl" deleted
```

`ServerName` 在两个 Pod 之间交替，说明 Service 在做负载均衡。完整域名同样可用：`demoapp.demo.svc.cluster.local`。

### 3.3 从本机访问（port-forward）

```bash
kubectl port-forward -n demo svc/demoapp 8080:80
```

```text
Forwarding from 127.0.0.1:8080 -> 80
Forwarding from [::1]:8080 -> 80
```

保持这个终端不关，另开一个终端：

```bash
curl -s http://127.0.0.1:8080/
```

```text
iKubernetes demoapp v1.0 !! ClientIP: 127.0.0.1, ServerName: demoapp-6c9f7d8b5c-2xk9p, ServerIP: 10.244.1.12!
```

`port-forward` 只连到一个 Pod，多次请求不会轮换，它适合调试，不是对外发布的方式。验证完在第一个终端按 `Ctrl+C` 结束。

## 步骤 4 · 用 Ingress 暴露到集群外

前提：集群里有一个支持 Ingress 的入口控制器。还没有时，用 Helm 装一个 Traefik（chart 默认开启 Ingress 支持，并创建名为 `traefik` 的 IngressClass）：

```bash
helm repo add traefik https://traefik.github.io/charts && helm repo update
```

```bash
helm upgrade --install traefik traefik/traefik -n traefik-system --create-namespace
```

没有 [MetalLB](/platform/metallb) 时，`LoadBalancer` 类型的 Service 拿不到外部 IP，改用 NodePort：

```bash
helm upgrade --install traefik traefik/traefik -n traefik-system --create-namespace --set service.spec.type=NodePort
```

确认 IngressClass 存在：

```bash
kubectl get ingressclass
```

```text
NAME      CONTROLLER                      PARAMETERS   AGE
traefik   traefik.io/ingress-controller   <none>       1m
```

创建 Ingress：

```yaml [demoapp-ingress.yaml]
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: demoapp
  namespace: demo
spec:
  ingressClassName: traefik
  rules:
    - host: demo.home.arpa
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: demoapp
                port:
                  number: 80
```

```bash
kubectl apply -f demoapp-ingress.yaml
```

```bash
kubectl get ingress -n demo
```

```text
NAME      CLASS     HOSTS      ADDRESS         PORTS   AGE
demoapp   traefik   demo.home.arpa   192.168.2.210   80      20s
```

找到入口地址：

```bash
kubectl get svc -n traefik-system traefik
```

```text
NAME      TYPE           CLUSTER-IP     EXTERNAL-IP     PORT(S)                      AGE
traefik   LoadBalancer   10.96.88.120   192.168.2.210   80:31080/TCP,443:31443/TCP   5m
```

- `LoadBalancer`：用 `EXTERNAL-IP`，例如 `192.168.2.210`。
- `NodePort`：用「任一节点 IP:80 对应的 NodePort」，例如 `192.168.2.21:31080`。

带上 `Host` 头访问（Ingress 按域名路由，直接访问 IP 会得到 404）：

```bash
curl -s -H 'Host: demo.home.arpa' http://192.168.2.210/
```

```text
iKubernetes demoapp v1.0 !! ClientIP: 10.244.0.5, ServerName: demoapp-6c9f7d8b5c-9m4qz, ServerIP: 10.244.2.8!
```

想在浏览器里直接打开 `http://demo.home.arpa`，把域名写进本机 hosts：

```bash
echo "192.168.2.210 demo.home.arpa" | sudo tee -a /etc/hosts
```

## 步骤 5 · 扩缩容

```bash
kubectl scale deploy demoapp -n demo --replicas=5
```

```bash
kubectl rollout status deploy/demoapp -n demo
```

```bash
kubectl get pods -n demo -l app=demoapp -o wide
```

```text
NAME                       READY   STATUS    RESTARTS   AGE   IP            NODE
demoapp-6c9f7d8b5c-2xk9p   1/1     Running   0          8m    10.244.1.12   worker-1
demoapp-6c9f7d8b5c-9m4qz   1/1     Running   0          8m    10.244.2.8    worker-2
demoapp-6c9f7d8b5c-c4wln   1/1     Running   0          15s   10.244.1.13   worker-1
demoapp-6c9f7d8b5c-hq8vd   1/1     Running   0          15s   10.244.2.9    worker-2
demoapp-6c9f7d8b5c-tz5rm   1/1     Running   0          15s   10.244.2.10   worker-2
```

Endpoints 同步变成 5 个：

```bash
kubectl get endpointslice -n demo -l kubernetes.io/service-name=demoapp -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{" "}{end}'; echo
```

```text
10.244.1.12 10.244.2.8 10.244.1.13 10.244.2.9 10.244.2.10
```

缩回 2 个，并在另一个终端观察 Pod 的退出过程：

```bash
kubectl get pods -n demo -l app=demoapp -w
```

```bash
kubectl scale deploy demoapp -n demo --replicas=2
```

被缩掉的 Pod 先变为 `Terminating`，同时从 Endpoints 中摘除，新请求不会再发给它；容器收到 `SIGTERM` 后有默认 30 秒的优雅退出时间。

## 步骤 6 · 滚动更新与回滚

### 6.1 记录变更原因

`rollout history` 默认只显示序号。先给当前版本写上原因：

```bash
kubectl annotate deploy/demoapp -n demo kubernetes.io/change-cause="initial deploy v1.0" --overwrite
```

### 6.2 更新到 v1.1

另开一个终端持续访问 Service，观察更新过程中服务是否中断：

```bash
kubectl run watcher -n demo --image=curlimages/curl:8.10.1 --restart=Never -- sh -c 'while true; do curl -s --max-time 1 http://demoapp/ || echo FAIL; sleep 0.5; done'
```

```bash
kubectl logs -n demo watcher -f
```

执行更新：

```bash
kubectl set image deploy/demoapp demoapp=ikubernetes/demoapp:v1.1 -n demo
```

```bash
kubectl annotate deploy/demoapp -n demo kubernetes.io/change-cause="upgrade to v1.1" --overwrite
```

```bash
kubectl rollout status deploy/demoapp -n demo
```

```text
Waiting for deployment "demoapp" rollout to finish: 1 out of 2 new replicas have been updated...
Waiting for deployment "demoapp" rollout to finish: 1 old replicas are pending termination...
deployment "demoapp" successfully rolled out
```

`watcher` 的输出从 `v1.0` 逐渐过渡到 `v1.1`，中间没有 `FAIL`：

```text
iKubernetes demoapp v1.0 !! ClientIP: 10.244.1.20, ServerName: demoapp-6c9f7d8b5c-2xk9p, ServerIP: 10.244.1.12!
iKubernetes demoapp v1.1 !! ClientIP: 10.244.1.20, ServerName: demoapp-7d84b9f6c4-k2vqx, ServerIP: 10.244.2.11!
iKubernetes demoapp v1.0 !! ClientIP: 10.244.1.20, ServerName: demoapp-6c9f7d8b5c-9m4qz, ServerIP: 10.244.2.8!
iKubernetes demoapp v1.1 !! ClientIP: 10.244.1.20, ServerName: demoapp-7d84b9f6c4-p6m8d, ServerIP: 10.244.1.14!
```

滚动更新时，Deployment 新建了一个 ReplicaSet 并逐步扩大，同时缩小旧的；旧 ReplicaSet 保留下来（副本数为 0），用于回滚：

```bash
kubectl get rs -n demo -l app=demoapp
```

```text
NAME                 DESIRED   CURRENT   READY   AGE
demoapp-6c9f7d8b5c   0         0         0       20m
demoapp-7d84b9f6c4   2         2         2       1m
```

### 6.3 查看历史并回滚

```bash
kubectl rollout history deploy/demoapp -n demo
```

```text
deployment.apps/demoapp
REVISION  CHANGE-CAUSE
1         initial deploy v1.0
2         upgrade to v1.1
```

回滚到上一版：

```bash
kubectl rollout undo deploy/demoapp -n demo
```

```bash
kubectl rollout status deploy/demoapp -n demo
```

确认 Pod 镜像回到了 v1.0：

```bash
kubectl get pods -n demo -l app=demoapp -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[0].image}{"\n"}{end}'
```

```text
demoapp-6c9f7d8b5c-5bq7w	ikubernetes/demoapp:v1.0
demoapp-6c9f7d8b5c-wd2fn	ikubernetes/demoapp:v1.0
```

回滚到指定版本用 `--to-revision`：

```bash
kubectl rollout undo deploy/demoapp -n demo --to-revision=2
```

注意：`kubectl rollout undo` 改的是集群里的对象，`demoapp.yaml` 文件没有变。下次有人 `kubectl apply -f demoapp.yaml`，集群又会回到文件中的版本。生产环境应以 Git 中的清单为准（见 [GitOps](/tech/gitops)）。

## 步骤 7 · 故障演练：就绪探针失败

主动制造一次故障，练习用证据定位问题。把就绪探针路径改成一个不存在的地址：

```bash
kubectl patch deploy demoapp -n demo --type=json -p '[{"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/path","value":"/not-exist"}]'
```

```bash
kubectl rollout status deploy/demoapp -n demo --timeout=60s
```

```text
Waiting for deployment "demoapp" rollout to finish: 1 out of 2 new replicas have been updated...
error: timed out waiting for the condition
```

更新卡住了。按证据链排查：

```bash
kubectl get pods -n demo -l app=demoapp
```

```text
NAME                       READY   STATUS    RESTARTS   AGE
demoapp-5d9c8f7b6d-x2v8n   0/1     Running   0          70s
demoapp-6c9f7d8b5c-5bq7w   1/1     Running   0          6m
demoapp-6c9f7d8b5c-wd2fn   1/1     Running   0          6m
```

新 Pod `Running` 但 `0/1`，说明容器在跑，但没有通过就绪检查：

```bash
kubectl describe pod -n demo -l app=demoapp | grep -A3 'Readiness probe failed' | head -4
```

```text
  Warning  Unhealthy  5s (x14 over 70s)  kubelet  Readiness probe failed: HTTP probe failed with statuscode: 404
```

旧 Pod 仍在服务，所以业务没有中断。这正是滚动更新的保护作用：`maxUnavailable` 默认 25%，新 Pod 不就绪，旧 Pod 就不会被删。修复方式是回滚：

```bash
kubectl rollout undo deploy/demoapp -n demo
```

```bash
kubectl rollout status deploy/demoapp -n demo
```

## 步骤 8 · 清理

```bash
kubectl delete pod watcher -n demo --ignore-not-found
```

```bash
kubectl delete -f demoapp-ingress.yaml -f demoapp.yaml
```

```bash
kubectl delete namespace demo
```

```bash
kubectl config set-context --current --namespace=default
```

删除 Namespace 会级联删除其中所有对象。实验环境可以这样做，生产环境要非常谨慎。如果第 4 步安装了 Traefik 且后续不再需要：

```bash
helm uninstall traefik -n traefik-system
```

如果改过 `/etc/hosts`，删掉 `demo.home.arpa` 那一行。

## 排错证据链

当应用访问不通时，按下面顺序收集证据，不要跳步：

| 顺序 | 命令 | 你要确认什么 |
| --- | --- | --- |
| 1 | `kubectl get pods -n demo` | Pod 是否 Running、Ready |
| 2 | `kubectl describe pod <pod> -n demo` | Events 里有没有拉镜像、探针、调度失败 |
| 3 | `kubectl logs <pod> -n demo` | 应用是否启动、是否报错 |
| 4 | `kubectl get endpointslice -n demo -l kubernetes.io/service-name=demoapp` | Service 是否选中了就绪的 Pod |
| 5 | `kubectl get ingress -n demo` | Ingress 是否拿到地址、后端是否正确 |
| 6 | `kubectl exec -n demo <pod> -- wget -qO- localhost:80` | 容器内应用本身是否正常 |

### 常见现象

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Pod `ImagePullBackOff` | 镜像名错 / 仓库不可达 | `describe pod` 看 Events，在节点上 `crictl pull` 测试 |
| Pod `CrashLoopBackOff` | 应用启动失败 / 配置错 | `logs --previous` 看上一次崩溃日志 |
| Pod `Running` 但 `0/1` | readiness 探针失败 | `describe` 看探针失败原因，进容器 curl |
| Pod `Pending` | 资源不足或没有可调度节点 | `describe` 看 `FailedScheduling` 事件 |
| Service 访问不通 | selector 不匹配 / 端口错 | 看 EndpointSlice，对照 Service 与 Pod 标签 |
| Ingress 404 | host / path 不匹配，或 IngressClass 不对 | 检查 `Host` 头、`pathType`、`ingressClassName` |
| Ingress 502/503 | 后端未 Ready / 端口错 | 看 EndpointSlice，检查 `targetPort` |
| 滚动更新卡住 | 新 Pod 起不来 / 资源不足 | `rollout status`、`describe`、`get events` |

## 进阶挑战

1. 给 Deployment 加上 `strategy.rollingUpdate.maxSurge: 1` 和 `maxUnavailable: 0`，再做一次更新，用 `kubectl get pods -w` 观察 Pod 数量的变化。
2. 用 `kubectl scale` 缩到 0，再访问 Service 和 Ingress，分别记录返回什么。
3. 把 Service 改成 `NodePort`，记录分配到的端口，并从集群外用 `节点IP:端口` 访问。
4. 给 `demoapp` 加一个 `PodDisruptionBudget`（`minAvailable: 1`），然后 `kubectl drain` 一个节点，观察驱逐过程。

## 小结

- 一个最小应用需要：Deployment 管副本，Service 做稳定入口，Ingress 做外部暴露。
- `kubectl get` 看状态，`describe` 看事件，`logs` 看应用，三者缺一不可。
- 滚动更新依赖就绪探针保护：新 Pod 不就绪，旧 Pod 就不会被删。
- `rollout undo` 只改集群，不改文件；以 Git 中的清单为准。

## 延伸阅读

- [Deployment 官方文档](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/)
- [Service 官方文档](https://kubernetes.io/docs/concepts/services-networking/service/)
- [Ingress 官方文档](https://kubernetes.io/docs/concepts/services-networking/ingress/)
- 原仓库示例：[examples/deployments](https://github.com/iKubernetes/learning-k8s/tree/master/examples/deployments)
- 下一步：[架构与对象模型](../core/index)
