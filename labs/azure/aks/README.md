# AKS 生产化：配套命令与清单

本目录是 [AKS 生产化](https://k8s.404x.io/tech/aks) 的配套材料，不要求完整部署。假设集群由 `labs/azure/terraform` 创建，或至少满足：

- 已开启 OIDC issuer 与 Workload Identity
- 已装 Key Vault Secrets Provider
- 已装 App Routing（或准备自管入口）
- 已接 Managed Prometheus / Container Insights

所有命令先设置变量；`<...>` 是占位符，不要提交真实订阅 ID：

```bash
export RG=shop-rg
export CLUSTER=shop-aks
export KV=shop-kv-xxxxx
export NS=shop
export SA=shop-api
export UAMI=shop-api-id
```

## 1. Workload Identity：把 ServiceAccount 绑到托管身份

Terraform 已经创建了 identity 和 federated credential；手工创建等价于：

```bash
az identity create -g "$RG" -n "$UAMI"

export ISSUER=$(az aks show -g "$RG" -n "$CLUSTER" \
  --query oidcIssuerProfile.issuerUrl -o tsv)

az identity federated-credential create \
  --name "${SA}-fedcred" \
  --identity-name "$UAMI" \
  --resource-group "$RG" \
  --issuer "$ISSUER" \
  --subject "system:serviceaccount:${NS}:${SA}" \
  --audience api://AzureADTokenExchange
```

ServiceAccount 与 Pod 必须同时打标，缺一个都拿不到 token：

```yaml [serviceaccount.yaml]
apiVersion: v1
kind: ServiceAccount
metadata:
  name: shop-api
  namespace: shop
  annotations:
    azure.workload.identity/client-id: <UAMI 的 clientId>
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: shop-api
  namespace: shop
spec:
  replicas: 2
  selector:
    matchLabels:
      app: shop-api
  template:
    metadata:
      labels:
        app: shop-api
        azure.workload.identity/use: "true"
    spec:
      serviceAccountName: shop-api
      containers:
        - name: api
          image: <acr>.azurecr.io/shop/api:1.0.0
```

验证：

```bash
kubectl -n "$NS" get sa "$SA" -o jsonpath='{.metadata.annotations.azure\.workload\.identity/client-id}'; echo
kubectl -n "$NS" get pod -l app=shop-api -o jsonpath='{.items[0].spec.containers[0].env}' | head
az identity federated-credential list --identity-name "$UAMI" -g "$RG" -o table
```

Pod 里应看到 `AZURE_CLIENT_ID`、`AZURE_TENANT_ID`、`AZURE_FEDERATED_TOKEN_FILE` 三个注入变量，token 文件位于 `/var/run/secrets/azure/tokens/azure-identity-token`。没注入通常是因为 Deployment 少了 `azure.workload.identity/use: "true"` 标签，或 ServiceAccount 注解的 clientId 写错。

## 2. Key Vault CSI：SecretProviderClass

先确认 CSI 驱动身份有 `Key Vault Secrets User`（Terraform 已配）。然后创建 SecretProviderClass，把 Key Vault 中的 secret 同步成 Kubernetes Secret：

```yaml [secretproviderclass.yaml]
apiVersion: secrets-store.csi.x-k8s.io/v1
kind: SecretProviderClass
metadata:
  name: shop-kv
  namespace: shop
spec:
  provider: azure
  secretObjects:
    - secretName: shop-db
      type: Opaque
      data:
        - objectName: db-password
          key: password
  parameters:
    usePodIdentity: "false"
    clientID: <UAMI 的 clientId>
    keyvaultName: shop-kv-xxxxx
    tenantId: <tenant-id>
    objects: |
      array:
        - |
          objectName: db-password
          objectType: secret
```

挂载到 Pod（只有挂载了卷，`secretObjects` 才会生成 Secret）：

```yaml
spec:
  containers:
    - name: api
      volumeMounts:
        - name: kv
          mountPath: /mnt/secrets
          readOnly: true
  volumes:
    - name: kv
      csi:
        driver: secrets-store.csi.k8s.io
        readOnly: true
        volumeAttributes:
          secretProviderClass: shop-kv
```

验证：

```bash
kubectl -n "$NS" get secretproviderclass shop-kv -o yaml
kubectl -n "$NS" get secret shop-db -o jsonpath='{.data.password}' | base64 -d; echo
kubectl -n "$NS" describe pod -l app=shop-api | grep -A5 -i 'mount\|secret'
kubectl -n kube-system logs -l app=secrets-store-csi-driver --tail=50
```

常见原因：Key Vault 防火墙拒绝集群出口；`keyvaultName` 写成了完整 URI；`clientID` 用了 CSI 驱动的身份而不是业务 UAMI；Secret 轮询需要等 `secret_rotation_interval`。

## 3. 入口：App Routing、Gateway API 与 AGIC 怎么选

| 方案 | 适合 | 代价 |
| --- | --- | --- |
| App Routing（托管 NGINX） | 大多数 HTTP/HTTPS 入口，开箱即用，支持 Key Vault 证书 | 能力受托管组件限制，复杂流量治理不足 |
| App Routing + Gateway API（Istio） | 需要 Gateway API、金丝雀、mTLS、重试/超时 | 组件更多，学习曲线高于 Ingress |
| Application Gateway for Containers（AGIC 后继） | 需要 WAF、Azure 原生 L7、跨区域 | 成本更高，网络规划更复杂 |
| 自管 ingress-nginx / Envoy Gateway | 需要完全控制版本与配置 | 升级、证书、安全补丁自己负责 |

开启 App Routing：

```bash
az aks approuting enable -g "$RG" -n "$CLUSTER"
```

入口清单：

```yaml [ingress.yaml]
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop-api
  namespace: shop
  annotations:
    nginx.ingress.kubernetes.io/ssl-redirect: "false"
spec:
  ingressClassName: webapprouting.kubernetes.azure.com
  rules:
    - host: shop.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: shop-api
                port:
                  number: 80
```

改用 Gateway API 时，先确认集群里有 GatewayClass，不要照抄 Ingress 的 class 名：

```bash
kubectl get gatewayclass
kubectl get crd gateways.gateway.networking.k8s.io httproutes.gateway.networking.k8s.io
```

没有 CRD 时，可评估 `az aks update --enable-app-routing-istio --enable-ari`（以当前 CLI 版本的预览状态为准），或按 [Gateway API](https://k8s.404x.io/tech/gateway-api) 自行安装 Envoy Gateway / Istio。选型原则：入口只保留一条主路径，不要同时暴露 App Routing 和自管 NGINX 两套 IngressClass。

## 4. Managed Prometheus 与 Container Insights 验证

开启 Managed Prometheus（会同时接入 Azure Monitor workspace）：

```bash
az aks update -g "$RG" -n "$CLUSTER" --enable-azure-monitor-metrics
```

确认 profile 与采集 Pod：

```bash
az aks show -g "$RG" -n "$CLUSTER" --query "azureMonitorProfile" -o yaml
kubectl -n kube-system get pods | grep -E 'ama-metrics|omsagent|ama-logs'
```

Container Insights 的日志落在 Log Analytics，用 KQL 证明数据真的到了：

```bash
export LAW=shop-law
export LAW_ID=$(az monitor log-analytics workspace show -g "$RG" -n "$LAW" --query customerId -o tsv)

az monitor log-analytics query -w "$LAW_ID" \
  --analytics-query "KubePodInventory | where TimeGenerated > ago(30m) | summarize Pods=count() by Namespace" \
  -o table
```

指标侧在 Azure Monitor workspace / Grafana 中查 `kube_pod_container_status_restarts_total`、`container_cpu_usage_seconds_total`。注意 Managed Prometheus 的指标不通过 `az monitor metrics list` 查询，那是平台指标通道。

## 5. 升级与 PDB 检查

升级前先审计 PDB，`minAvailable` 等于副本数会让节点永远排不空：

```bash
kubectl get pdb -A
kubectl get pdb -A -o json | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name) min=\(.spec.minAvailable // "-") max=\(.spec.maxUnavailable // "-")"'
```

确认可升级版本与节点池状态：

```bash
az aks get-upgrades -g "$RG" -n "$CLUSTER" -o table
az aks nodepool list -g "$RG" --cluster-name "$CLUSTER" -o table
```

先控制面、再节点池，并给节点池留出 surge 容量：

```bash
az aks upgrade -g "$RG" -n "$CLUSTER" \
  --kubernetes-version 1.33 --control-plane-only

az aks nodepool update -g "$RG" --cluster-name "$CLUSTER" -n system \
  --max-surge 33%

az aks nodepool upgrade -g "$RG" --cluster-name "$CLUSTER" -n system \
  --kubernetes-version 1.33 --max-surge 33%
```

配置维护窗口（`aksManagedAutoUpgradeSchedule` 是控制面自动升级的内置配置名）：

```bash
az aks maintenanceconfiguration add -g "$RG" --cluster-name "$CLUSTER" \
  -n aksManagedAutoUpgradeSchedule \
  --schedule-type Weekly --day-of-week Sunday --interval-weeks 1 \
  --start-time 02:00 --duration 4h --utc-offset +00:00
```

AKS 不支持控制面版本回退；升级前用 `az aks nodepool snapshot create` 或镜像/清单回滚预案兜底。节点镜像问题可用 `az aks nodepool upgrade --node-image-only` 重新镜像，而不是降级。

## 6. 清理

```bash
kubectl -n "$NS" delete -f serviceaccount.yaml -f secretproviderclass.yaml -f ingress.yaml --ignore-not-found
az identity federated-credential delete --name "${SA}-fedcred" --identity-name "$UAMI" -g "$RG" --yes
```

集群本身由 Terraform 管理，按 `labs/azure/terraform/README.md` 的 `terraform destroy` 清理。
