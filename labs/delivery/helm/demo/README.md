# demo Chart（Helm 实验）

`docs/delivery/helm` 使用的完整示例 Chart：Deployment、Service、Ingress、ConfigMap、
ServiceAccount、pre-upgrade 迁移 hook 和 helm test。

## 快速开始

```bash
cd labs/delivery/helm/demo
helm lint .
helm template demo . -n helm-demo -f values-dev.yaml | less
helm upgrade --install demo . -n helm-demo --create-namespace \
  -f values-dev.yaml --rollback-on-failure --wait
helm test demo -n helm-demo
helm history demo -n helm-demo
```

生产参数见 `values-prod.yaml`；密码不放 values，创建 Secret 后设置
`existingSecret=demo-secret`。

```bash
kubectl -n helm-demo create secret generic demo-secret \
  --from-literal=SECRET_KEY='ChangeMe-demo-secret'
```

## 文件

| 文件 | 作用 |
| --- | --- |
| `Chart.yaml` | 名称、版本、appVersion、kubeVersion |
| `values.yaml` | 默认值 |
| `values-dev.yaml` / `values-prod.yaml` | 环境覆盖 |
| `templates/_helpers.tpl` | 名称、标签、ServiceAccount、访问地址 |
| `templates/deployment.yaml` | 工作负载，带 checksum/config |
| `templates/configmap.yaml` | 应用配置 |
| `templates/service.yaml` / `ingress.yaml` | 入口 |
| `templates/hooks/` | pre-install / pre-upgrade 迁移 Job |
| `templates/tests/` | `helm test` 用的 Pod |
