# AI/GPU 工作负载实验

对应文章：[AI/GPU 工作负载：DRA、GPU Operator、Kueue 与 LLM 推理](/tech/ai-gpu)

前三组实验在一台装了 Docker 的笔记本上就能跑（kind + 模拟 GPU + 推理模拟器），不需要真 GPU；`gpu-operator/`、`nvidia-dra/`、`serving/` 需要 NVIDIA GPU 节点。

```bash
./install.sh cluster   # kind v1.37 + dra-example-driver
./install.sh batch     # Kueue / JobSet / LWS / KubeRay
./install.sh infer     # Gateway API Inference Extension + agentgateway + llm-d router
./verify.sh
```

组件版本统一写在 [`versions.env`](versions.env)。

| 文件 | 用途 | 需要 GPU |
| --- | --- | --- |
| `cluster/kind-dra.yaml` | kind 集群：1 控制面 + 2 worker，开启 CDI | 否 |
| `dra/01-claim-template.yaml` | ResourceClaimTemplate：每个 Pod 独占 1 块卡 | 否 |
| `dra/02-shared-claim.yaml` | ResourceClaim：两个 Pod 共享同一块卡 | 否 |
| `dra/03-cel-and-priority.yaml` | CEL 选择器 + `firstAvailable` 优先级回退 | 否 |
| `dra/04-extended-resource.yaml` | 传统 `limits` 写法走 DRA 分配 | 否 |
| `dra/05-too-many.yaml` | 故障演练：申请超过剩余设备数 | 否 |
| `kueue/01-queues.yaml` | ResourceFlavor / ClusterQueue / LocalQueue，GPU 配额 4 | 否 |
| `kueue/02-gpu-job.yaml` | 2 GPU 的 Job，连续提交观察排队 | 否 |
| `kueue/03-jobset.yaml` | JobSet 分布式训练骨架 | 否 |
| `kueue/04-rayjob.yaml` | KubeRay RayJob，经 Kueue 准入 | 否 |
| `inference-gateway/model-servers.yaml` | 3 副本 llm-d-inference-sim | 否 |
| `inference-gateway/router-values.yaml` | llm-d router：InferencePool + EPP | 否 |
| `inference-gateway/gateway.yaml` | agentgateway 推理网关 | 否 |
| `inference-gateway/httproute.yaml` | HTTPRoute → InferencePool | 否 |
| `gpu-operator/values.yaml` | GPU Operator Helm values | 是 |
| `gpu-operator/time-slicing-config.yaml` | 时间片共享：1 卡宣告为 4 | 是 |
| `gpu-operator/gpu-smoke-test.yaml` | CUDA vectorAdd 冒烟测试 | 是 |
| `gpu-operator/time-slicing-test.yaml` | 4 副本共享 1 卡 | 是 |
| `nvidia-dra/gpu-claim.yaml` | NVIDIA DRA：两容器共享一卡 + 显存筛选 | 是 |
| `nvidia-dra/mig-claim.yaml` | NVIDIA DRA：同卡两个 MIG 切片 | 是（MIG） |
| `serving/vllm-qwen3.yaml` | 单卡 vLLM 推理服务 | 是 |
| `serving/vllm-lws-multinode.yaml` | LWS 多节点 vLLM（TP8 × PP2） | 是（16 卡） |

清理：

```bash
./cleanup.sh          # 只删实验命名空间
./cleanup.sh --all    # 删除整个 kind 集群
```
