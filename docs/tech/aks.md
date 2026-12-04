---
level: "L3 · 平台"
difficulty: "进阶"
duration: "80 分钟"
prereq: "Kubernetes 工作负载、Service、RBAC 与 Ingress 基础"
---

# AKS 生产化

> AKS 把控制面接走了，但把最容易返工的决定留给了你：Pod 用什么网段、API Server 是否暴露公网、Pod 以什么身份读 Key Vault、入口只有一套还是两套、升级窗口谁来批。这一章按 Day-0 与 Day-1 分开，给出可核对的生产基线。

::: info 本文清单
配套命令与 YAML 位于 [`labs/azure/aks/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/azure/aks)，集群基座由 [`labs/azure/terraform/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/azure/terraform) 创建。
:::

## 你将学到

- 区分 AKS Automatic 与 Standard，知道什么时候不该选 Automatic。
- 在 Day-0 定下 Azure CNI Overlay + Cilium、私网 API Server 与地址规划。
- 用 Entra ID、Workload Identity、Key Vault CSI 让 Pod 不碰静态密钥。
- 用 Managed Prometheus + Container Insights 验证可观测，而不是只看 Pod 是否 Running。
- 审计 PDB、配置维护窗口，按控制面 → 节点池的顺序完成可控升级。

## 为什么需要它

门户里点出来的 AKS 能跑演示，但离生产有几处硬缺口：kubelet 身份默认没有 AcrPull；Workload Identity 不开启就没有 OIDC issuer，事后开启要重建集群；API Server 公网可达在等保场景直接不合规；系统节点池只有 1 个可用区就没有冗余；没有 PDB 时节点升级会一次性打掉所有副本。

这些问题的共同点是**修复成本不对称**：网络与身份是 Day-0，改一次等于重建；观测、入口、PDB 是 Day-1，可以逐步补。先把 Day-0 定对，再按需加 Day-1 能力，是这一章的组织方式。

## 核心概念

### Automatic 与 Standard

| 维度 | AKS Automatic | AKS Standard |
| --- | --- | --- |
| 定位 | 预置最佳实践，默认 NAP、监控、策略、入口 | 自己组合节点池、网络与附加组件 |
| 节点 | Node Auto Provisioning 按 Pod 规格选型 | 手工节点池 + Cluster Autoscaler |
| 网络 | 固定为推荐组合 | 可选 kubenet、Azure CNI、Overlay、Cilium |
| 可控性 | 低，部分参数不可改 | 高，能对齐既有 VNet 与合规要求 |
| 适合 | 新集群、没有专职平台工程师 | 私网 API、特殊节点池、既有网络规划 |

判断方法：需求能被 Automatic 默认值满足就选它；只要出现「必须接公司防火墙子网」「必须私网 API」「必须自定义 kubelet 配置」中的任意一条，直接选 Standard。本文与 Terraform 代码都按 Standard 写，因为要展示每一项决策。

### Day-0：网络

推荐组合是 **Azure CNI Overlay + Cilium dataplane + Cilium network policy**：Pod IP 从独立的 `pod_cidr` 分配，不占 VNet 地址，节点子网可以很小；Cilium 用 eBPF 做转发与 NetworkPolicy，不依赖 kube-proxy 的 iptables 链。节点、Pod 的 CIDR 不能与 VNet、VPN、ExpressRoute、对端 VNet 重叠。

Terraform 中对应：

```hcl
network_profile {
  network_plugin      = "azure"
  network_plugin_mode = "overlay"
  network_data_plane  = "cilium"
  network_policy      = "cilium"
  pod_cidr            = "10.244.0.0/16"
  service_cidr        = "10.30.0.0/16"
  dns_service_ip      = "10.30.0.10"
}
```

只有 Pod 必须被 VNet 内资源按 IP 直接访问时，才考虑 Azure CNI 的 VNet 可路由模式；代价是每个 Pod 占一个 VNet IP，地址规划要提前算够。

