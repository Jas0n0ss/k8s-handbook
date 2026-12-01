---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "链路追踪原理、kubeadm 部署集群、静态 Pod"
---

# Kubernetes 组件链路追踪：API Server、etcd、kubelet 与 containerd

> 前三篇追踪的是跑在集群上的应用。Kubernetes 自己也是一个分布式系统：一次 `kubectl apply` 要经过 API Server 的认证、授权、准入，再写进 etcd；一个 Pod 启动要经过 kubelet、CRI、containerd、镜像拉取。这些组件都内置了 OpenTelemetry 埋点，打开之后，「apply 为什么慢」「Pod 为什么十几秒才起来」就不用再靠翻日志猜了。本章在每个节点放一个 Collector agent，依次打开四个组件的 tracing，亲眼看一次 API 请求和一次 Pod 启动的完整链路。

## 你将学到

- Kubernetes 哪些组件支持 tracing，各自产生什么 span，怎么配置
- 为什么组件 tracing 要用「每节点一个 agent + 只监听 127.0.0.1」的拓扑
- `TracingConfiguration` 与 `samplingRatePerMillion` 的含义，生产该设多少
- 用自己构造的 `traceparent` 精确追踪一次 API 请求，看到 API Server → etcd 的调用
- 一次 Pod 启动在 kubelet 与 containerd 里分成哪几段，慢在哪里一眼可见
- 组件 tracing 的安全与性能注意事项

## 为什么需要它

控制面的问题通常只有模糊的症状：

| 症状 | 传统排查方式 | 有了组件 tracing |
| --- | --- | --- |
| `kubectl apply` 偶尔要好几秒 | 看 API Server 指标的 P99，猜是 etcd 慢还是 webhook 慢 | 打开那条 trace，直接看哪个准入 webhook 或哪次 etcd 写入占了时间 |
| 新 Pod 从创建到 Running 要 20 秒 | `kubectl describe pod` 看事件时间戳，精度只到秒 | kubelet 的 span 把 RunPodSandbox、PullImage、CreateContainer、StartContainer 分段计时 |
| 偶发的 etcd 抖动 | etcd 指标里一个尖峰，不知道是谁的请求 | 带上下文的请求在 etcd 侧有对应 span，能对上是哪个 API 调用 |

指标告诉你「API Server 的 P99 变高了」，组件 trace 告诉你「是 `kyverno-resource-validating-webhook` 这次调用花了 2.8 秒」。

## 核心概念

### 支持 tracing 的组件

| 组件 | 配置方式 | 主要 span | 状态 |
| --- | --- | --- | --- |
| kube-apiserver | `--tracing-config-file` 指向 `TracingConfiguration` | HTTP 请求、认证、授权、准入 webhook、etcd 客户端调用 | v1.34 起 GA |
| etcd | `--enable-distributed-tracing` 等参数 | gRPC 服务端：Range、Txn、Put | 3.5 引入，3.6 起参数去掉 `experimental-` 前缀 |
| kubelet | `KubeletConfiguration.tracing` | Pod 同步、每一次 CRI gRPC 调用 | v1.34 起 GA |
| containerd | 2.x 用 `OTEL_*` 环境变量 | CRI 服务端：沙箱、镜像拉取、容器创建与启动 | 1.6 起支持 |
| kube-scheduler、controller-manager | 尚无完整的上游 tracing | — | 以指标和事件为主 |

v1.37 集群里 API Server 与 kubelet 的 tracing 都是 GA 功能，不需要再开 feature gate；只是默认没有配置导出地址，所以默认不产生任何 trace。

### 两条典型链路

```mermaid
%% title: Kubernetes 组件的两条链路
flowchart LR
  subgraph L_cp["控制面节点"]
    api("<b>kube-apiserver</b><br/>自身 span 也发往<br/>agent"):::security
    etcd[("<b>etcd</b>")]:::database
    wh("<b>准入 webhook</b>"):::backend
    a1("<b>Collector<br/>agent</b><br/>127.0.0.1:4317"):::messagebus
  end
  subgraph L_wk["工作节点"]
    kl("<b>kubelet</b><br/>自身 span 也发往<br/>agent"):::backend
    ctd("<b>containerd</b><br/>OTEL_* 环境变量"):::cloud
    a2("<b>Collector<br/>agent</b><br/>127.0.0.1:4317/<br/>4318"):::messagebus
  end
  subgraph L_be["后端"]
    j[("<b>Jaeger / Tempo</b>")]:::database
  end
  api -- "gRPC + 上下文" --> etcd
  api -- "准入" --> wh
  kl -- "CRI + 上下文" --> ctd
  etcd -. "OTLP" .-> a1
  wh -.-> a1
  ctd -. "OTLP" .-> a2
  a1 --> j
  a2 --> j
```

