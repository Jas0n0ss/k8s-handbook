---
level: "L4 · 实战"
difficulty: "进阶"
duration: "90 分钟"
prereq: "Helm、Ingress、PVC；GPU 推理需先装 GPU Operator"
---

# AI 与自动化：Ollama、Open WebUI、n8n 与 LLM 应用栈

> 本地大模型、自动化工作流和 LLM 应用平台是 Homelab 里最吃资源、也最容易「装完就放着」的一类。这一章先把推理引擎和界面跑通，再加上工作流引擎、网页变更监控，最后给出 Dify 与 Langfuse 这套完整的 LLM 应用栈。

```mermaid
%% title: 本地 AI 与自动化链路
flowchart TB
  user("浏览器 / 手机"):::external --> ui("Open WebUI<br/>chat.home.arpa"):::frontend
  ui -->|"OpenAI 兼容 API"| llm("Ollama<br/>qwen3:4b"):::backend
  flow("n8n<br/>Webhook / 定时"):::messagebus -->|"HTTP 调用"| llm
  flow -->|"发通知"| notify("邮件 / 飞书 / Telegram"):::external
  watch("changedetection.io<br/>Playwright"):::security -->|"变更"| flow
  dify("Dify<br/>工作流 / Agent"):::backend -->|"调用"| llm
  dify -->|"Trace"| langfuse("Langfuse<br/>Token / 延迟"):::database
```

> 图：模型与界面是基础层，n8n 与 Dify 是编排层，changedetection 提供事件源，Langfuse 负责观测。

## 你将学到

- 用 Ollama 在一张 GPU 或纯 CPU 上跑起 `qwen3:4b`，并知道 4B/8B/14B 的内存边界
- 用 Open WebUI 接上 Ollama，得到多用户、带 RAG 的聊天界面
- 用 n8n 把「定时任务 → 调模型 → 发通知」串成一条工作流
- 用 changedetection.io + Playwright 监控需要 JS 渲染的页面
- 判断什么时候值得上 Dify / Langfuse，以及它们各自需要哪些前置组件

## 选型与资源

| 项目 | 作用 | 最低资源 | 数据 | 备注 |
| --- | --- | --- | --- | --- |
| Ollama | 本地模型推理，OpenAI 兼容 API | CPU 4 核 / 8 GB；GPU 8 GB 显存 | 模型 5–30 GB | CPU 跑 4B 可用，8B 以上建议 GPU |
| Open WebUI | 类 ChatGPT 界面、多用户、RAG | 512 MB / 1 核 | 5 GB | 可接 Ollama、OpenAI 或任意兼容 API |
| n8n | 节点式自动化，Webhook / 定时 / 400+ 集成 | 512 MB / 1 核 | SQLite 或 PostgreSQL | 单副本用 SQLite，多副本必须 PostgreSQL |
| changedetection.io | 网页变更监控，自带 Playwright | 1 GB / 1 核 | 4 GB | 浏览器渲染需要 sidecar，内存比想象中高 |
| Dify | 可视化 LLM 工作流、Agent、RAG | 4 核 / 8 GB | PostgreSQL + 向量库 | 组件多，起步就是一套小平台 |
| Langfuse | LLM Trace、Token 与成本分析 | 4 核 / 8 GB | PostgreSQL + ClickHouse + S3 | 需要 ClickHouse Operator |

## 实验一：Ollama + Open WebUI

**目标**：在 `ai` 命名空间跑起 Ollama，拉到 `qwen3:4b`，再用 Open WebUI 通过 `chat.home.arpa` 访问；删除 Pod 后模型不重新下载。

