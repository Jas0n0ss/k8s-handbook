---
level: "L3 · 平台"
difficulty: "进阶"
duration: "50 分钟"
prereq: "链路追踪原理、cert-manager、准入控制"
---

# OpenTelemetry Operator：零代码自动埋点

> 给几十个服务逐个加 SDK、改启动参数，是链路追踪落地最大的阻力。OpenTelemetry Operator 用一个准入 webhook 解决它：给 Pod 加一行注解，Operator 在创建 Pod 时自动注入埋点库和环境变量。本章部署 Operator，让两个没有任何 OpenTelemetry 代码的 Python 服务产生完整的跨服务 trace，再亲眼看看注入到底改了 Pod 的哪些地方。

## 你将学到

- Operator 管理的两类 CRD：`OpenTelemetryCollector` 与 `Instrumentation`
- 自动注入的原理：mutating webhook、init 容器、共享卷、环境变量
- 支持的语言与注解写法，以及多容器 Pod 怎么指定目标容器
- `Instrumentation` 里的导出地址、传播器、采样器、语言专属环境变量
- 日志关联：让应用日志自动带上 trace_id
- 自动埋点覆盖不到的地方，什么时候还得手写 span

## 为什么需要它

上一篇用 telemetrygen 造了模拟数据，真实服务要产生 trace，需要三件事：

1. 依赖里加 OpenTelemetry SDK 和对应框架的 instrumentation 库
2. 启动时初始化 SDK（或用 `opentelemetry-instrument` / `-javaagent` 包装启动命令）
3. 配置服务名、导出地址、采样率、传播器

每个服务、每种语言做一遍，还要跟着 SDK 版本升级。Operator 把这三件事变成平台能力：

| 方式 | 改代码 | 改镜像 | 改部署 | 谁维护埋点版本 |
| --- | --- | --- | --- | --- |
| 手写 SDK | 是 | 是 | 是 | 各业务团队 |
| 镜像里预装 agent | 否 | 是 | 是 | 各业务团队 |
| Operator 注入 | 否 | 否 | 加一行注解 | 平台团队（改 Instrumentation 即可） |

## 核心概念

### 两个 CRD

| CRD | 作用 |
| --- | --- |
| `OpenTelemetryCollector` | 用 CR 声明一个 Collector，`mode` 可选 `deployment`、`daemonset`、`statefulset`、`sidecar` |
| `Instrumentation` | 声明自动埋点的配置：导出到哪、用什么传播器、采样率、各语言的镜像与环境变量 |

本章 Collector 继续用上一篇 Helm 装的网关，只用到 `Instrumentation`。`sidecar` 模式的 Collector 值得一提：给 Pod 加注解 `sidecar.opentelemetry.io/inject: "true"`，Operator 会往 Pod 里塞一个 Collector 容器，应用发到 `localhost:4317` 即可。

### 注入是怎么发生的

```mermaid
%% title: Operator 自动注入的过程
sequenceDiagram
  autonumber
  participant D as Deployment 控制器
  participant A as API Server
  participant W as Operator webhook
  participant K as kubelet
  D->>A: 创建 Pod（带 inject-python 注解）
  A->>W: AdmissionReview（mutating）
  Note over A,W: 查找同命名空间的 Instrumentation
  W-->>A: JSONPatch：init 容器 + 共享卷 + OTEL_* 变量
  A->>K: 调度修改后的 Pod
  Note over A,K: init 容器拷贝埋点库，应用通过 PYTHONPATH 加载
```

对 Python 来说，注入后 Pod 多了这些东西：

| 改动 | 内容 |
| --- | --- |
| init 容器 | `opentelemetry-auto-instrumentation-python`，镜像 `autoinstrumentation-python`，把库拷到 `/otel-auto-instrumentation-python` |
| 卷 | 一个 emptyDir，同时挂进 init 容器和应用容器 |
| `PYTHONPATH` | 前面加上埋点库目录，Python 启动时自动加载 `sitecustomize`，完成 SDK 初始化 |
| `OTEL_*` 环境变量 | 服务名、导出地址、传播器、采样器、资源属性（Pod 名、Node 名、Deployment 名） |

Java 是 `-javaagent` 加进 `JAVA_TOOL_OPTIONS`，Node.js 是 `--require` 加进 `NODE_OPTIONS`，.NET 用 CLR profiler 环境变量，Go 则需要 eBPF 方式并且要特权，是特例。

