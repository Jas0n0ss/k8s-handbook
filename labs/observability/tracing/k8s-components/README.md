# Kubernetes 组件链路追踪

对应文章：docs/platform/k8s-tracing.md

| 文件 | 放到哪里 | 作用 |
| --- | --- | --- |
| `agent-values.yaml` | `helm install` | 每个节点一个 Collector agent（hostNetwork，监听 127.0.0.1:4317） |
| `apiserver-tracing.yaml` | 控制面节点 `/etc/kubernetes/tracing/` | kube-apiserver 的 `TracingConfiguration` |
| `kubeadm-tracing-patch.yaml` | 新建集群的 kubeadm 配置 | 一次性打开 API Server 与 etcd 的 tracing |
| `kubelet-tracing.yaml` | 合并进每个节点 `/var/lib/kubelet/config.yaml` | kubelet tracing |
| `containerd-tracing.conf` | 每个节点 `/etc/systemd/system/containerd.service.d/` | containerd 2.x 的 OTLP 环境变量 |
| `traced-request.sh` | 工作机执行 | 带自定义 traceparent 调 API Server，打印 trace_id |

前提：已完成 `../basics/`（`observability` 里有 Jaeger）。
