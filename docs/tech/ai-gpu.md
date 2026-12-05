---
level: "L4 · 技术栈"
difficulty: "进阶到实战"
duration: "150 分钟"
prereq: "Pod 资源与调度、Helm、Gateway API、Job"
---

# AI/GPU 工作负载：DRA、GPU Operator、Kueue 与 LLM 推理

> GPU 是集群里最贵、最难共享的资源。这一章从「GPU 怎么进集群」讲起：Device Plugin 与 DRA 两条路线、NVIDIA GPU Operator、时间片与 MIG；再讲训练任务怎么排队（Kueue、JobSet、LeaderWorkerSet、KubeRay），最后讲大模型推理怎么跑、怎么路由（vLLM、Gateway API Inference Extension、llm-d）。前三个实验用 kind 加模拟 GPU，一台笔记本就能做完。

::: info 本文清单
所有 YAML 与脚本位于 [`labs/ai/gpu-workloads/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/ai/gpu-workloads)，版本统一写在 `versions.env`。基础概念先看 [Serverless 与 AI/数据栈](serverless-ai-stack)。
:::

## 版本基线

本章以 Kubernetes v1.37 为基线，下列版本于 2026 年 12 月核实。AI 生态迭代很快，动手前先到各项目的 Releases 页确认一次。

| 组件 | 版本 | 说明 |
| --- | --- | --- |
| Kubernetes | v1.37.3 | kind 节点镜像用 `kindest/node:v1.37.0` |
| NVIDIA GPU Operator | v26.7.3 | 自带 Device Plugin v0.20.2、DCGM 4.7.0、MIG Manager v0.15.2 |
| DRA Driver for NVIDIA GPUs | v0.5.1 | 已捐给社区，仓库为 `kubernetes-sigs/dra-driver-nvidia-gpu` |
| dra-example-driver | v0.5.0 | 模拟 GPU 的示例驱动，实验用 |
| Kueue | v0.21.0 | 只提供 `kueue.x-k8s.io/v1beta2` |
| JobSet / LeaderWorkerSet | v0.13.1 / v1.1.0 | LWS API 为 `leaderworkerset.x-k8s.io/v1` |
| KubeRay | v1.8.0 | 搭配 Ray 2.61.0 |
| vLLM | v0.34.0 | 镜像 `vllm/vllm-openai:v0.34.0` |
| Gateway API / Inference Extension | v1.7.0 / v1.6.2 | `InferencePool` 为 `inference.networking.k8s.io/v1` |
| llm-d | v1.1.0 | CNCF Sandbox 项目，router chart v1.1.0 |

## 你将学到

- Device Plugin 与 DRA 的区别，以及 v1.37 里 DRA 各特性的成熟度
- `DeviceClass`、`ResourceSlice`、`ResourceClaim`、`ResourceClaimTemplate` 的分工
- 用 GPU Operator 装好驱动、容器工具包、设备插件、DCGM 监控
- 时间片、MPS、MIG 三种 GPU 共享方式怎么选
- 用 Kueue 给 GPU 做配额和排队，用 JobSet、LWS、KubeRay 描述分布式任务
- vLLM 推理服务的部署要点，以及 `InferencePool` + Endpoint Picker 为什么比 Service 更适合 LLM
- llm-d 在推理网关之上又补了哪些能力

## 为什么需要专门讲 AI 工作负载

普通 Web 服务的套路是「Deployment + HPA + Service」。把这套原样搬到 GPU 上，会碰到四类问题：

1. **资源是整数且不可拆**：`nvidia.com/gpu: 1` 就是一整块卡，80GB 显存的卡跑一个 2GB 的小模型也独占。
2. **调度不懂设备**：调度器只知道「这个节点还有 3 个 GPU」，不知道型号、显存、NVLink 拓扑，也不知道哪两块卡在同一个 NUMA 节点上。
3. **任务要成组**：8 个 worker 的训练任务只起来 6 个，这 6 个会一直空等，占着卡不干活，还挡住别的任务。
4. **负载均衡不懂模型**：LLM 请求的耗时差几十倍，轮询把长请求和短请求混在一起，有的副本 KV cache 打满排长队，有的副本闲着。

| 问题 | 传统做法 | 本章方案 |
| --- | --- | --- |
| GPU 不可拆 | 一卡一 Pod | 时间片 / MIG / DRA 共享与分区 |
| 调度不懂设备 | nodeSelector 绑型号 | DRA 的 CEL 选择器、优先级列表 |
| 任务要成组 | 手工预留节点 | Kueue 配额排队、JobSet / LWS、PodGroup |
| 负载均衡不懂模型 | Service 轮询 | InferencePool + EPP 按队列和缓存挑 Pod |

## GPU 怎么进集群：Device Plugin 与 DRA

### Device Plugin：数一数有几块

Device Plugin 从 1.8 开始就有。节点上的插件向 kubelet 报告「我有 4 个 `nvidia.com/gpu`」，调度器把它当成和 CPU 一样的整数资源扣减。

```yaml
resources:
  limits:
    nvidia.com/gpu: 1
```

它简单、成熟，生态里绝大多数 Helm chart 都按这个写。代价是表达能力只有「数量」：想要「显存 ≥ 40GB 的卡」只能靠节点标签绕；想让两个容器共享一块卡，只能靠时间片把 1 块卡「谎报」成 4 块。

### DRA：按属性申请设备

Dynamic Resource Allocation（DRA）把设备变成了 API 对象。驱动把每块设备的属性（型号、显存、UUID、NUMA 节点）发布出来，用户用 CEL 表达式描述要什么样的设备，调度器负责挑选和分配。核心 API `resource.k8s.io/v1` 在 v1.34 正式 GA。

| 对象 | 谁创建 | 作用 |
| --- | --- | --- |
| `DeviceClass` | 管理员 / 驱动 chart | 一类设备的入口，如 `gpu.nvidia.com`，可带默认选择器和配置 |
| `ResourceSlice` | DRA 驱动 | 每个节点上有哪些设备、各自的属性和容量 |
| `ResourceClaim` | 用户 | 一次具体的设备申请，可被多个 Pod 共享 |
| `ResourceClaimTemplate` | 用户 | 模板，每个 Pod 生成一个独立的 ResourceClaim |

一次分配的完整过程：

<StepRows
  title="DRA 分配一块 GPU 的六步"
  :steps="[
    '驱动发布<br/>ResourceSlice|cloud',
    'Pod 引用<br/>ClaimTemplate|frontend',
    '控制器生成<br/>ResourceClaim|backend',
    '调度器按 CEL<br/>挑设备并写入分配|security',
    'kubelet 插件<br/>准备设备|cloud',
    'CDI 注入容器|backend',
  ]"
  :per-row="3"
/>

- 分配结果写在 `ResourceClaim.status.allocation` 里，调度和分配是同一个决策，不会出现「调度到了节点，结果设备被别人拿走」的竞争。
- Pod 删除后，模板生成的 ResourceClaim 随之删除，设备回到可用池；显式创建的 ResourceClaim 要手动删。
- 容器里看到设备靠 CDI（Container Device Interface），containerd 和 CRI-O 都已支持。

一个最小的申请长这样：

```yaml
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: big-gpu
spec:
  spec:
    devices:
      requests:
        - name: gpu
          exactly:
            deviceClassName: gpu.nvidia.com
            selectors:
              - cel:
                  expression: "device.capacity['gpu.nvidia.com'].memory.compareTo(quantity('40Gi')) >= 0"
```

Pod 里分两处引用：`spec.resourceClaims` 声明要用哪个模板，容器的 `resources.claims` 声明哪个容器用它。

```yaml
spec:
  resourceClaims:
    - name: gpu
      resourceClaimTemplateName: big-gpu
  containers:
    - name: app
      resources:
        claims:
          - name: gpu
```

### v1.37 里 DRA 走到了哪一步

| 特性 | v1.37 状态 | 用途 |
| --- | --- | --- |
| 核心 API `resource.k8s.io/v1` | GA（1.34 起） | 结构化参数、CEL 选择器、共享 Claim |
| 优先级列表 `firstAvailable` | GA（1.36 起） | 先要 H100，没有就退到 A100 |
| 扩展资源映射 `extendedResourceName` | GA（1.37） | Pod 继续写 `nvidia.com/gpu: 1`，背后由 DRA 分配 |
| 设备污点与容忍、`DeviceTaintRule` | GA（1.37） | 标记故障卡，驱逐或阻止新 Pod 使用 |
| 标准属性 `resource.kubernetes.io/numaNode` | GA（1.37） | 跨驱动按 NUMA 对齐 GPU 与网卡 |
| PodGroup 共享 ResourceClaim | Beta（1.37） | 成组调度的一组 Pod 共享设备 |

扩展资源映射是从 Device Plugin 迁移到 DRA 的关键：管理员在 `DeviceClass` 上写 `extendedResourceName: nvidia.com/gpu`，老的 Helm chart 不用改一行就能跑在 DRA 驱动上。可分区设备、可消耗容量、管理员访问等更细的能力还需要按版本开启特性门控，上生产前对照 [DRA 文档](https://kubernetes.io/docs/concepts/scheduling-eviction/dynamic-resource-allocation/) 确认。

::: tip 怎么选
新集群、需要按型号/显存精细申请、或要做多卡拓扑对齐时，直接上 DRA。存量集群继续用 Device Plugin 没有问题，GPU Operator 默认仍是这条路线；两者不要在同一批 GPU 上同时负责分配。
:::

## NVIDIA GPU Operator

一块 GPU 能被 Pod 用起来，节点上需要：内核驱动、NVIDIA Container Toolkit（让容器运行时能挂载 GPU）、Device Plugin 或 DRA 驱动、GPU Feature Discovery（打型号标签）、DCGM Exporter（导出监控指标），用 MIG 的话还要 MIG Manager。GPU Operator 把这些做成一组 DaemonSet，用一个 `ClusterPolicy` 统一管理版本和开关。

| 组件 | 作用 | 常见开关 |
| --- | --- | --- |
| driver | 以容器方式装内核驱动 | 节点已预装驱动时 `driver.enabled=false` |
| toolkit | 配置 containerd 的 nvidia 运行时与 CDI | `cdi.enabled=true` |
| device-plugin | 上报 `nvidia.com/gpu` | 改用 DRA 时 `devicePlugin.enabled=false` |
| gfd + NFD | 打 `nvidia.com/gpu.product` 等节点标签 | 默认开启 |
| dcgm-exporter | GPU 利用率、显存、温度、XID 错误指标 | 接 Prometheus 时开 `serviceMonitor` |
| mig-manager | 按节点标签重新切分 MIG | `mig.strategy=single` 或 `mixed` |

v26.x 还带了一个实验性的 `GPUCluster` CR，用来以 DRA 驱动为核心部署整套组件（`gpuCluster.deployCR=true` 且 `clusterPolicy.deployCR=false`），目前默认关闭。生产里更稳的组合是「GPU Operator 管驱动和工具包 + 单独安装 DRA 驱动」，见实验五。

## GPU 共享：时间片、MPS 与 MIG

| 方式 | 隔离程度 | 显存限制 | 适合 |
| --- | --- | --- | --- |
| 时间片 | 无：轮流占用 SM，一个进程 OOM 可能影响别人 | 无 | 开发环境、Notebook、低 QPS 推理 |
| MPS | 弱：并发执行，可限制线程占比 | 可按客户端限制 | 多个小推理进程想并发跑满卡 |
| MIG | 强：硬件切分 SM、显存、缓存 | 硬件固定 | 多租户、需要 QoS 保证（A100/H100/H200/B200 等） |
| DRA 共享 Claim | 取决于驱动配置的共享策略 | 取决于驱动 | 同一 Pod/同一任务内多个容器共用一卡 |

几个容易踩的点：

- 时间片只是让 Device Plugin 把一块卡宣告成 N 份，调度器以为有 N 块卡。Pod 申请 `nvidia.com/gpu: 2` 并不会得到两倍算力，所以配置里要开 `failRequestsGreaterThanOne`。
- MIG 规格名和卡型号有关：A100 40GB 是 `1g.5gb`、`3g.20gb`，A100/H100 80GB 是 `1g.10gb`、`3g.40gb`。先 `nvidia-smi mig -lgip` 看清楚再写配置。
- MIG 的 `single` 策略下资源名仍是 `nvidia.com/gpu`，老 YAML 不用改；`mixed` 策略下资源名变成 `nvidia.com/mig-1g.10gb`，可以在一台机器上混合多种规格。
- 用 NVIDIA DRA 驱动时，MIG 切片是 `mig.nvidia.com` 设备类，可以用 `matchAttribute: gpu.nvidia.com/parentUUID` 要求多个切片来自同一块物理卡。

## 训练与批处理：队列和成组

### Kueue：配额与排队

Kubernetes 原生调度是「来了就调度，调不上就 Pending」。GPU 集群里这会导致两个问题：资源被先到的任务零碎占满；一个大任务的一半 Pod 起来了，另一半永远等不到。Kueue 在 Pod 创建之前做准入：任务先挂起（`suspend: true`），配额够了整体放行，不够就整体排队。

| 对象 | 作用 |
| --- | --- |
| `ResourceFlavor` | 一类资源的「口味」，如 H100 节点池、Spot 节点池，可带节点标签和污点 |
| `ClusterQueue` | 集群级配额池，按 flavor 设置 `nominalQuota`，可借用、可抢占 |
| `LocalQueue` | 命名空间里的入口，用户的任务打标签 `kueue.x-k8s.io/queue-name` 指向它 |
| `Workload` | Kueue 为每个任务生成的内部对象，记录准入状态 |
| `Cohort` | 多个 ClusterQueue 之间互相借用闲置配额 |

Kueue 原生支持 batch Job、JobSet、LWS、RayJob/RayCluster/RayService、Kubeflow Trainer、Deployment、StatefulSet 和裸 Pod。v0.20 起不再提供 `v1beta1` API，老清单要先迁到 `v1beta2`。

Kueue 对 DRA 有四种记账方式：引用 ResourceClaimTemplate 按设备数计（需在 Kueue 配置里写 `deviceClassMappings`）、扩展资源按 `requests` 计（v0.19 起默认开启，无需映射）、按可分区设备的计数器计、按可消耗容量计（Alpha）。实验二用的是最省事的扩展资源方式。

### JobSet、LeaderWorkerSet 与 KubeRay

| 项目 | 描述什么 | 典型场景 |
| --- | --- | --- |
| JobSet | 一组 Job 作为整体，支持成功/失败策略、Headless 服务与稳定主机名 | PyTorch DDP、JAX 多主机训练 |
| LeaderWorkerSet（LWS） | 若干个「1 leader + N worker」的 Pod 组，组内整体创建、重建、滚动升级 | 单个模型跨多节点推理（张量并行 + 流水线并行） |
| KubeRay | `RayCluster` / `RayJob` / `RayService` 三个 CRD | Ray Data 批推理、Ray Train、Ray Serve |
| 原生 PodGroup | `scheduling.k8s.io` 的 Workload / PodGroup，调度器层面 all-or-nothing | v1.37 为 Beta，需显式开启 |

LWS 给每个 Pod 注入 `LWS_LEADER_ADDRESS`、`LWS_GROUP_SIZE`、`LWS_WORKER_INDEX` 三个环境变量，vLLM 多节点启动参数直接引用它们，见 `serving/vllm-lws-multinode.yaml`。`restartPolicy: RecreateGroupOnPodRestart` 保证组内任何一个 Pod 挂了整组重建，避免张量并行组残缺。

## LLM 推理：vLLM、推理网关与 llm-d

### vLLM 部署要点

vLLM 提供 OpenAI 兼容的 `/v1/completions`、`/v1/chat/completions` 接口，靠 PagedAttention 和连续批处理拿到高吞吐。上 Kubernetes 时注意：

- **权重缓存**：首次启动要从 Hugging Face 下载权重，几 GB 到几百 GB 不等。用 PVC 或节点本地缓存挂到 `HF_HOME`，`startupProbe` 给足时间，否则 kubelet 会在下载途中把容器杀掉。
- **共享内存**：张量并行靠 NCCL，需要把 `/dev/shm` 挂成 `medium: Memory` 的 emptyDir。
- **更新策略**：单卡服务用 `Recreate`，否则滚动更新时新 Pod 等不到 GPU。
- **扩缩容指标**：CPU 利用率对 GPU 推理没有意义。按 `vllm:num_requests_waiting`（排队数）或 KV cache 使用率做 KEDA/HPA。

### 为什么 Service 不够用

Service 背后是 kube-proxy 或网关做的 L4/L7 轮询，它不知道每个副本此刻排了多少请求、KV cache 还剩多少、有没有缓存住这段提示词的前缀。LLM 请求耗时差异很大，轮询的结果是尾延迟很差。

Gateway API Inference Extension（GIE）定义了 `InferencePool`：它像 Service 一样用标签选择一组 Pod，但多了一个 Endpoint Picker（EPP）。网关通过 Envoy ext-proc 协议把每个请求交给 EPP，EPP 根据模型服务器上报的指标挑出最合适的 Pod，网关再转发过去。

```mermaid
%% title: 推理网关一次请求的路由
flowchart TB
  client["客户端<br/>OpenAI API"]:::external --> gw["Gateway<br/>agentgateway"]:::frontend
  gw --> route["HTTPRoute<br/>backendRef: InferencePool"]:::messagebus
  route --> pool["InferencePool<br/>selector + targetPorts"]:::backend
  pool --> epp["EPP<br/>队列 · KV cache · 前缀"]:::security
  epp --> pod["选中的 vLLM Pod"]:::cloud
```

> 图：HTTPRoute 的后端从 Service 换成了 InferencePool；具体转发到哪个 Pod 由 EPP 决定，`failureMode: FailOpen` 时 EPP 不可用会退回网关自己的负载均衡。

GIE 的现状（v1.6）：

- `InferencePool` 在 v1.0 升为 `inference.networking.k8s.io/v1`，已 GA。v1.5 起 `endpointPickerRef` 变成可选。
- GIE 仓库只保留 API 和一个用于一致性测试的轻量 EPP；生产用的 EPP 是 llm-d router（`llm-d-router-endpoint-picker`）。
- 早期的 `InferenceModel`/`InferenceObjective` 不再属于 GIE 核心 API；请求优先级现在由 llm-d 的 `InferenceObjective`（`llm-d.ai/v1alpha2`）表达。
- 通过一致性测试的网关实现有 Istio、agentgateway、NGINX Gateway Fabric；llm-d 推荐 agentgateway，kgateway 方案已标记废弃。

### llm-d：推理网关之上的分布式推理栈

llm-d 由 Red Hat、Google Cloud、IBM Research、CoreWeave、NVIDIA 发起，2026 年 3 月进入 CNCF Sandbox，10 月发布 1.0。它以 vLLM（或 SGLang）为模型服务器、以 GIE 为路由接口，提供一组经过压测的「well-lit path」配方：

| 配方 | 解决什么 |
| --- | --- |
| Optimized Baseline | 前缀缓存感知 + 负载感知路由，多数场景的起点 |
| P/D 分离 | prefill 与 decode 分到不同副本，长提示词场景降低延迟 |
| Wide Expert Parallelism | DeepSeek、Kimi 这类 MoE 大模型跨多节点专家并行 |
| Tiered Prefix Cache | KV cache 分层卸载到 CPU 内存或磁盘，扩大缓存命中 |
| Flow Control / Workload Autoscaling | 按优先级和公平性排队，按 SLO 扩缩容 |

1.0 之后的重点是生产运维：配置 API 稳定为 v1、多租户 QoS、router 高可用、prefill/decode 成对滚动升级、会话感知路由。

## 动手实验

### 实验一：用模拟 GPU 走通 DRA

**目标**：在没有 GPU 的 kind 集群里，用 dra-example-driver 发布 8 块模拟 GPU，分别体验独占、共享、CEL 选择和优先级回退、扩展资源四种申请方式。

**环境**：Docker、kind v0.33+、kubectl、helm；清单位于 `labs/ai/gpu-workloads/`。

**步骤 1 · 创建集群并安装驱动**

```bash
cd labs/ai/gpu-workloads
./install.sh cluster
```

脚本创建一个 1 控制面 + 2 worker 的 v1.37 集群，然后从 `v0.5.0` 标签安装驱动，每个 worker 宣告 4 块 GPU，并把 `DeviceClass` 映射到扩展资源 `example.com/gpu`。

```bash
kubectl get deviceclass
kubectl get resourceslice -o custom-columns=NODE:.spec.nodeName,DRIVER:.spec.driver,DEVICES:.spec.devices[*].name
```

预期输出：

```text
NAME              AGE
gpu.example.com   1m

NODE             DRIVER            DEVICES
ai-lab-worker    gpu.example.com   gpu-0,gpu-1,gpu-2,gpu-3
ai-lab-worker2   gpu.example.com   gpu-0,gpu-1,gpu-2,gpu-3
```

每个 worker 的 kubelet 插件把本节点的设备写进一个 ResourceSlice，调度器之后就从这里挑设备。看一块设备的属性：

```bash
kubectl get resourceslice -o jsonpath='{.items[0].spec.devices[0]}' | jq
```

```json
{
  "attributes": {
    "driverVersion": { "version": "1.0.0" },
    "index": { "int": 0 },
    "model": { "string": "LATEST-GPU-MODEL" },
    "uuid": { "string": "gpu-18db0e85-..." }
  },
  "capacity": { "memory": { "value": "80Gi" } },
  "name": "gpu-0"
}
```

**步骤 2 · 每个 Pod 独占一块卡**

```yaml [dra/01-claim-template.yaml]
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: single-gpu
  namespace: dra-lab
spec:
  spec:
    devices:
      requests:
        - name: gpu
          exactly:
            deviceClassName: gpu.example.com
---
apiVersion: v1
kind: Pod
metadata:
  name: pod0
  namespace: dra-lab
spec:
  containers:
    - name: ctr
      image: ubuntu:24.04
      command: ["bash", "-c"]
      args: ["env | grep GPU_DEVICE; trap 'exit 0' TERM; sleep 9999 & wait"]
      resources:
        claims:
          - name: gpu
  resourceClaims:
    - name: gpu
      resourceClaimTemplateName: single-gpu
# pod1 与 pod0 相同，完整文件见 labs
```

```bash
kubectl apply -f dra/01-claim-template.yaml
kubectl -n dra-lab wait --for=condition=Ready pod --all --timeout=2m
kubectl -n dra-lab get resourceclaim
```

预期输出：

```text
NAME             STATE                AGE
pod0-gpu-x7k2p   allocated,reserved   20s
pod1-gpu-m9q4d   allocated,reserved   20s
```

```bash
kubectl -n dra-lab logs pod0
kubectl -n dra-lab logs pod1
```

```text
GPU_DEVICE_0=gpu-2
GPU_DEVICE_0=gpu-0
```

模板为每个 Pod 生成了一个独立的 ResourceClaim，所以两个 Pod 拿到的是不同的卡（具体编号因调度结果而异）。示例驱动通过 CDI 把 `GPU_DEVICE_*` 环境变量注入容器，真实驱动注入的是 `/dev/nvidia*` 设备节点和驱动库。

**步骤 3 · 两个 Pod 共享一块卡**

```bash
kubectl apply -f dra/02-shared-claim.yaml
kubectl -n dra-lab wait --for=condition=Ready pod/shared-a pod/shared-b --timeout=2m
kubectl -n dra-lab logs shared-a
kubectl -n dra-lab logs shared-b
```

预期两个 Pod 输出同一块卡：

```text
GPU_DEVICE_0=gpu-5
GPU_DEVICE_0=gpu-5
```

```bash
kubectl -n dra-lab get resourceclaim shared-gpu -o jsonpath='{.status.reservedFor[*].name}'
```

```text
shared-a shared-b
```

显式创建的 `ResourceClaim` 可以被多个 Pod 引用，`status.reservedFor` 记录了谁在用它。这两个 Pod 一定会被调度到同一个节点。

**步骤 4 · CEL 选择器与优先级回退**

```yaml [dra/03-cel-and-priority.yaml]
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: prefer-big-gpu
  namespace: dra-lab
spec:
  spec:
    devices:
      requests:
        - name: gpu
          firstAvailable:
            - name: bleeding-edge
              deviceClassName: gpu.example.com
              selectors:
                - cel:
                    expression: "device.attributes['gpu.example.com'].model == 'BLEEDING-EDGE-GPU'"
            - name: huge-memory
              deviceClassName: gpu.example.com
              selectors:
                - cel:
                    expression: "device.capacity['gpu.example.com'].memory.compareTo(quantity('1Ti')) >= 0"
            - name: any-gpu
              deviceClassName: gpu.example.com
```

```bash
kubectl apply -f dra/03-cel-and-priority.yaml
kubectl -n dra-lab wait --for=condition=Ready pod/priority-demo --timeout=2m
kubectl -n dra-lab get resourceclaim -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.allocation.devices.results[*].request}{"\n"}{end}' | grep priority
```

预期输出：

```text
priority-demo-gpu-5xk8w   gpu/any-gpu
```

前两个子请求没有设备能满足（模拟卡型号是 `LATEST-GPU-MODEL`、显存 80Gi），调度器按顺序退到第三个。生产里这就是「优先 H200，没有就 H100，再没有就 A100」的写法。

**步骤 5 · 扩展资源写法**

```bash
kubectl apply -f dra/04-extended-resource.yaml
kubectl -n dra-lab wait --for=condition=Ready pod/extended-demo --timeout=2m
kubectl -n dra-lab logs extended-demo
kubectl -n dra-lab get pod extended-demo -o jsonpath='{.status.extendedResourceClaimStatus}' | jq
```

Pod 里只写了 `limits: example.com/gpu: 1`，调度器发现 `gpu.example.com` 这个 DeviceClass 声明了 `extendedResourceName: example.com/gpu`，自动生成 ResourceClaim 并记录在 Pod 的 `status.extendedResourceClaimStatus` 里。这就是存量 chart 无改动迁移到 DRA 的方式。

**验证**

```bash
./verify.sh
```

`dra-lab` 下 6 个 Pod 全部 Running，每个 Pod 的日志里都有 `GPU_DEVICE_*`，ResourceClaim 状态都是 `allocated,reserved`。

**故障演练 · 设备不够**

前面的步骤已经占用了 5 块卡（pod0、pod1、共享卡、priority-demo、extended-demo），集群还剩 3 块。再起一个 6 副本、每副本 1 块卡的 Deployment：

```bash
kubectl apply -f dra/05-too-many.yaml
kubectl -n dra-lab get pod -l app=gpu-hog
```

```text
NAME                       READY   STATUS    AGE
gpu-hog-5f8c7d9b6-2kq7x    1/1     Running   15s
gpu-hog-5f8c7d9b6-8mz4p    1/1     Running   15s
gpu-hog-5f8c7d9b6-c9t2w    1/1     Running   15s
gpu-hog-5f8c7d9b6-hx4rn    0/1     Pending   15s
gpu-hog-5f8c7d9b6-q7l2v    0/1     Pending   15s
gpu-hog-5f8c7d9b6-wd8js    0/1     Pending   15s
```

```bash
kubectl -n dra-lab describe pod $(kubectl -n dra-lab get pod -l app=gpu-hog --field-selector=status.phase=Pending -o name | head -1) | tail -4
```

多出来的 Pod 停在 Pending，事件里能看到类似 `cannot allocate all claims` 的原因。这正是下一个实验要用 Kueue 解决的问题：与其让 Pod 卡在调度器里，不如在准入阶段就排队。

**清理**

```bash
kubectl delete namespace dra-lab
```

### 实验二：用 Kueue 给 GPU 做配额与排队

**目标**：集群有 8 块模拟 GPU，但 `team-a` 的配额只有 4 块。连续提交 3 个各需 2 块卡的任务，观察第 3 个在 Kueue 里排队，前面的任务结束后自动放行；再用同一个队列跑 JobSet 和 RayJob。

**环境**：完成实验一的集群（驱动已映射扩展资源 `example.com/gpu`）。

**步骤 1 · 安装控制器**

```bash
./install.sh batch
```

```bash
kubectl get deploy -A | grep -E 'kueue|jobset|lws|kuberay'
```

预期输出：

```text
jobset-system    jobset-controller-manager   1/1   1   1   1m
kuberay-system   kuberay-operator            1/1   1   1   1m
kueue-system     kueue-controller-manager    1/1   1   1   1m
lws-system       lws-controller-manager      1/1   1   1   1m
```

**步骤 2 · 创建队列**

```yaml [kueue/01-queues.yaml]
apiVersion: kueue.x-k8s.io/v1beta2
kind: ResourceFlavor
metadata:
  name: mock-gpu