**注入只在 Pod 创建时发生**。先部署应用、后建 Instrumentation，已有的 Pod 不会被改，要 `rollout restart`。

### 注解写法

| 注解 | 值 |
| --- | --- |
| `instrumentation.opentelemetry.io/inject-java` | `"true"` |
| `instrumentation.opentelemetry.io/inject-python` | `"true"` |
| `instrumentation.opentelemetry.io/inject-nodejs` | `"true"` |
| `instrumentation.opentelemetry.io/inject-dotnet` | `"true"` |
| `instrumentation.opentelemetry.io/container-names` | 多容器 Pod 里要注入的容器名，逗号分隔 |

值除了 `"true"`（用同 namespace 唯一的 Instrumentation），还可以是 `"my-instrumentation"`（同 namespace 指定名字）或 `"other-ns/my-instrumentation"`（跨 namespace 引用）。注解可以加在 Pod 模板上，也可以加在 Namespace 上让整个 namespace 生效。

### 自动埋点的边界

自动埋点只能看到**框架边界**：HTTP 进出、数据库调用、消息收发、gRPC。函数内部的业务步骤（「计算优惠」「校验库存」）看不到。需要时在代码里用 OTel API 加几个 span 即可，注入的 SDK 会接管它们：

```python
from opentelemetry import trace
tracer = trace.get_tracer(__name__)

with tracer.start_as_current_span("calculate-discount") as span:
    span.set_attribute("coupon.code", code)
    ...
```

代码只依赖 `opentelemetry-api`（很小，没有导出逻辑），SDK 和导出器仍由 Operator 注入。

## 动手实验

### 实验：注解一行，两个服务自动产生跨服务 trace

**目标**：部署 Operator 和 Instrumentation；两个代码里没有任何 OTel 依赖的 Flask 服务，加注解后在 Jaeger 里出现 frontend → backend 的完整 trace；看到 `traceparent` 在服务间传递；日志里带上 trace_id。