1. **API 请求链**：API Server 为每个请求创建 SERVER span，内部的认证、授权、准入、存储操作是子 span；调用 etcd 时把 `traceparent` 放进 gRPC metadata，etcd 据此创建子 span。调用准入 webhook 时同样传递上下文，如果 webhook 本身也埋了点（比如 Kyverno），链路会一直延伸到 webhook 内部。
2. **Pod 启动链**：kubelet 处理 Pod 同步时创建 span，每次调用 CRI（`RunPodSandbox`、`PullImage`、`CreateContainer`、`StartContainer`）都是子 span，上下文随 gRPC 传给 containerd，containerd 在服务端继续展开。

两条链路之间**没有**自动关联：API Server 写入 Pod 对象和 kubelet 启动 Pod 是异步的，通过 watch 解耦，不在同一条 trace 里。

### 为什么用每节点 agent，并且只听 127.0.0.1

- API Server 和 etcd 是 hostNetwork 的静态 Pod，kubelet 和 containerd 是宿主机上的 systemd 进程，它们都不经过集群 DNS，最简单可靠的目标就是本机回环地址。
- agent 用 `hostNetwork: true` 直接监听节点的 `127.0.0.1:4317`，不需要 hostPort（hostPort 依赖 CNI 的 portmap，对来自宿主机自身的回环流量并不总是生效）。
- 只绑 `127.0.0.1` 而不是 `0.0.0.0`：节点外和 Pod 网络都写不进来，避免有人伪造控制面 span 或灌数据。
- 控制面节点默认有 `node-role.kubernetes.io/control-plane:NoSchedule` 污点，agent 要加容忍。

### 采样：samplingRatePerMillion

组件的采样率单位是「每百万」：`1000000` 是 100%，`10000` 是 1%，`0` 是只跟随上游。所有组件都是 **parent-based**：请求带着 `sampled=01` 的 `traceparent` 进来，就一定记录，不看自己的比例。

| 组件 | 生产建议 | 原因 |
| --- | --- | --- |
| kube-apiserver | 1000–10000（0.1%–1%） | 每秒大量 watch、lease 续约、控制器请求 |
| etcd | 1000000 | 只有 API Server 带来的已采样请求才有意义，不会自己产生大量 trace |
| kubelet | 10000 左右 | Pod 变更不算频繁，但周期性同步很多 |
| containerd | parent-based + 低比例 | 主要跟随 kubelet |

需要追某一个请求时，不必调高全局比例：自己生成一个 `traceparent`，带着它调用 API Server，这一次就会被完整记录。本章的实验就是这样做的。

::: warning 安全提示
1. span 里会出现资源路径、namespace、用户名、webhook 地址等信息，trace 后端要和日志系统一样做访问控制。
2. 外部调用方能通过 `traceparent` 让某次请求被强制采样。对公网暴露的 API Server，要评估这是否会被用来放大 tracing 负载；可以在前端负载均衡上删除该请求头。
:::

## 动手实验

### 实验：追踪一次 API 请求和一次 Pod 启动

**目标**：每个节点运行 Collector agent；打开 kube-apiserver、etcd、kubelet、containerd 的 tracing；用自定义 `traceparent` 找到一次 API 请求的完整 trace（含 etcd 子 span）；找到一次 Pod 启动在 kubelet 与 containerd 中的各段耗时。