---
apiVersion: kueue.x-k8s.io/v1beta2
kind: ClusterQueue
metadata:
  name: gpu-cq
spec:
  namespaceSelector: {}
  queueingStrategy: BestEffortFIFO
  resourceGroups:
    - coveredResources: ["cpu", "memory", "example.com/gpu"]
      flavors:
        - name: mock-gpu
          resources:
            - name: "cpu"
              nominalQuota: 8
            - name: "memory"
              nominalQuota: 16Gi
            - name: "example.com/gpu"
              nominalQuota: 4
---
apiVersion: kueue.x-k8s.io/v1beta2
kind: LocalQueue
metadata:
  name: gpu-queue
  namespace: team-a
spec:
  clusterQueue: gpu-cq
```

```bash
kubectl apply -f kueue/01-queues.yaml
kubectl get clusterqueue gpu-cq
```

```text
NAME     COHORT   PENDING WORKLOADS
gpu-cq            0
```

**步骤 3 · 连续提交 3 个 GPU 任务**

```bash
for i in 1 2 3; do kubectl create -f kueue/02-gpu-job.yaml; done
kubectl -n team-a get workloads
```

预期输出：

```text
NAME                    QUEUE       RESERVED IN   ADMITTED   FINISHED   AGE
job-train-4kq8x-1a2b3   gpu-queue   gpu-cq        True                  5s
job-train-9mzpl-4c5d6   gpu-queue   gpu-cq        True                  5s
job-train-tw7rn-7e8f9   gpu-queue                                       5s
```

```bash
kubectl -n team-a get job
kubectl get clusterqueue gpu-cq -o jsonpath='{.status.pendingWorkloads}'
```

前两个 Job 各用 2 块卡，正好用满 4 块配额；第三个 Job 仍处于 `suspend: true`，一个 Pod 都没有创建，所以它不会去抢调度器里的设备。约 2 分钟后前两个 Job 完成，第三个自动被准入并开始运行。

**步骤 4 · JobSet 与 RayJob 走同一个队列**

```bash
kubectl apply -f kueue/03-jobset.yaml
kubectl apply -f kueue/04-rayjob.yaml
kubectl -n team-a get workloads
kubectl -n team-a get jobset,rayjob
```

JobSet 的 2 个 worker 作为一个 Workload 整体申请 2 块卡；RayJob 申请的是 CPU 和内存。两者和普通 Job 共用 `gpu-cq` 的配额，配额不够时整体等待，不会出现「worker 起了一半」的情况。

```bash
kubectl -n team-a logs -l job-name=pytorch-demo-workers-0 --prefix
kubectl -n team-a get rayjob ray-pi -o jsonpath='{.status.jobStatus}'
```

预期 JobSet 每个 worker 打印自己的 rank 和 `GPU_DEVICE_*`；RayJob 最终状态为 `SUCCEEDED`，日志里有 `pi ~= 3.14...`。

**故障演练 · 超配额的任务**

把 `02-gpu-job.yaml` 的 `parallelism` 和 `completions` 改成 6 再提交一次。6 块卡超过了 ClusterQueue 的 4 块配额，Workload 会一直停在未准入状态：

```bash
kubectl -n team-a describe workload $(kubectl -n team-a get workload -o name | tail -1 | cut -d/ -f2) | grep -A3 Conditions
```

条件里会写明 `insufficient quota for example.com/gpu`。解决办法是调大配额、拆小任务，或者用 `Cohort` 从别的队列借用。

**清理**

```bash
kubectl delete namespace team-a
kubectl delete clusterqueue gpu-cq
kubectl delete resourceflavor mock-gpu
```

### 实验三：推理网关与 Endpoint Picker

**目标**：用 3 个 llm-d-inference-sim 副本模拟 vLLM，部署 InferencePool + EPP + agentgateway，从网关发 OpenAI 请求，观察 EPP 如何分配请求。全程不需要 GPU。

**环境**：实验一的集群即可（与 DRA 无关）。

**步骤 1 · 安装 CRD、网关、模型服务和 router**

```bash
./install.sh infer
```

脚本依次安装 Gateway API v1.7.0 和 Inference Extension v1.6.2 的 CRD、开启推理扩展的 agentgateway、3 个模拟模型服务器，然后用 `llm-d-router-gateway` chart 创建名为 `qwen` 的 InferencePool 和 EPP，最后创建 Gateway 与 HTTPRoute。

```bash
kubectl -n ai-infer get pod
kubectl -n ai-infer get inferencepool qwen -o yaml | sed -n '/^spec:/,/^status:/p'
```

预期输出（节选）：

```text
NAME                        READY   STATUS    AGE
qwen-epp-6d8f7c9b5-q2l7k    1/1     Running   1m
qwen-sim-7c5d8b6f4-4hx9p    1/1     Running   1m
qwen-sim-7c5d8b6f4-8jz2m    1/1     Running   1m
qwen-sim-7c5d8b6f4-wq5rt    1/1     Running   1m
```

```yaml
spec:
  appProtocol: http
  endpointPickerRef:
    failureMode: FailOpen
    name: qwen-epp
    port:
      number: 9002
  selector:
    matchLabels:
      app: qwen-sim
  targetPorts:
  - number: 8000