### Day-0：API Server 与身份

生产集群应优先私网 API Server：`private_cluster_enabled = true`，配合 Private DNS Zone 或自定义 DNS。访问方式变成 VNet 内跳板机、Azure Bastion、VPN/ExpressRoute 或 peered VNet，CI 也需要自托管 agent 在网络可达的位置。

暂时不能上私网时，至少限定来源 IP 并关闭本地账户：

```bash
az aks update -g "$RG" -n "$CLUSTER" \
  --disable-local-accounts --enable-azure-rbac
```

身份分三层，不要混用：控制面用 Entra ID + Azure RBAC；kubelet 身份拉 ACR、挂盘（ACR 侧授 `AcrPull`，生产再加 Private Endpoint 与保留策略）；业务 Pod 用 Workload Identity 访问 Key Vault、Storage、SQL。

### Day-1：密钥、入口、观测

- **Key Vault CSI**：SecretProviderClass 定义取哪些 secret，CSI 驱动用自己的身份读 Key Vault，再挂载给 Pod 或同步成 Kubernetes Secret。
- **入口**：App Routing（托管 NGINX）适合大多数 HTTP 场景；需要 Gateway API、金丝雀、mTLS 时选 App Routing + Istio 或自装 Envoy Gateway；需要 WAF 与 Azure 原生 L7 时选 Application Gateway for Containers。
- **观测**：Managed Prometheus 收指标，Container Insights 收容器日志与库存，诊断设置把控制面日志送进 Log Analytics。

### 成本与安全基线

成本三件套：Spot 节点池跑可中断负载、KEDA 做事件驱动伸缩、NAP 或 Cluster Autoscaler 让节点跟随负载，再加上合理的 requests/limits 与日志保留天数。

安全基线至少包含：Entra RBAC、禁用本地账户、Defender for Containers、Azure Policy/Deployment Safeguards、镜像签名与准入、默认拒绝的 NetworkPolicy、私网 API Server、Key Vault RBAC、控制面审计日志、命名空间配额。每一条都要有验证命令，否则只是勾选框。

## 动手实验