**环境**：统一实验环境的 kubeadm 集群（v1.37、containerd 2.4、etcd 3.7）；已完成[链路追踪原理](tracing)的实验（`observability` 里有 Jaeger）。修改控制面组件需要 SSH 到每个控制面节点。清单在 [`labs/observability/tracing/k8s-components/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/tracing/k8s-components)。

::: danger 先备份
步骤 3、4 会修改 `/etc/kubernetes/manifests/` 下的静态 Pod 清单，kubelet 会立即重建 API Server 与 etcd。先按 [etcd 备份与恢复](../start/etcd-backup) 做一次快照，并把原清单拷到 `/root/manifests-backup/`。多控制面集群逐台操作，一台恢复正常再改下一台。
:::

**步骤 1 · 每个节点部署 Collector agent**

```yaml [labs/observability/tracing/k8s-components/agent-values.yaml（节选）]
fullnameOverride: otel-agent
mode: daemonset
image:
  repository: otel/opentelemetry-collector-contrib
  tag: 0.166.0
command:
  name: otelcol-contrib
hostNetwork: true
dnsPolicy: ClusterFirstWithHostNet
tolerations:
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
alternateConfig:
  receivers:
    otlp:
      protocols:
        grpc:
          endpoint: 127.0.0.1:4317
        http:
          endpoint: 127.0.0.1:4318
  processors:
    memory_limiter:
      check_interval: 1s
      limit_percentage: 80
      spike_limit_percentage: 25
    resource/node:
      attributes:
        - key: k8s.node.name
          value: ${env:K8S_NODE_NAME}
          action: upsert
    batch: {}
  exporters:
    otlp_grpc/jaeger:
      endpoint: jaeger.observability.svc.cluster.local:4317
      tls:
        insecure: true
  service:
    pipelines:
      traces:
        receivers: [otlp]
        processors: [memory_limiter, resource/node, batch]
        exporters: [otlp_grpc/jaeger]
```

- `dnsPolicy: ClusterFirstWithHostNet`：hostNetwork 的 Pod 默认用节点的 `/etc/resolv.conf`，解析不了 `jaeger.observability.svc`，必须改成这个值。
- `resource/node` 给每个 span 加上 `k8s.node.name`，组件自己只上报 `service.name`。
- 组件 trace 直接发 Jaeger，不经过上一篇的网关，避免被尾部采样丢掉正常请求。

```bash
cd labs/observability/tracing/k8s-components
helm install otel-agent open-telemetry/opentelemetry-collector --version 0.184.1 \
  -n observability -f agent-values.yaml
kubectl -n observability rollout status ds/otel-agent
kubectl -n observability get pods -l app.kubernetes.io/instance=otel-agent -o wide
```

```console
NAME               READY   STATUS    NODE
otel-agent-2kx9p   1/1     Running   cp-1
otel-agent-7m4qz   1/1     Running   worker-1
otel-agent-c8n2w   1/1     Running   worker-2
otel-agent-x5t7r   1/1     Running   worker-3
```

在任一节点确认它只监听回环地址：

```bash
ssh cp-1 'sudo ss -lntp | grep -E ":431[78]"'
```

```console
LISTEN 0  4096  127.0.0.1:4317  0.0.0.0:*  users:(("otelcol-contrib",pid=48211,fd=9))
LISTEN 0  4096  127.0.0.1:4318  0.0.0.0:*  users:(("otelcol-contrib",pid=48211,fd=10))
```

**步骤 2 · 准备 API Server 的 tracing 配置**

```yaml [labs/observability/tracing/k8s-components/apiserver-tracing.yaml]
apiVersion: apiserver.config.k8s.io/v1
kind: TracingConfiguration
endpoint: 127.0.0.1:4317
samplingRatePerMillion: 10000
```

把文件放到每个控制面节点：

```bash
for n in cp-1; do   # 多控制面时写 cp-1 cp-2 cp-3
  scp apiserver-tracing.yaml $n:/tmp/
  ssh $n 'sudo mkdir -p /etc/kubernetes/tracing /root/manifests-backup &&
          sudo mv /tmp/apiserver-tracing.yaml /etc/kubernetes/tracing/ &&
          sudo cp /etc/kubernetes/manifests/*.yaml /root/manifests-backup/'
done
```

**步骤 3 · 打开 API Server 的 tracing**

在控制面节点上编辑 `/etc/kubernetes/manifests/kube-apiserver.yaml`，改三处：

```yaml [/etc/kubernetes/manifests/kube-apiserver.yaml（只列出新增内容）]
spec:
  containers:
    - command:
        - kube-apiserver
        # ……原有参数保持不变，追加一行：
        - --tracing-config-file=/etc/kubernetes/tracing/apiserver-tracing.yaml
      volumeMounts:
        # ……原有挂载保持不变，追加：
        - name: tracing
          mountPath: /etc/kubernetes/tracing
          readOnly: true
  volumes:
    # ……原有卷保持不变，追加：
    - name: tracing
      hostPath:
        path: /etc/kubernetes/tracing
        type: DirectoryOrCreate
```

保存后 kubelet 会在几十秒内重建 API Server，期间 `kubectl` 会短暂报 `connection refused`：

```bash
ssh cp-1 'sudo crictl ps --name kube-apiserver'
kubectl get --raw=/readyz && echo
kubectl -n kube-system get pod -l component=kube-apiserver -o jsonpath='{.items[0].spec.containers[0].command}' | tr ',' '\n' | grep tracing
```

```console
ok
"--tracing-config-file=/etc/kubernetes/tracing/apiserver-tracing.yaml"
```

新建集群可以直接用 `kubeadm-tracing-patch.yaml` 里的 `apiServer.extraArgs` 与 `extraVolumes`，效果相同，而且 `kubeadm upgrade` 时不会丢。手工改的静态 Pod 清单在 `kubeadm upgrade apply` 时会被重新生成，**要把同样的参数写进 kubeadm 的 ClusterConfiguration**（`kubectl -n kube-system edit cm kubeadm-config`），否则升级后 tracing 会消失。

**步骤 4 · 打开 etcd 的 tracing**

编辑同一节点的 `/etc/kubernetes/manifests/etcd.yaml`，在 `etcd` 命令里追加四个参数：

```yaml [/etc/kubernetes/manifests/etcd.yaml（只列出新增参数）]
    - command:
        - etcd
        # ……原有参数保持不变，追加：
        - --enable-distributed-tracing=true
        - --distributed-tracing-address=127.0.0.1:4317
        - --distributed-tracing-service-name=etcd
        - --distributed-tracing-sampling-rate=1000000
```

```bash
ssh cp-1 'sudo crictl ps --name etcd'
kubectl -n kube-system logs etcd-cp-1 | grep -i tracing | tail -2
```

```console
{"level":"info","msg":"distributed tracing enabled","distributed-tracing-address":"127.0.0.1:4317","distributed-tracing-service-name":"etcd"}
```

etcd 3.5 及更早版本参数名带 `experimental-` 前缀（`--experimental-enable-distributed-tracing` 等）；如果 etcd 起不来并在日志里报 `unknown flag`，检查版本和参数名。

**步骤 5 · 追踪一次 API 请求**

```bash [labs/observability/tracing/k8s-components/traced-request.sh（核心部分）]
TRACE_ID=$(openssl rand -hex 16)
SPAN_ID=$(openssl rand -hex 8)
TRACEPARENT="00-${TRACE_ID}-${SPAN_ID}-01"

curl -sS --cacert "$CA" \
  -H "Authorization: Bearer $TOKEN" \
  -H "traceparent: $TRACEPARENT" \
  "$SERVER/api/v1/namespaces/$NS/pods?limit=5" \
  -o /dev/null -w "HTTP %{http_code}  %{time_total}s\n"
```

脚本用一个只有 `view` 权限的 ServiceAccount 的短期 Token 发请求，`traceparent` 的 flags 是 `01`（已采样），所以 API Server 一定会记录这次请求，即使全局采样率只有 1%。

```bash
bash traced-request.sh default
```

```console
traceparent: 00-3f9c1b7e2a5d4c6e8f0a1b2c3d4e5f60-1a2b3c4d5e6f7081-01
HTTP 200  0.031s
到 Jaeger 搜索 trace_id：3f9c1b7e2a5d4c6e8f0a1b2c3d4e5f60
```

打开 `http://jaeger.home.arpa`，在顶部搜索框粘贴 trace_id：

```text
apiserver   HTTP GET /api/v1/namespaces/default/pods        14.2ms
├── apiserver  authentication                                0.3ms
├── apiserver  authorization                                 0.1ms
└── apiserver  List(recursive=true) etcd3 /registry/pods/default   11.6ms
    └── etcd   etcdserverpb.KV/Range                          2.4ms
```

展开 span 能看到 `http.request.method=GET`、`http.route`、`user.agent`、`k8s.namespace` 等属性，etcd 的 span 上有 `rpc.method=Range`。注意根 span 的父 ID 是脚本生成的 `SPAN_ID`：外部系统（比如 CI 流水线）只要传递 `traceparent`，它调用 API Server 的那一段就能和自己的 trace 接上。

`kubectl` 本身不发送 `traceparent`，它的请求只能碰运气被 1% 采样。要稳定追踪写操作，可以临时把 `samplingRatePerMillion` 调成 `1000000` 做一次实验，或者用带 `traceparent` 的 curl 发 POST。在 Jaeger 里 Service 选 `apiserver`、Operation 选 `HTTP POST`，能看到写请求多出 `admission` 相关的子 span 和 etcd 的 `KV/Txn`。

**步骤 6 · 打开 kubelet 的 tracing**

在**每个节点**上把 tracing 段合并进 kubelet 配置：

```yaml [labs/observability/tracing/k8s-components/kubelet-tracing.yaml]
tracing:
  endpoint: 127.0.0.1:4317
  samplingRatePerMillion: 1000000
```

```bash
for n in cp-1 worker-1 worker-2 worker-3; do
  ssh $n 'grep -q "^tracing:" /var/lib/kubelet/config.yaml || \
    printf "tracing:\n  endpoint: 127.0.0.1:4317\n  samplingRatePerMillion: 1000000\n" | sudo tee -a /var/lib/kubelet/config.yaml >/dev/null
    sudo systemctl restart kubelet && systemctl is-active kubelet'
done
kubectl get --raw "/api/v1/nodes/worker-1/proxy/configz" | jq '.kubeletconfig.tracing'
```

```console
active
active
active
active
{
  "endpoint": "127.0.0.1:4317",
  "samplingRatePerMillion": 1000000
}
```

`/configz` 返回的是 kubelet 正在使用的配置，能确认改动已经生效。同样要注意：`kubeadm upgrade node` 会根据 `kubelet-config` ConfigMap 重写这个文件，长期使用要把 tracing 段写进 `kubectl -n kube-system edit cm kubelet-config`。

**步骤 7 · 打开 containerd 的 tracing**

```ini [labs/observability/tracing/k8s-components/containerd-tracing.conf]
[Service]
Environment="OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318"
Environment="OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf"
Environment="OTEL_SERVICE_NAME=containerd"
Environment="OTEL_TRACES_SAMPLER=parentbased_traceidratio"
Environment="OTEL_TRACES_SAMPLER_ARG=0.1"
```

containerd 2.x 不再在 `config.toml` 里配置 OTLP 导出，而是读取标准的 `OTEL_*` 环境变量，用 systemd drop-in 注入：

```bash
for n in cp-1 worker-1 worker-2 worker-3; do
  scp containerd-tracing.conf $n:/tmp/
  ssh $n 'sudo mkdir -p /etc/systemd/system/containerd.service.d &&
          sudo mv /tmp/containerd-tracing.conf /etc/systemd/system/containerd.service.d/tracing.conf &&
          sudo systemctl daemon-reload && sudo systemctl restart containerd &&
          systemctl show containerd -p Environment | tr " " "\n" | grep OTEL_SERVICE'
done
```

```console
OTEL_SERVICE_NAME=containerd
```

重启 containerd 不会杀掉正在运行的容器（shim 进程独立存活），但重启期间 kubelet 的 CRI 调用会失败几秒，生产要逐台、在低峰期做。

**步骤 8 · 追踪一次 Pod 启动**

用一个节点上还没有缓存的镜像，这样能看到镜像拉取：

```bash
kubectl run traced-pod --image=redis:8.2-alpine --overrides='{"spec":{"nodeName":"worker-2"}}'
kubectl wait --for=condition=Ready pod/traced-pod --timeout=120s
kubectl get pod traced-pod -o jsonpath='{.metadata.creationTimestamp}{"  "}{.status.containerStatuses[0].state.running.startedAt}{"\n"}'
```

在 Jaeger 里 Service 选 `kubelet`，Tags 填 `k8s.pod=default/traced-pod`（或直接按时间找最新的 `syncPod`），打开那条 trace：

```text
kubelet     syncPod default/traced-pod                         6.84s
├── kubelet    runtime.v1.RuntimeService/RunPodSandbox          0.42s
│   └── containerd  runtime.v1.RuntimeService/RunPodSandbox     0.40s
├── kubelet    runtime.v1.ImageService/PullImage                5.91s   <- 时间几乎都在这里
│   └── containerd  runtime.v1.ImageService/PullImage           5.90s
├── kubelet    runtime.v1.RuntimeService/CreateContainer        0.27s
│   └── containerd  runtime.v1.RuntimeService/CreateContainer   0.26s
└── kubelet    runtime.v1.RuntimeService/StartContainer         0.18s
    └── containerd  runtime.v1.RuntimeService/StartContainer    0.17s
```

`kubectl describe pod` 里的事件只告诉你「Pulling」「Pulled」「Started」各在第几秒；trace 把每一步的耗时精确到毫秒，并且父子关系清楚。删掉 Pod 再在同一节点创建一次：

```bash
kubectl delete pod traced-pod
kubectl run traced-pod --image=redis:8.2-alpine --overrides='{"spec":{"nodeName":"worker-2"}}'
```

第二次的 trace 里 `PullImage` 只有几毫秒（镜像已缓存），整体启动时间降到 1 秒以内。这就是「镜像预热」「本地镜像仓库」能显著缩短扩容时间的直接证据。

**步骤 9 · 故障演练：慢的准入 webhook**

模拟一个响应很慢的 validating webhook，看它在 API Server 的 trace 里长什么样。这里不真的部署 webhook，而是创建一个指向不存在地址、`failurePolicy: Ignore`、超时 3 秒的 webhook，只对一个测试 namespace 生效：

```bash
kubectl create namespace slow-webhook
kubectl apply -f - <<'EOF'
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingWebhookConfiguration
metadata:
  name: slow-demo
webhooks:
  - name: slow.demo.home.arpa
    admissionReviewVersions: ["v1"]
    sideEffects: None
    failurePolicy: Ignore
    timeoutSeconds: 3
    clientConfig:
      url: https://10.255.255.1:8443/validate
    namespaceSelector:
      matchLabels:
        kubernetes.io/metadata.name: slow-webhook
    rules:
      - operations: ["CREATE"]
        apiGroups: [""]
        apiVersions: ["v1"]
        resources: ["configmaps"]
EOF
time kubectl -n slow-webhook create configmap demo --from-literal=a=b
```

```console
configmap/demo created
real    0m3.12s
```

因为 `failurePolicy: Ignore`，创建最终成功，但慢了 3 秒——这正是生产里最难查的那种问题：没有报错，只是慢。临时把 API Server 的采样率调到 100%：把 `/etc/kubernetes/tracing/apiserver-tracing.yaml` 中的值改成 `samplingRatePerMillion: 1000000`，再重启 API Server（把 `kube-apiserver.yaml` 移出 `manifests/` 目录、等容器退出后再移回来）。然后再执行一次创建，在 Jaeger 里找 `HTTP POST /api/v1/namespaces/slow-webhook/configmaps`：

```text
apiserver   HTTP POST /api/v1/namespaces/slow-webhook/configmaps    3.04s
├── apiserver  Call validating webhook  slow.demo.home.arpa          3.00s   status=ERROR
└── apiserver  Create etcd3                                          4.1ms
    └── etcd   etcdserverpb.KV/Txn                                   1.8ms
```

webhook 名字、耗时、错误状态一目了然。清理并把采样率改回 1%：

```bash
kubectl delete validatingwebhookconfiguration slow-demo
kubectl delete namespace slow-webhook
```

**步骤 10 · 清理**

关闭组件 tracing 时按相反顺序：

```bash
# 每个节点：containerd
ssh worker-1 'sudo rm /etc/systemd/system/containerd.service.d/tracing.conf && sudo systemctl daemon-reload && sudo systemctl restart containerd'
# 每个节点：kubelet，删除 config.yaml 里的 tracing 段后
ssh worker-1 'sudo systemctl restart kubelet'
# 控制面：恢复原清单
ssh cp-1 'sudo cp /root/manifests-backup/kube-apiserver.yaml /root/manifests-backup/etcd.yaml /etc/kubernetes/manifests/'
helm -n observability uninstall otel-agent
kubectl delete pod traced-pod --ignore-not-found
kubectl delete clusterrolebinding trace-demo-view
kubectl -n default delete serviceaccount trace-demo
```

### 验证清单

- [ ] `otel-agent` 在包括控制面在内的每个节点运行，只监听 `127.0.0.1:4317/4318`
- [ ] API Server 带 `--tracing-config-file` 参数且 `/readyz` 正常
- [ ] 用 `traced-request.sh` 打印的 trace_id 能在 Jaeger 中找到，包含 `etcd` 的子 span
- [ ] `kubectl get --raw /api/v1/nodes/<node>/proxy/configz` 显示 kubelet 的 tracing 配置
- [ ] Pod 启动的 trace 中能看到 kubelet 与 containerd 成对的 CRI span，首次启动 `PullImage` 占主要耗时
- [ ] 慢 webhook 演练中能在 trace 里直接看到 webhook 名称和 3 秒耗时
- [ ] tracing 参数已同步写入 `kubeadm-config` 与 `kubelet-config` ConfigMap（或已全部回滚）

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| 改完清单后 API Server 起不来 | 配置文件路径没挂进容器；YAML 写错 | `sudo crictl ps -a --name kube-apiserver` 找到容器，`crictl logs` 看报错；必要时用备份清单恢复 |
| Jaeger 里没有 `apiserver` 服务 | 采样率太低又没带 traceparent；agent 不在控制面节点 | 用 `traced-request.sh` 发请求；检查 agent 的容忍 |
| agent 日志 `no such host jaeger.observability.svc` | hostNetwork 下 DNS 策略不对 | `dnsPolicy: ClusterFirstWithHostNet` |
| etcd 报 `unknown flag: --enable-distributed-tracing` | etcd 版本低于 3.6 | 改用 `--experimental-` 前缀的参数名 |
| containerd 没有 span | 用了 1.x 的 config.toml 写法；环境变量没生效 | `systemctl show containerd -p Environment` 确认；2.x 用 `OTEL_*` 变量 |
| kubelet span 有了，但下面没有 containerd 子 span | containerd 没开 tracing，或采样器不是 parent-based | 按步骤 7 配置，`OTEL_TRACES_SAMPLER=parentbased_traceidratio` |
| 升级集群后 tracing 失效 | `kubeadm upgrade` 重新生成了静态 Pod 清单和 kubelet 配置 | 把参数写进 `kubeadm-config`、`kubelet-config` ConfigMap |
| API Server CPU 上升明显 | 采样率过高 | 生产降到 0.1%–1%，按需用 traceparent 精确追踪 |

## 进阶挑战

1. 部署 Kyverno（见 [Kyverno 实战](/tech/kyverno-lab)）并打开它的 tracing，让 API Server → Kyverno webhook → 策略评估连成一条 trace，找出最慢的那条策略。
2. 把 agent 的导出目标改成 [Tempo](tempo)，用 TraceQL 查询 `{ resource.service.name = "apiserver" && duration > 1s }`，再写一条告警：控制面请求超过 1 秒的比例突增。
3. 给 Argo CD 或 CI 流水线注入 `traceparent`，让「一次部署」从流水线一路串到 API Server 和 etcd。
4. 用 Tempo 的 metrics-generator 从 `kubelet` 的 span 生成 `PullImage` 耗时直方图，对比开启镜像预热前后的 P95。

## 小结

- kube-apiserver、etcd、kubelet、containerd 都内置 OpenTelemetry 埋点，v1.37 下 API Server 与 kubelet 的 tracing 已是 GA。
- 组件发往本机回环地址，用 hostNetwork 的 Collector DaemonSet 接收，只监听 `127.0.0.1`。
- 全局采样率保持很低，需要时用自带 `traceparent` 的请求精确追踪单次调用。
- API 请求链能看到认证、授权、准入 webhook、etcd；Pod 启动链能看到每一次 CRI 调用的耗时。
- 手工改的静态 Pod 与 kubelet 配置会被 `kubeadm upgrade` 覆盖，要同步写进 kubeadm 的 ConfigMap。

## 延伸阅读

- [Traces For Kubernetes System Components](https://kubernetes.io/docs/concepts/cluster-administration/system-traces/)
- [KEP-647：API Server Tracing](https://github.com/kubernetes/enhancements/tree/master/keps/sig-instrumentation/647-apiserver-tracing)
- [KEP-2831：Kubelet Tracing](https://github.com/kubernetes/enhancements/tree/master/keps/sig-instrumentation/2831-kubelet-tracing)
- [etcd 分布式追踪](https://etcd.io/docs/latest/op-guide/monitoring/#distributed-tracing)
- [containerd tracing](https://github.com/containerd/containerd/blob/main/docs/tracing.md)
- 相关章节：[链路追踪原理](tracing)、[Tempo 与 Grafana](tempo)、[集群升级](../start/upgrade)