```

**步骤 2 · 路由到 InferencePool**

```yaml [inference-gateway/httproute.yaml]
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: qwen
  namespace: ai-infer
spec:
  parentRefs:
    - name: inference-gateway
  rules:
    - matches:
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - group: inference.networking.k8s.io
          kind: InferencePool
          name: qwen
      timeouts:
        request: 300s
```

```bash
kubectl -n ai-infer get httproute qwen -o jsonpath='{range .status.parents[*].conditions[*]}{.type}={.status} {end}'
```

```text
Accepted=True ResolvedRefs=True
```

`ResolvedRefs=True` 说明网关认出了 `InferencePool` 这种后端；如果是 `False`，多半是网关没有开推理扩展或 CRD 版本不对。

**步骤 3 · 发请求**

kind 没有 LoadBalancer，用 port-forward 访问网关：

```bash
GW_SVC=$(kubectl -n ai-infer get svc -l gateway.networking.k8s.io/gateway-name=inference-gateway -o jsonpath='{.items[0].metadata.name}')
kubectl -n ai-infer port-forward svc/$GW_SVC 8080:80 >/dev/null &
```

```bash
curl -s http://127.0.0.1:8080/v1/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"Qwen/Qwen3-32B","prompt":"用一句话解释 DRA","max_tokens":30}' | jq '.choices[0].text, .usage'
```

预期返回一段随机文本和 token 用量（模拟器的 `random` 模式）：

```json
"Today is a nice sunny day."
{
  "prompt_tokens": 9,
  "completion_tokens": 7,
  "total_tokens": 16
}
```

**步骤 4 · 观察 EPP 的选择**

并发打一批请求，每个模拟副本最多同时处理 4 个（`--max-num-seqs=4`），EPP 会把新请求导向排队少的副本：

```bash
seq 1 60 | xargs -P 20 -I{} curl -s -o /dev/null http://127.0.0.1:8080/v1/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"Qwen/Qwen3-32B","prompt":"hello {}","max_tokens":50}'
```

模拟器镜像是 distroless，没有 shell，用一个临时 curl Pod 逐个读取副本的 `/metrics`：

```bash
IPS=$(kubectl -n ai-infer get pod -l app=qwen-sim -o jsonpath='{.items[*].status.podIP}')
kubectl -n ai-infer run metrics-probe --rm -i --restart=Never --image=curlimages/curl -- sh -c \
  "for ip in $IPS; do printf '%s ' \$ip; curl -s \$ip:8000/metrics | grep '^vllm:request_success_total' | awk '{s+=\$2} END {print s}'; done"