**环境**：已按 [`terraform/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/azure/terraform) 创建集群，或已有同等配置的 AKS；`kubectl` 已指向该集群。以下命令不重复 `terraform apply`。

### 实验一：核对 Day-0 属性

**目标**：用 `az aks show` 证明网络的四件事和身份的两件事都符合预期。

```bash
export RG=shop-rg
export CLUSTER=shop-aks

az aks show -g "$RG" -n "$CLUSTER" \
  --query "networkProfile.{plugin:networkPlugin, mode:networkPluginMode, dataplane:networkDataplane, policy:networkPolicy, podCidr:podCidr}" \
  -o yaml
```

预期输出中应出现 `plugin: azure`、`mode: overlay`、`dataplane: cilium`、`policy: cilium`、`podCidr: 10.244.0.0/16`。如果 `mode` 为空而 `plugin` 是 `azure`，说明不是 Overlay，Pod 地址规划会完全不同。

```bash
az aks show -g "$RG" -n "$CLUSTER" \
  --query "{oidc:oidcIssuerProfile.issuerUrl, wi:securityProfile.workloadIdentity.enabled, zones:agentPoolProfiles[0].availabilityZones}" \
  -o yaml
```

`oidc` 必须是 HTTPS URL，`wi` 为 `true`，`zones` 至少包含 `["1","2","3"]`。

### 实验二：Workload Identity + Key Vault CSI

**目标**：让 `shop/shop-api` 以托管身份读取 Key Vault 的 `db-password`，Pod 内不出现静态密钥。

```bash
export UAMI=shop-api-id
export ISSUER=$(az aks show -g "$RG" -n "$CLUSTER" --query oidcIssuerProfile.issuerUrl -o tsv)

az identity create -g "$RG" -n "$UAMI"
az identity federated-credential create \
  --name shop-api-fedcred --identity-name "$UAMI" -g "$RG" \
  --issuer "$ISSUER" --subject system:serviceaccount:shop:shop-api \
  --audience api://AzureADTokenExchange
```

把 Key Vault 的 `Key Vault Secrets User` 授给这个身份的 principalId（Terraform 已自动完成）。ServiceAccount 加注解、Pod 加 label，缺一个都拿不到 token：

```yaml [serviceaccount.yaml]
apiVersion: v1
kind: ServiceAccount
metadata:
  name: shop-api
  namespace: shop
  annotations:
    azure.workload.identity/client-id: <UAMI clientId>
```

Deployment 侧只需三处：`serviceAccountName: shop-api`、Pod label `azure.workload.identity/use: "true"`，以及把 SecretProviderClass 作为 CSI 卷挂到 `/mnt/secrets`。

SecretProviderClass 的完整字段见 [`labs/azure/aks/README.md`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/azure/aks/README.md)。关键点是 `clientID` 用**业务 UAMI**，不是 CSI 驱动身份；`keyvaultName` 只写名称，不写 `https://`。

验证：

```bash
kubectl -n shop get sa shop-api -o jsonpath='{.metadata.annotations.azure\.workload\.identity/client-id}'; echo
kubectl -n shop get secret shop-db
kubectl -n shop get pod -l app=shop-api -o jsonpath='{.items[0].spec.containers[0].env[*].name}'; echo
```

Pod 内应注入 `AZURE_CLIENT_ID`、`AZURE_TENANT_ID`、`AZURE_FEDERATED_TOKEN_FILE`；Secret 名与 `secretObjects[].secretName` 一致。

### 实验三：入口只保留一条主路径

**目标**：用 App Routing 暴露一个 Ingress，并确认没有第二套 IngressClass 抢流量。

```bash
az aks approuting enable -g "$RG" -n "$CLUSTER"
kubectl get ingressclass
kubectl -n app-routing-system get pods
```

```yaml [ingress.yaml]
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: shop-api
  namespace: shop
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

```bash
kubectl apply -f ingress.yaml
kubectl -n shop get ingress shop-api
```

`ADDRESS` 出现后，用 `curl -H 'Host: shop.example.com' http://<ADDRESS>/healthz` 验证；没有地址时看 `kubectl -n app-routing-system logs deploy/nginx` 与 Endpoints。

迁到 Gateway API 时先确认 CRD 与 GatewayClass（`kubectl get gatewayclass`），不要复用 Ingress 的 class 名。AKS 可用 `az aks update --enable-app-routing-istio --enable-ari` 切换（以当前 CLI 的预览状态为准），更复杂的治理按 [Gateway API](gateway-api) 自装 Envoy Gateway 或 Istio。

### 实验四：Managed Prometheus + Container Insights

**目标**：证明指标、日志、控制面诊断三条链路都有数据。

```bash
az aks update -g "$RG" -n "$CLUSTER" --enable-azure-monitor-metrics
az aks show -g "$RG" -n "$CLUSTER" --query "azureMonitorProfile" -o yaml
kubectl -n kube-system get pods | grep -E 'ama-metrics|omsagent|ama-logs'
```

启用后 `azureMonitorProfile.metrics.enabled` 应为 `true`，kube-system 中出现 `ama-metrics-*` 与 `omsagent-*`。日志侧用 KQL 验证：

```bash
export LAW=shop-law
export LAW_ID=$(az monitor log-analytics workspace show -g "$RG" -n "$LAW" --query customerId -o tsv)
az monitor log-analytics query -w "$LAW_ID" \
  --analytics-query "KubePodInventory | where TimeGenerated > ago(30m) | summarize Pods=count() by Namespace" \
  -o table
```

Managed Prometheus 的指标到 Azure Monitor workspace / Grafana 查，不要用 `az monitor metrics list`（那是平台指标通道）；控制面日志则以 `az monitor diagnostic-settings list` 确认 `/allLogs` 已接入。

### 实验五：PDB 审计与升级演练

**目标**：在升级前发现「永远排不空」的 PDB，并按控制面 → 节点池顺序完成一次升级。

```bash
kubectl get pdb -A
kubectl get pdb -A -o json | jq -r '.items[] | "\(.metadata.namespace)/\(.metadata.name) min=\(.spec.minAvailable // "-")"'
```

给业务加上 `maxUnavailable: 1`（或更高副本数 + `minAvailable`），并确保没有任何 PDB 的 `minAvailable` 等于副本数，否则节点升级会永远卡住。

```bash
az aks get-upgrades -g "$RG" -n "$CLUSTER" -o table
az aks upgrade -g "$RG" -n "$CLUSTER" --kubernetes-version 1.33 --control-plane-only
az aks nodepool update -g "$RG" --cluster-name "$CLUSTER" -n system --max-surge 33%
az aks nodepool upgrade -g "$RG" --cluster-name "$CLUSTER" -n system \
  --kubernetes-version 1.33 --max-surge 33%
```

版本号以 `az aks get-upgrades` 的输出为准。配置维护窗口，避免升级落在业务高峰：

```bash
az aks maintenanceconfiguration add -g "$RG" --cluster-name "$CLUSTER" \
  -n aksManagedAutoUpgradeSchedule --schedule-type Weekly \
  --day-of-week Sunday --interval-weeks 1 \
  --start-time 02:00 --duration 4h --utc-offset +00:00
```

**清理**：

```bash
kubectl -n shop delete ingress shop-api --ignore-not-found
az identity federated-credential delete --name shop-api-fedcred --identity-name "$UAMI" -g "$RG" --yes
```

## 常见问题与排错

| 现象 | 原因 | 定位 |
| --- | --- | --- |
| Pod Pending，事件 `Insufficient IP` | VNet 可路由 CNI 子网耗尽 | `kubectl describe pod`，改 Overlay 或扩子网 |
| Cilium 策略生效后 DNS 全挂 | 只放行 53/TCP，漏了 UDP | 看 `cilium` DaemonSet 日志，补 UDP 53 |
| Workload Identity 无 token | SA 注解或 Pod label 缺失 | 查注入 env 与 `azure.workload.identity/use` |
| CSI 挂载 `Permission denied` | CSI 身份没有 Key Vault Secrets User | 看 `csi-secrets-store-provider-azure` 日志 |
| `ImagePullBackOff` 401 | kubelet 身份没有 AcrPull | `az aks check-acr -g $RG -n $CLUSTER --acr <acr>` |

## 进阶挑战

1. 把默认节点池改为 `only_critical_addons_enabled = true`，新增 user 节点池，验证系统组件与业务的调度隔离。
2. 给 AKS 开启私网 API Server，用 Azure Bastion 或 peered VNet 里的自托管 agent 完成一次部署。
3. 用 KEDA + Spot 节点池跑队列消费者，记录缩容到 0 与节点回收的行为。

## 小结

AKS 的生产化可以压缩成一张检查表：Day-0 定网络与 API Server 访问，Day-1 配身份、密钥、入口与观测，Day-2 用 PDB、维护窗口和升级流程保证变更可控。本文命令按当前 AKS CLI 行为编写，但**没有在真实订阅上逐条执行**，版本与字段以 `az aks show`、`az aks get-upgrades` 的实际输出为准。

最容易忽略的两点：Workload Identity 的「SA 注解 + Pod label」必须同时存在；PDB 的 `minAvailable` 不要等于副本数。它们不会在 `kubectl get pod` 里显现，只会在密钥读取和节点升级时爆发。

## 延伸阅读

- [用 Terraform 管理 AKS](terraform-aks)：本文基座的代码实现。
- [Azure DevOps 实战](azure-devops)：把升级与部署放进审批流水线。
- [Gateway API](gateway-api) 与[入口与网关](../platform/loadbalancer)：Ingress 之外的入口模型。