**环境**：已完成上一篇实验（`observability` namespace 里有 Jaeger 与 `otel-collector`）；已安装 cert-manager（见 [cert-manager](cert-manager)）。清单在 [`labs/observability/tracing/operator/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/observability/tracing/operator)。

**步骤 1 · 安装 Operator**

```yaml [labs/observability/tracing/operator/operator-values.yaml]
manager:
  collectorImage:
    repository: ghcr.io/open-telemetry/opentelemetry-collector-releases/opentelemetry-collector-k8s
    tag: 0.164.0
admissionWebhooks:
  certManager:
    enabled: true
```

webhook 必须是 HTTPS，证书由 cert-manager 签发并注入 `MutatingWebhookConfiguration` 的 `caBundle`。

```bash
cd labs/observability/tracing/operator
kubectl get pods -n cert-manager
helm install opentelemetry-operator open-telemetry/opentelemetry-operator --version 0.130.0 \
  -n opentelemetry-operator-system --create-namespace -f operator-values.yaml
kubectl -n opentelemetry-operator-system rollout status deploy/opentelemetry-operator
kubectl get crd | grep opentelemetry
kubectl get mutatingwebhookconfiguration | grep opentelemetry
```

```console
instrumentations.opentelemetry.io            2026-12-01T11:20:31Z
opampbridges.opentelemetry.io                2026-12-01T11:20:31Z
opentelemetrycollectors.opentelemetry.io     2026-12-01T11:20:31Z
targetallocators.opentelemetry.io            2026-12-01T11:20:31Z
opentelemetry-operator-mutation              4          30s
```

**步骤 2 · 部署应用，先不注入**

先看一遍应用代码，确认里面没有任何 OpenTelemetry 的东西：

```python [labs/observability/tracing/operator/apps.yaml 中的 frontend.py]
import logging, os
import requests
from flask import Flask, jsonify
logging.basicConfig(level=logging.INFO)
app = Flask(__name__)
BACKEND = os.environ.get("BACKEND_URL", "http://backend")

@app.get("/checkout")
def checkout():
    logging.info("checkout start")
    p = requests.get(f"{BACKEND}/price", timeout=3)
    s = requests.get(f"{BACKEND}/stock", timeout=3)
    if p.status_code != 200:
        logging.error("checkout failed: price status %s", p.status_code)
        return jsonify(error="checkout failed"), 502
    return jsonify(price=p.json()["price"], stock=s.json()["stock"])

@app.get("/propagation")
def propagation():
    return requests.get(f"{BACKEND}/headers", timeout=3).json()
```

backend 提供 `/price`（可通过环境变量注入延迟和错误率）、`/stock` 和回显请求头的 `/headers`。代码放在 ConfigMap 里，容器用 `python:3.12-slim` 启动时 `pip install flask`，免去构建镜像。

为了对比，先把 Deployment 里的注入注解删掉再部署：

```bash
sed '/inject-python/d' apps.yaml | kubectl apply -f -
kubectl -n demo-tracing rollout status deploy/frontend deploy/backend
kubectl -n demo-tracing get pod -l app=frontend -o jsonpath='{.items[0].spec.initContainers}'; echo
```

```console

```

没有 init 容器。此时 Jaeger 里不会出现 `frontend`、`backend`。

**步骤 3 · 创建 Instrumentation**

```yaml [labs/observability/tracing/operator/instrumentation.yaml]
apiVersion: opentelemetry.io/v1alpha1
kind: Instrumentation
metadata:
  name: default
  namespace: demo-tracing
spec:
  exporter:
    endpoint: http://otel-collector.observability.svc.cluster.local:4318
  propagators:
    - tracecontext
    - baggage
  sampler:
    type: parentbased_traceidratio
    argument: "1"
  resource:
    addK8sUIDAttributes: true
  python:
    env:
      - name: OTEL_PYTHON_LOG_CORRELATION
        value: "true"
      - name: OTEL_PYTHON_LOG_FORMAT
        value: "%(asctime)s %(levelname)s [trace_id=%(otelTraceID)s span_id=%(otelSpanID)s] %(message)s"
      - name: OTEL_PYTHON_LOGGING_AUTO_INSTRUMENTATION_ENABLED
        value: "true"
```

- Python 的自动埋点默认用 OTLP HTTP，所以端点是 4318。
- 采样率设为 1（全采），采样交给 Collector 的尾部采样。生产可以在这里做一层头部采样，比如 `"0.25"`。
- `python.env` 只对 Python 注入生效。三个日志相关变量让 Python 的 `logging` 自动带上 trace_id 和 span_id。

```bash
kubectl apply -f instrumentation.yaml
kubectl -n demo-tracing get instrumentation
```

```console
NAME      AGE   ENDPOINT                                                     SAMPLER                    SAMPLER ARG
default   5s    http://otel-collector.observability.svc.cluster.local:4318   parentbased_traceidratio   1
```

**步骤 4 · 加注解，重建 Pod**

```bash
kubectl apply -f apps.yaml
kubectl -n demo-tracing rollout status deploy/frontend deploy/backend
```

`apps.yaml` 的 Pod 模板里带着：

```yaml
metadata:
  annotations:
    instrumentation.opentelemetry.io/inject-python: "true"
```

注解变化导致 Pod 模板变化，Deployment 滚动出新 Pod，webhook 在创建时完成注入。

**步骤 5 · 看注入改了什么**

```bash
P=$(kubectl -n demo-tracing get pod -l app=frontend -o name | head -1)
kubectl -n demo-tracing get $P -o jsonpath='{range .spec.initContainers[*]}{.name}{"  "}{.image}{"\n"}{end}'
kubectl -n demo-tracing get $P -o jsonpath='{range .spec.containers[0].env[*]}{.name}={.value}{"\n"}{end}' | grep -E "^(OTEL_|PYTHONPATH)"
```

```console
opentelemetry-auto-instrumentation-python  ghcr.io/open-telemetry/opentelemetry-operator/autoinstrumentation-python:0.60b0
OTEL_SERVICE_NAME=frontend
PYTHONPATH=/otel-auto-instrumentation-python/opentelemetry/instrumentation/auto_instrumentation:/otel-auto-instrumentation-python
OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.observability.svc.cluster.local:4318
OTEL_EXPORTER_OTLP_PROTOCOL=http/protobuf
OTEL_TRACES_EXPORTER=otlp
OTEL_PROPAGATORS=tracecontext,baggage
OTEL_TRACES_SAMPLER=parentbased_traceidratio
OTEL_TRACES_SAMPLER_ARG=1
OTEL_PYTHON_LOG_CORRELATION=true
OTEL_RESOURCE_ATTRIBUTES=k8s.container.name=app,k8s.deployment.name=frontend,k8s.namespace.name=demo-tracing,k8s.node.name=,k8s.pod.name=,...
```

我们自己设的 `OTEL_SERVICE_NAME=frontend` 被保留，Operator 只补没设置的变量。`k8s.pod.name` 等值通过 Downward API（`valueFrom.fieldRef`）注入，上面 jsonpath 只打印了 `.value`，所以显示为空。init 容器的镜像版本由 Operator 版本决定，升级 Operator 就升级了所有服务的埋点库。

**步骤 6 · 在 Jaeger 里看跨服务 trace**

`loadgen` Deployment 每 0.5 秒请求一次 `frontend/checkout`。打开 `http://jaeger.home.arpa`，Service 选 `frontend`，Operation 选 `GET /checkout`：

```text
frontend  GET /checkout                    35ms
├── frontend  GET                          18ms   (requests 客户端，CLIENT span)
│   └── backend  GET /price                16ms   (Flask，SERVER span)
└── frontend  GET                           9ms
    └── backend  GET /stock                 7ms
```

四个 span、两个服务，一行代码没改。展开 backend 的 span，`http.route=/price`、`http.response.status_code=200`、`k8s.deployment.name=backend` 都在。

切到右上角 System Architecture → DAG，能看到 `frontend → backend` 的依赖图。

**步骤 7 · 看 traceparent 在服务间传递**

```bash
echo "192.168.2.210 trace-demo.home.arpa" | sudo tee -a /etc/hosts
curl -s http://trace-demo.home.arpa/propagation | jq
```

```json
{
  "baggage": null,
  "traceparent": "00-6e0c63257de34c926f9efcd03927272e-3f1a9c2b7d4e8f01-01"
}
```

这是 frontend 调 backend 时 requests 库（已被自动埋点）带上的头。再从外部带一个自己构造的 `traceparent` 和 `baggage` 进来：

```bash
TID=0af7651916cd43dd8448eb211c80319c
curl -s http://trace-demo.home.arpa/propagation \
  -H "traceparent: 00-${TID}-b7ad6b7169203331-01" \
  -H "baggage: tenant=acme" | jq
```

```json
{
  "baggage": "tenant=acme",
  "traceparent": "00-0af7651916cd43dd8448eb211c80319c-5c1e2d3f4a5b6c7d-01"
}
```

trace_id 没变，parent_id 换成了 frontend 自己的 CLIENT span，baggage 原样传到了 backend。在 Jaeger 搜索框直接粘贴 `0af7651916cd43dd8448eb211c80319c`，就能找到这条 trace。Traefik 默认不会删这两个头，所以外部调用方的 trace 能和集群内的接上。

**步骤 8 · 日志关联**

```bash
kubectl -n demo-tracing logs deploy/frontend --tail=3
```

```console
2026-12-01 11:32:10,512 INFO [trace_id=6e0c63257de34c926f9efcd03927272e span_id=9a8b7c6d5e4f3a2b] checkout start
2026-12-01 11:32:11,014 INFO [trace_id=1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f span_id=0f1e2d3c4b5a6978] checkout start
```

日志里的 trace_id 和 Jaeger 里的一致。复制一个粘到 Jaeger 搜索框，就能从日志跳到 trace。[Tempo](tempo) 那一篇会在 Grafana 里把这个跳转做成一键点击。

**步骤 9 · 故障演练：注入错误与延迟**

```bash
kubectl -n demo-tracing set env deploy/backend ERROR_RATE=0.3 SLOW_MS=600
kubectl -n demo-tracing rollout status deploy/backend
sleep 30
```

回到 Jaeger：

1. Service 选 `frontend`，Tags 填 `error=true`：约 30% 的 checkout 出错，展开能看到红色的 `backend GET /price`，`http.response.status_code=503`。
2. 不带条件搜索，按 Duration 排序：所有 trace 都在 600ms 以上，耗时集中在 `/price`。
3. 因为上一篇配的尾部采样策略会保留错误和慢请求，现在几乎每条 trace 都被留下了，可以对比一下故障前后 `checkout` 的 trace 数量。

恢复：

```bash
kubectl -n demo-tracing set env deploy/backend ERROR_RATE=0 SLOW_MS=0
```

**步骤 10 · 故障演练：Instrumentation 不存在**

```bash
kubectl -n demo-tracing delete instrumentation default
kubectl -n demo-tracing rollout restart deploy/frontend
kubectl -n demo-tracing get events --field-selector reason=Created --sort-by=.lastTimestamp | tail -2
kubectl -n opentelemetry-operator-system logs deploy/opentelemetry-operator | grep -i "instrumentation" | tail -2
```

新 Pod 正常启动，但没有 init 容器，Operator 日志里能看到找不到 Instrumentation 的提示。webhook 设计成「注入失败不阻塞 Pod 创建」，所以这类问题不会造成故障，只会让 trace 悄悄消失，要靠「某服务 span 速率归零」的告警发现。恢复：

```bash
kubectl apply -f instrumentation.yaml
kubectl -n demo-tracing rollout restart deploy/frontend
```

**步骤 11 · 清理**

保留应用给 [Tempo](tempo) 一篇使用；全部清理：

```bash
kubectl delete -f apps.yaml -f instrumentation.yaml
helm -n opentelemetry-operator-system uninstall opentelemetry-operator
```

### 验证清单

- [ ] Operator 运行，`instrumentations.opentelemetry.io` CRD 存在
- [ ] 加注解后 Pod 多了 `opentelemetry-auto-instrumentation-python` init 容器和 `OTEL_*` 环境变量
- [ ] Jaeger 中 `frontend → backend` 的 trace 有 4 个 span
- [ ] 带自定义 `traceparent` 的请求，在 Jaeger 中能按那个 trace_id 搜到
- [ ] 应用日志带 `trace_id=`，与 Jaeger 一致
- [ ] 注入错误后能用 `error=true` 筛出失败的 trace

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| 加了注解但没有 init 容器 | Pod 是注解前创建的；Instrumentation 不在同一 namespace | `rollout restart`；检查 Instrumentation 位置或用 `ns/name` 引用 |
| helm 安装报 webhook 证书错误 | 没装 cert-manager | 先装 cert-manager，或在 values 里改用 `autoGenerateCert` |
| Pod 启动报 `ModuleNotFoundError` 或版本冲突 | 应用自带的 OTel 包与注入的版本冲突；Python 版本不受支持 | 应用只依赖 `opentelemetry-api`；用受支持的 Python 版本（glibc 镜像） |
| Alpine 镜像的 Python 服务注入后崩溃 | 默认埋点镜像基于 glibc | 用 `-slim` 镜像，或在注解上加 `instrumentation.opentelemetry.io/otel-python-platform: "musl"` |
| trace 在某个服务断开 | 该服务用的 HTTP 客户端或消息库没有自动埋点 | 查 instrumentation 支持列表，必要时手动 inject/extract 上下文 |
| Java 服务启动变慢 | javaagent 字节码增强有开销 | 正常现象，适当放宽 startupProbe |

## 进阶挑战

1. 给 namespace 加注解 `instrumentation.opentelemetry.io/inject-python: "true"`，删掉 Deployment 上的注解，验证 namespace 级注入生效。
2. 用 `OpenTelemetryCollector` CR 以 `sidecar` 模式部署 Collector，让 backend 通过 `localhost:4318` 上报，比较 sidecar 与 gateway 的资源开销。
3. 部署一个 Spring Boot 服务（如 `springio/petclinic`），用 `inject-java` 注入，观察它自动生成的 JDBC span。
4. 在 backend 代码里用 `opentelemetry-api` 手写一个 `calculate-price` span，并设置 `span.set_attribute("price.currency", "CNY")`，确认它出现在 trace 里且父 span 正确。

## 小结

- Operator 用 mutating webhook 在 Pod 创建时注入 init 容器、共享卷和 `OTEL_*` 环境变量，应用零改动。
- `Instrumentation` 是平台团队的控制面：导出地址、采样、传播器、埋点库版本都集中在这里。
- 注入只在 Pod 创建时发生，失败不阻塞 Pod，所以要用指标监控「埋点是否生效」。
- 自动埋点覆盖框架边界，业务内部步骤用 OTel API 补几个 span。

## 延伸阅读

- [OpenTelemetry Operator](https://opentelemetry.io/docs/platforms/kubernetes/operator/)
- [自动埋点注入](https://opentelemetry.io/docs/platforms/kubernetes/operator/automatic/)
- [Python 自动埋点支持的库](https://github.com/open-telemetry/opentelemetry-python-contrib/tree/main/instrumentation)
- 上一篇：[链路追踪原理](tracing)；下一篇：[Tempo 与 Grafana](tempo)