```

三个副本完成的请求数应当接近。再看 EPP 日志里的打分记录：

```bash
kubectl -n ai-infer logs deploy/qwen-epp | grep -i -m5 "picked\|scor"
```

::: warning 模拟器的边界
llm-d-inference-sim 会按 vLLM 的格式上报队列和 KV cache 指标，适合验证路由链路；但它不产生真实的前缀缓存命中，看不出前缀感知路由的收益。性能结论要在真实 vLLM 上测。
:::

**故障演练 · EPP 挂掉**

```bash
kubectl -n ai-infer scale deploy/qwen-epp --replicas=0
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8080/v1/completions \
  -H 'Content-Type: application/json' -d '{"model":"Qwen/Qwen3-32B","prompt":"hi","max_tokens":5}'
kubectl -n ai-infer scale deploy/qwen-epp --replicas=1
```

`failureMode: FailOpen` 时请求仍返回 200，由网关自己选后端；改成 `FailClose` 再试一次，请求会失败。生产里 EPP 要至少 2 副本，并且明确选择失败模式。

**清理**

```bash
helm -n ai-infer uninstall qwen
kubectl delete namespace ai-infer
```

### 实验四：GPU Operator、时间片与 MIG（需要 GPU）

**目标**：在真实 NVIDIA GPU 节点上装好 GPU Operator，跑通 CUDA 冒烟测试，再开启 4 倍时间片，让 4 个 Pod 共享一块卡。

**环境**：至少 1 个 NVIDIA GPU 节点（T4、L4、A10、A100 等）的 v1.35+ 集群，节点系统在 GPU Operator 支持列表里；清单位于 `labs/ai/gpu-workloads/gpu-operator/`。

**步骤 1 · 安装**

```bash
helm repo add nvidia https://helm.ngc.nvidia.com/nvidia
helm repo update
```

```bash
kubectl create namespace gpu-operator
kubectl label --overwrite namespace gpu-operator pod-security.kubernetes.io/enforce=privileged
kubectl apply -f gpu-operator/time-slicing-config.yaml
```

```bash
helm install gpu-operator nvidia/gpu-operator \
  --namespace gpu-operator --version v26.7.3 \
  -f gpu-operator/values.yaml --wait --timeout 15m
