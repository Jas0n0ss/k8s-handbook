# 集群面板：Headlamp 与 Kuboard

对应文章：docs/delivery/dashboards.md

| 文件 | 作用 |
| --- | --- |
| `headlamp-values.yaml` | Headlamp chart 0.46.0，关闭默认的 cluster-admin 绑定，Ingress `headlamp.home.arpa` |
| `rbac-readonly.yaml` | 只读 SA `viewer`（ClusterRole `view`） |
| `rbac-dev-namespace.yaml` | 只能操作 `dev` namespace 的 SA `developer` |
| `kuboard/kuboard.yaml` | Kuboard v3 StatefulSet + PVC + Ingress `kuboard.home.arpa` |
| `kuboard/kuboard-viewer.yaml` | 导入集群用的只读 SA 与长期 Token |

```bash
helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/
helm install headlamp headlamp/headlamp --version 0.46.0 -n headlamp --create-namespace -f headlamp-values.yaml
kubectl apply -f rbac-readonly.yaml -f rbac-dev-namespace.yaml
kubectl apply -f kuboard/
```