**环境**：任一 K8s 集群；有 NVIDIA GPU 时先完成 [AI/GPU 工作负载](/tech/ai-gpu) 的 GPU Operator；清单位于 [`labs/homelab/ai/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/homelab/ai)。

**步骤 1 · 安装 Ollama**

```bash
helm repo add ollama https://otwld.github.io/ollama-helm/
helm repo update ollama
helm install ollama ollama/ollama --version 1.96.0 \
  -n ai --create-namespace \
  -f labs/homelab/ai/ollama-values.yaml
```

```yaml [labs/homelab/ai/ollama-values.yaml]
ollama:
  gpu:
    enabled: false
    type: nvidia
    number: 1
  models:
    pull:
      - qwen3:4b
persistentVolume:
  enabled: true
  size: 30Gi
resources:
  requests:
    cpu: "1"
    memory: 4Gi
  limits:
    memory: 10Gi
```

这里关闭了 GPU：`qwen3:4b` 在 4 核 CPU 上能跑，只是首 token 慢。有 GPU 时把 `enabled` 改成 `true`，并确认节点上有 `nvidia.com/gpu` 资源：

```bash
kubectl get node -o custom-columns=NAME:.metadata.name,GPU:.status.allocatable.nvidia\\.com/gpu
```

GPU 模式下 chart 会自动加 `nvidia.com/gpu` 的 resource limit；如果节点使用 NVIDIA runtimeClass，还要在 values 里补 `runtimeClassName: nvidia`。没有 GPU Operator 或设备插件时 Pod 会一直 `Pending`。

**步骤 2 · 等待模型拉取完成**

```bash
kubectl -n ai rollout status deploy/ollama --timeout=300s
kubectl -n ai exec deploy/ollama -- ollama list
```

预期输出（首次启动会在 `postStart` 里拉模型，实际时间取决于带宽）：

```text
NAME          ID              SIZE      MODIFIED
qwen3:4b      a1b2c3d4e5f6    2.5 GB    2 minutes ago
```

如果 `ollama list` 为空，看日志里的拉取错误：

```bash
kubectl -n ai logs deploy/ollama --tail=50
```

国内网络拉不到模型时，先手动拉一次小模型验证链路：

```bash
kubectl -n ai exec deploy/ollama -- ollama pull qwen3:0.6b
```

**步骤 3 · 验证推理 API**

```bash
kubectl -n ai port-forward svc/ollama 11434:11434 &
curl -s http://127.0.0.1:11434/api/generate \
  -d '{"model":"qwen3:4b","prompt":"用一句话解释 Kubernetes","stream":false}' \
  | jq -r '.response'
```

能看到中文回答即可。Ollama 的 API 与 OpenAI 不完全相同；Open WebUI 会用它自己的适配层。

**步骤 4 · 安装 Open WebUI**

```bash
helm repo add openwebui https://helm.openwebui.com
helm repo update openwebui
helm install open-webui openwebui/open-webui --version 18.5.0 \
  -n ai \
  -f labs/homelab/ai/open-webui-values.yaml
```

```yaml [labs/homelab/ai/open-webui-values.yaml]
ollama:
  enabled: false
pipelines:
  enabled: false
websocket:
  manager: ""
  redis:
    enabled: false
ollamaUrls:
  - http://ollama.ai.svc.cluster.local:11434
persistence:
  enabled: true
  size: 5Gi
ingress:
  enabled: true
  class: traefik
  host: chat.home.arpa
resources:
  requests:
    cpu: 100m
    memory: 512Mi
  limits:
    memory: 2Gi
```

这个 chart 默认会再装一套 Ollama、Pipelines 和 Redis；上面把三者都关掉，只保留 Web UI，模型统一走已经装好的 `ollama` Service。`websocket.manager: ""` 表示单副本用内存 WebSocket，不需要 Redis；多副本时再打开 Redis。

**步骤 5 · 验收**

```bash
kubectl -n ai rollout status sts/open-webui --timeout=300s
kubectl -n ai get pod,svc,ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: chat.home.arpa' http://192.168.2.210/
```

```console
NAME               READY   STATUS    RESTARTS   AGE
pod/ollama-...     1/1     Running   0          8m
pod/open-webui-0   1/1     Running   0          2m

NAME                 TYPE        CLUSTER-IP     PORT(S)
service/ollama       ClusterIP   10.96.12.34    11434/TCP
service/open-webui   ClusterIP   10.96.56.78    80/TCP
```

浏览器打开 `http://chat.home.arpa`，第一个注册的账号会成为管理员。在「设置 → 模型」里应该能看到 `qwen3:4b`；发一条消息，观察 `kubectl -n ai logs deploy/ollama -f` 里出现推理请求。

## 实验二：n8n 工作流

**目标**：用 SQLite + PVC 跑起单副本 n8n，通过 `n8n.home.arpa` 创建工作流；重启 Pod 后工作流和凭据仍在。

**步骤 1 · 安装**

```bash
helm repo add community-charts https://community-charts.github.io/helm-charts
helm repo update community-charts
helm install n8n community-charts/n8n --version 1.24.44 \
  -n automation --create-namespace \
  -f labs/homelab/ai/n8n-values.yaml
```

```yaml [labs/homelab/ai/n8n-values.yaml]
db:
  type: sqlite
timezone: Asia/Shanghai
main:
  persistence:
    enabled: true
    size: 10Gi
  resources:
    requests:
      cpu: 200m
      memory: 512Mi
    limits:
      memory: 2Gi
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: n8n.home.arpa
      paths:
        - path: /
          pathType: Prefix
```

**步骤 2 · 验收**

```bash
kubectl -n automation rollout status deploy/n8n --timeout=300s
kubectl -n automation get pvc
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: n8n.home.arpa' http://192.168.2.210/
```

`200` 或 `302` 都正常。打开页面创建 owner 账号，新建一个「Schedule Trigger → HTTP Request → Send Email」的工作流，手动执行一次。

**步骤 3 · 验证持久化**

```bash
kubectl -n automation delete pod -l app.kubernetes.io/name=n8n
kubectl -n automation rollout status deploy/n8n
```

Pod 重建后工作流还在，说明 SQLite 落在 PVC 上。SQLite 只适合单副本；如果要开 worker 或做多副本，把 `db.type` 改成 `postgresdb` 并提供外部 PostgreSQL，因为 SQLite 无法跨 Pod 共享写。

## 实验三：changedetection.io 监控网页

**目标**：监控一个需要 JS 渲染的页面（例如商品价格），变更后通过 n8n Webhook 或邮件通知；sidecar 浏览器不拖垮节点。

```bash
helm repo add gabe565 https://charts.gabe565.com
helm repo update gabe565
helm install changedetection gabe565/changedetection-io --version 0.12.0 \
  -n automation \
  -f labs/homelab/ai/changedetection-values.yaml
```

```yaml [labs/homelab/ai/changedetection-values.yaml]
image:
  tag: "0.71.1"
env:
  TZ: Asia/Shanghai
persistence:
  data:
    enabled: true
    accessMode: ReadWriteOnce
    size: 4Gi
ingress:
  main:
    enabled: true
    ingressClassName: traefik
    hosts:
      - host: watch.home.arpa
        paths:
          - path: /
            pathType: Prefix
```

chart 默认会带 `browserless/chrome` sidecar，并自动注入 `PLAYWRIGHT_DRIVER_URL=ws://localhost:3000`，所以不需要额外配置浏览器地址。

```bash
kubectl -n automation rollout status deploy/changedetection-changedetection-io
kubectl -n automation get pod -l app.kubernetes.io/name=changedetection-io
```

预期 `READY 2/2`（应用 + 浏览器）。在页面里新增一个 Watch，URL 填一个需要登录或 JS 渲染的页面，勾选「Use browser」；首次抓取会慢 10–30 秒。

## 进阶：Dify 与 Langfuse

这两个都是「平台级」应用，默认安装就会带数据库和中间件，不要和前面的轻量应用放在同一批。

### Dify：可视化工作流与 Agent

**目标**：装一套可用的 Dify，能创建应用、调用本地 Ollama，并通过 `dify.home.arpa` 访问。

```bash
helm repo add dify https://borispolonsky.github.io/dify-helm
helm repo update dify
helm install dify dify/dify --version 0.41.0 \
  -n dify --create-namespace \
  -f labs/homelab/ai/dify-values.yaml
```

```yaml [labs/homelab/ai/dify-values.yaml]
global:
  appSecretKey: "ChangeMe-dify-app-secret"
  internalApiKey: "ChangeMe-dify-internal-key"
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: dify.home.arpa
      paths:
        - path: /
          pathType: Prefix
```

默认会部署 `dify-api`、`dify-worker`、`dify-web`、`dify-sandbox`、`dify-plugin-daemon`、`dify-proxy` 以及 PostgreSQL、Redis、Weaviate。验收：

```bash
kubectl -n dify wait --for=condition=Available deploy --all --timeout=15m
kubectl -n dify get pod
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: dify.home.arpa' http://192.168.2.210/
```

在 Dify 的「设置 → 模型供应商」里选 Ollama，Base URL 填 `http://ollama.ai.svc.cluster.local:11434`，模型名填 `qwen3:4b`。注意：Dify 的沙箱与插件守护进程会额外吃 1–2 GB 内存；节点小于 8 GB 时先只跑 Ollama + Open WebUI。

### Langfuse：Trace、Token 与成本

Langfuse v2 chart 默认用 ClickHouse 存 Trace，而 ClickHouse 通过 Operator 的 CRD 部署。装之前先确认两件事：

```bash
kubectl get crd | grep -E 'clickhouse.com|cert-manager.io'
```

缺 CRD 时按官方顺序装一次（每集群只需一次）：

```bash
helm install cert-manager oci://quay.io/jetstack/charts/cert-manager \
  --version v1.20.2 -n cert-manager --create-namespace --set crds.enabled=true
helm install clickhouse-operator oci://ghcr.io/clickhouse/clickhouse-operator-helm \
  --version 0.0.8 -n clickhouse-operator --create-namespace
kubectl wait --for=condition=Established \
  crd/clickhouseclusters.clickhouse.com crd/keeperclusters.clickhouse.com \
  --timeout=180s
```

然后装 Langfuse：

```bash
helm repo add langfuse https://langfuse.github.io/langfuse-k8s
helm repo update langfuse
helm install langfuse langfuse/langfuse --version 2.3.2 \
  -n langfuse --create-namespace \
  -f labs/homelab/ai/langfuse-values.yaml
```

```yaml [labs/homelab/ai/langfuse-values.yaml]
langfuse:
  nextauth:
    url: http://langfuse.home.arpa
  ingress:
    enabled: true
    className: traefik
    hosts:
      - host: langfuse.home.arpa
        paths:
          - path: /
            pathType: Prefix
postgresql:
  deploy: true
redis:
  deploy: true
s3:
  deploy: true
clickhouse:
  deploy: true
```

```bash
kubectl -n langfuse get pod,svc,ingress
kubectl -n langfuse get clickhousecluster,keepercluster
```

Langfuse 首次启动会跑数据库迁移，Web 可能要 2–5 分钟才就绪。注册账号后创建 Project，拿到 Public Key / Secret Key，在 Dify 或其他 LLM 应用里配置 Langfuse 的 OTLP 或 SDK 端点即可看到 Trace。整栈按 8 GB 内存、20 GB 磁盘预留；磁盘不够时把 ClickHouse 的 `storage.size` 调小并缩短保留期。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Ollama Pod `Pending` | 开了 GPU 但没有 `nvidia.com/gpu` 或 runtimeClass | 装 GPU Operator，或把 `gpu.enabled` 改回 `false` |
| 模型拉取卡住 | 网络到 registry.ollama.ai 不通 | 手动 `ollama pull` 小模型验证；配置代理或离线导入 |
| Open WebUI 看不到模型 | `ollamaUrls` 写错或 Ollama Service 名不对 | `kubectl -n ai exec sts/open-webui -- printenv OLLAMA_BASE_URLS` |
| Open WebUI 502 | Ingress 指向的 Service/端口不对 | `kubectl -n ai get svc,endpoints` |
| n8n 重启后工作流丢失 | 没开 `main.persistence` 或用了 `emptyDir` | 检查 PVC 是否 Bound，挂载点是否为 `/home/node/.n8n` |
| changedetection 一直超时 | 目标站点反爬或 browserless 内存不足 | 关掉浏览器模式先用 HTTP；给 sidecar 加内存 |
| Dify 一直 `CrashLoopBackOff` | 数据库未就绪或 `appSecretKey` 为空 | 看 `dify-api` 日志与 PostgreSQL Pod；补全 secret |
| Langfuse 装不上 | 缺 ClickHouse CRD 或 cert-manager | 先装 operator，再 `kubectl get crd` 确认 |

## 清理

```bash
helm -n ai uninstall open-webui ollama
helm -n automation uninstall n8n changedetection
helm -n dify uninstall dify
helm -n langfuse uninstall langfuse
kubectl delete namespace ai automation dify langfuse
```

PVC 不会随 `helm uninstall` 全部删除（很多 chart 加了 `helm.sh/resource-policy: keep`）。确认数据不要了再手动删 PVC：

```bash
kubectl -n ai get pvc
kubectl -n ai delete pvc --all
```

## 进阶挑战

1. 给 Open WebUI 加一个只读的「知识库」：上传一份 PDF，验证 RAG 能引用原文。
2. 用 n8n 每 30 分钟抓一次 RSS，交给 Ollama 摘要后发到邮件或飞书。
3. 把 changedetection 的变更事件通过 Webhook 推给 n8n，生成一条「价格变化」消息。
4. 在 Dify 里建一个带工具调用的 Agent，并把 Trace 接到 Langfuse，比较有无缓存时的 Token 消耗。

## 小结

- 推理与界面要解耦：Ollama 提供 API，Open WebUI 只是客户端，换界面不影响模型。
- 单副本应用优先 SQLite + PVC；一旦要多副本或 worker，数据库必须外置。
- changedetection 的浏览器 sidecar 是内存大头，能用 HTTP 抓取就不要开 Playwright。
- Dify 与 Langfuse 是平台，不是单容器；装之前先算内存和磁盘，装之后先看迁移日志。

## 延伸阅读

- [Ollama 官方文档](https://docs.ollama.com/)
- [Open WebUI 文档](https://docs.openwebui.com/)
- [n8n 文档](https://docs.n8n.io/)
- [changedetection.io 文档](https://docs.changedetection.io/)
- [Dify 文档](https://docs.dify.ai/)
- [Langfuse 自托管文档](https://langfuse.com/self-hosting)
- [AI/GPU 工作负载](/tech/ai-gpu)