```

驱动容器要编译或加载内核模块，第一次安装通常 5 到 10 分钟。

```bash
kubectl -n gpu-operator get pod
```

预期输出（节选）：

```text
gpu-feature-discovery-xxxxx                 1/1   Running     0   6m
gpu-operator-xxxxxxxxxx-xxxxx               1/1   Running     0   7m
nvidia-container-toolkit-daemonset-xxxxx    1/1   Running     0   6m
nvidia-cuda-validator-xxxxx                 0/1   Completed   0   5m
nvidia-dcgm-exporter-xxxxx                  1/1   Running     0   5m
nvidia-device-plugin-daemonset-xxxxx        1/1   Running     0   5m
nvidia-driver-daemonset-xxxxx               1/1   Running     0   7m
nvidia-operator-validator-xxxxx             1/1   Running     0   6m
```

**步骤 2 · 冒烟测试**

```bash
kubectl apply -f gpu-operator/gpu-smoke-test.yaml
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/cuda-vectoradd --timeout=5m
kubectl logs cuda-vectoradd
```

```text
[Vector addition of 50000 elements]
...
Test PASSED
Done
```

**步骤 3 · 确认时间片生效**

`values.yaml` 已经让 Device Plugin 读取 `time-slicing-config`，每块卡宣告为 4 份：

```bash
kubectl get node -o custom-columns='NAME:.metadata.name,GPU:.status.allocatable.nvidia\.com/gpu,PRODUCT:.metadata.labels.nvidia\.com/gpu\.product,REPLICAS:.metadata.labels.nvidia\.com/gpu\.replicas'
```

```text
NAME         GPU   PRODUCT          REPLICAS
gpu-node-1   4     Tesla-T4-SHARED  4
```

```bash
kubectl apply -f gpu-operator/time-slicing-test.yaml
kubectl get pod -l app=time-slicing-test -o wide
```

单卡节点上 4 个副本全部 Running。进任意一个节点上的驱动容器执行 `nvidia-smi`，能看到 4 个进程共用同一块卡。

**步骤 4 · 切换到 MIG（A100/H100 等）**

只想给部分节点开时间片、部分节点用 MIG 时，用节点标签分别选择配置。MIG 由 MIG Manager 根据 `nvidia.com/mig.config` 标签重新切分，切分期间该节点上的 GPU Pod 会被驱逐：

```bash
kubectl label node gpu-node-2 nvidia.com/mig.config=all-1g.10gb --overwrite
kubectl get node gpu-node-2 -o jsonpath='{.metadata.labels.nvidia\.com/mig\.config\.state}'
```

状态从 `pending` 变成 `success` 后，`single` 策略下该节点的 `nvidia.com/gpu` 数量变为 7（一块 80GB 卡切成 7 个 `1g.10gb`）。

**清理**

```bash
kubectl delete -f gpu-operator/time-slicing-test.yaml -f gpu-operator/gpu-smoke-test.yaml
```

### 实验五：NVIDIA DRA 驱动（需要 GPU）

**目标**：在 GPU Operator 的基础上，把 GPU 分配交给 DRA 驱动，用显存条件申请 GPU，并让一个 Pod 里两个容器共享同一块卡。

**环境**：实验四的集群，v1.34.2+（扩展资源映射需要 v1.36+）。

**步骤 1 · 关闭 Device Plugin 的 GPU 分配**

DRA 驱动和 Device Plugin 不能同时分配同一批 GPU。按 NVIDIA 文档给 GPU 节点打标签，让驱动管理器在重启驱动时一并驱逐 DRA 插件：

```bash
kubectl label node gpu-node-1 nvidia.com/dra-kubelet-plugin=true
```

```bash
helm upgrade gpu-operator nvidia/gpu-operator \
  --namespace gpu-operator --version v26.7.3 \
  -f gpu-operator/values.yaml \
  --set devicePlugin.enabled=false \
  --set 'driver.manager.env[0].name=NODE_LABEL_FOR_GPU_POD_EVICTION' \
  --set 'driver.manager.env[0].value=nvidia.com/dra-kubelet-plugin'
```

**步骤 2 · 安装 DRA 驱动**

```bash
helm install dra-driver-nvidia-gpu oci://registry.k8s.io/dra-driver-nvidia/charts/dra-driver-nvidia-gpu \
  --version 0.5.1 \
  --namespace dra-driver-nvidia-gpu --create-namespace \
  --set gpuResourcesEnabledOverride=true \
  --set nvidiaDriverRoot=/run/nvidia/driver \
  --set 'kubeletPlugin.nodeSelector.nvidia\.com/dra-kubelet-plugin=true'
```

`nvidiaDriverRoot=/run/nvidia/driver` 对应 GPU Operator 以容器方式安装的驱动；节点预装驱动时去掉这一项。

```bash
kubectl get deviceclass
kubectl get resourceslice -o wide
```

预期输出（节选）：

```text
NAME                                        AGE
compute-domain-daemon.nvidia.com            1m
compute-domain-default-channel.nvidia.com   1m
gpu.nvidia.com                              1m
mig.nvidia.com                              1m
vfio.gpu.nvidia.com                         1m
```

**步骤 3 · 按显存申请并共享**

```bash
kubectl apply -f nvidia-dra/gpu-claim.yaml
kubectl -n nv-dra-lab wait --for=condition=Ready pod/two-containers-one-gpu --timeout=3m
kubectl -n nv-dra-lab logs two-containers-one-gpu -c ctr0
kubectl -n nv-dra-lab logs two-containers-one-gpu -c ctr1
```

两个容器打印的 `GPU 0: ... (UUID: GPU-...)` 完全一致。如果节点上没有 ≥40Gi 显存的卡，Pod 会 Pending，把 CEL 里的 `40Gi` 改小即可。MIG 节点可以继续试 `nvidia-dra/mig-claim.yaml`。

**清理**

```bash
kubectl delete namespace nv-dra-lab
```

### 实验六：vLLM 推理服务（需要 GPU）

**目标**：用一块 ≥16GB 显存的卡部署 Qwen3-0.6B，验证 OpenAI 兼容接口。

```bash
kubectl apply -f serving/vllm-qwen3.yaml
kubectl -n llm rollout status deploy/qwen3 --timeout=20m
```

```bash
kubectl -n llm port-forward svc/qwen3 8000:8000 >/dev/null &
curl -s http://127.0.0.1:8000/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{"model":"Qwen/Qwen3-0.6B","messages":[{"role":"user","content":"Kubernetes 的 DRA 是什么？"}],"max_tokens":64}' | jq -r '.choices[0].message.content'
```

```bash
curl -s http://127.0.0.1:8000/metrics | grep -E '^vllm:(num_requests_running|num_requests_waiting|kv_cache_usage_perc)'
```

这三个指标就是 EPP 打分和 KEDA 扩缩容用的信号。要把它接进实验三的推理网关，只需把 `router-values.yaml` 的 `matchLabels` 改成 `app: qwen3`，`targetPorts` 保持 8000。

单卡放不下的模型（如 235B MoE）用 `serving/vllm-lws-multinode.yaml`：LWS 一组 2 个 Pod、每个 Pod 8 块卡，张量并行 8、流水线并行 2。这类部署还需要 RDMA 网络和拓扑感知调度，建议直接参考 llm-d 的 Wide EP 配方。

**清理**

```bash
kubectl delete namespace llm
```

## 常见问题与排错

| 现象 | 常见原因 | 定位与处理 |
| --- | --- | --- |
| `kubectl get resourceslice` 为空 | DRA 驱动 kubelet 插件没起来，或节点没有匹配的 nodeSelector | `kubectl -n <驱动命名空间> get pod -o wide`，看插件日志 |
| Pod Pending，事件 `cannot allocate all claims` | 设备不够，或 CEL 条件没有设备满足 | `kubectl get resourceslice -o yaml` 对照属性名；先去掉选择器试 |
| CEL 报 `no such key` | 属性名写错，或少了驱动域名前缀 | 属性写成 `device.attributes['gpu.nvidia.com'].productName` |
| 容器里没有 GPU | 运行时没开 CDI，或驱动根目录配置错 | 查 containerd 配置 `enable_cdi`，查 `nvidiaDriverRoot` |
| GPU Operator 驱动 Pod CrashLoop | 内核头文件缺失、Secure Boot、已预装驱动冲突 | 看 `nvidia-driver-daemonset` 日志；预装驱动时 `driver.enabled=false` |
| 时间片后 `nvidia.com/gpu` 数量没变 | ConfigMap 名或 key 与 values 不一致 | `kubectl -n gpu-operator logs ds/nvidia-device-plugin-daemonset` |
| MIG 状态停在 `pending` | 节点上还有 GPU 进程，MIG Manager 等待驱逐 | 查 `nvidia-mig-manager` 日志，确认相关 Pod 已删除 |
| Kueue 任务一直不准入 | LocalQueue 不存在、资源名不在 `coveredResources`、超配额 | `kubectl describe workload`，看 `QuotaReserved` 条件 |
| HTTPRoute `ResolvedRefs=False` | 网关没开推理扩展，或 InferencePool CRD 缺失 | 确认 agentgateway `inferenceExtension.enabled=true`、GIE CRD 已装 |
| 推理请求 503 | EPP 不可用且 `FailClose`，或模型服务未就绪 | 看 EPP 日志与模型 Pod 的 `/health` |
| vLLM 启动后被杀 | 下载权重超过探针时间，或显存 OOM | 加大 `startupProbe.failureThreshold`；降低 `--gpu-memory-utilization` 或 `--max-model-len` |

## 进阶挑战

1. 在实验一的 kind 集群里用 `scheduling.k8s.io/v1beta1` 的 `PodGroup` 做成组调度：两个 Pod 共享一个 ResourceClaim，`minCount: 2`，观察只起一个 Pod 时的行为（kind 配置已开启所需门控）。
2. 给实验二加一个 `Cohort`，让 `team-b` 的空闲配额可以借给 `team-a`，再配置抢占策略。
3. 按 Kueue 文档配置 `deviceClassMappings`，改用 ResourceClaimTemplate 路径记账，对比与扩展资源路径的差异。
4. 在实验三里部署两个 InferencePool（两个模型），用 HTTPRoute 按请求头 `X-Gateway-Base-Model-Name` 分流。
5. 给 vLLM 配 KEDA，按 `vllm:num_requests_waiting` 扩缩容，并接入 [Prometheus 监控](../platform/prometheus-stack) 的 DCGM 面板。

## 小结

- Device Plugin 只能「数数」，DRA 能「按属性挑」。v1.37 里 DRA 核心、优先级列表、扩展资源映射、设备污点都已 GA，新集群可以直接以 DRA 为主。
- GPU Operator 负责把驱动、工具包、插件、监控装齐；GPU 共享按隔离需求在时间片、MPS、MIG 之间选。
- GPU 任务要在准入阶段排队：Kueue 管配额，JobSet、LWS、KubeRay 描述成组的任务形态。
- LLM 推理的负载均衡要看模型服务器的状态：InferencePool + EPP 是标准接口，llm-d 在此之上提供经过压测的生产配方。

## 延伸阅读

- [Serverless 与 AI/数据栈](serverless-ai-stack)
- [调度策略](../platform/scheduling-policy)
- [Gateway API](gateway-api)
- [Dynamic Resource Allocation 官方文档](https://kubernetes.io/docs/concepts/scheduling-eviction/dynamic-resource-allocation/)
- [Kubernetes v1.37：DRA 新进展](https://kubernetes.io/zh-cn/blog/2026/09/03/kubernetes-v1-37-dra-updates/)
- [NVIDIA GPU Operator 文档](https://docs.nvidia.com/datacenter/cloud-native/gpu-operator/latest/)
- [DRA Driver for NVIDIA GPUs](https://dra-driver-nvidia-gpu.sigs.k8s.io/)
- [Kueue](https://kueue.sigs.k8s.io/) · [JobSet](https://jobset.sigs.k8s.io/) · [LeaderWorkerSet](https://lws.sigs.k8s.io/) · [KubeRay](https://docs.ray.io/en/latest/cluster/kubernetes/index.html)
- [vLLM 文档](https://docs.vllm.ai/)
- [Gateway API Inference Extension](https://gateway-api-inference-extension.sigs.k8s.io/)
- [llm-d](https://llm-d.ai/)
