---
level: "L3 · 平台"
difficulty: "进阶"
duration: "90 分钟"
prereq: "Kubernetes 工作负载、Service、Ingress、PDB；已完成「用 Terraform 管理 EKS」"
verified: false
---

# EKS 生产化

> Terraform 交出来的是一个「能 `kubectl get nodes`」的集群：两台系统节点、核心附加组件和一堆 IAM 角色。离生产还差四件事：业务负载跑在哪些节点上、流量怎么进来、数据存在哪里、版本怎么升。这一章在集群里装上 Karpenter、AWS Load Balancer Controller 和 EBS 存储类，部署一个用 Pod Identity 访问 S3 的示例应用，最后演练一次升级。

::: info 本文清单
清单与 Helm values 位于 [`labs/aws/eks/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/aws/eks)，集群基座由 [`labs/aws/terraform/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/aws/terraform) 创建。所有 YAML 已用 kubeconform 按 Kubernetes 1.37 校验，**未在真实 EKS 集群上跑通**。
:::

## 你将学到

- 用 Karpenter 的 NodePool 与 EC2NodeClass 管理业务节点：Spot 与按需混用、整合、到期轮换、打断预算。
- 用 AWS Load Balancer Controller 把 Ingress 变成 ALB，理解 `ip` 与 `instance` 两种目标类型。
- 配置 gp3 默认存储类，知道 EBS 卷为什么必须 `WaitForFirstConsumer`。
- 验证 Pod Identity：Pod 拿到的是哪个角色、越权调用是否被拒绝。
- 按「Insights → 控制面 → 附加组件 → 节点」的顺序升级，并让 Karpenter 自动轮换节点。

## 为什么需要它

只有托管节点组的 EKS 有几处典型问题：节点组的实例类型是固定的，大内存 Pod 和小 CPU Pod 挤在同一种机器上，利用率常年 30%；Cluster Autoscaler 按节点组扩容，扩一台要等 ASG 和 AMI 启动，3–5 分钟；Service `type: LoadBalancer` 默认由树内云控制器创建 Classic/NLB，健康检查绕 NodePort，Pod 滚动时会丢请求；老集群默认的 `gp2` 存储类按容量给 IOPS，小卷性能很差。

这些都属于 Day-1，可以逐步补，但最好在第一个业务上线前补齐，因为节点和入口一旦承载流量，切换就需要窗口。

## 核心概念

### Karpenter：按 Pod 选机器

Cluster Autoscaler 的逻辑是「哪个节点组能放下这个 Pod，就给它加一台」；Karpenter 跳过节点组，直接读 Pending Pod 的资源请求、节点选择器、拓扑约束，从符合 NodePool 要求的几百种实例里挑最便宜的组合，调用 EC2 Fleet 创建实例。通常 60 秒左右节点就能 Ready。

两个 CRD 分工明确：

| 对象 | 回答的问题 | 关键字段 |
| --- | --- | --- |
| EC2NodeClass | 机器怎么启动 | AMI、IAM 角色、子网、安全组、磁盘、IMDS |
| NodePool | 什么样的机器可以用、什么时候回收 | 实例要求、容量类型、上限、整合策略、打断预算 |

```yaml [nodepool.yaml]
spec:
  template:
    spec:
      requirements:
        - key: karpenter.sh/capacity-type
          operator: In
          values: ["spot", "on-demand"]
        - key: karpenter.k8s.aws/instance-category
          operator: In
          values: ["c", "m", "r"]
      expireAfter: 720h
  limits:
    cpu: "200"
  disruption:
    consolidationPolicy: WhenEmptyOrUnderutilized
    consolidateAfter: 1m
```

- **容量类型**同时允许 Spot 和按需时，Karpenter 优先选 Spot，Spot 不可用再退回按需。有状态或不能被打断的负载另建一个只允许 `on-demand` 的 NodePool，用节点选择器分开。
- **整合**（consolidation）会把低利用率节点上的 Pod 挪走再删节点，或者换成更便宜的实例。它遵守 PDB 和 `karpenter.sh/do-not-disrupt` 注解。
- **到期**（`expireAfter`）让节点最长活 30 天，到期后替换。AMI 安全补丁靠这个机制落地。
- **打断预算**（`budgets`）限制同时被主动回收的节点比例，还可以按 cron 设置时间窗，比如工作日白天不做整合。

### AWS Load Balancer Controller：Ingress 即 ALB

LBC 监听 Ingress 和 Service，在 AWS 上创建 ALB/NLB、目标组和监听规则。最重要的选择是目标类型：

| 目标类型 | 流量路径 | 适合 |
| --- | --- | --- |
| `ip` | ALB → Pod IP | VPC CNI 默认场景；滚动更新时摘除更及时 |
| `instance` | ALB → 节点 NodePort → kube-proxy → Pod | Pod IP 不可路由（自定义 CNI overlay） |

VPC CNI 下 Pod IP 就是 VPC IP，用 `ip` 模式少一跳，健康检查也直接打到 Pod。多个 Ingress 用相同的 `alb.ingress.kubernetes.io/group.name` 会合并成一个 ALB，按规则优先级路由，省钱也省 DNS 记录。

### EBS 存储：卷跟着可用区走

EBS 卷属于单个可用区，Pod 只能挂同一可用区的卷。存储类用 `volumeBindingMode: WaitForFirstConsumer`，让调度器先选节点、CSI 再在该节点的可用区建卷；用 `Immediate` 时卷可能先建在 us-west-2a，Pod 却只能调度到 us-west-2b，永远 Pending。

gp3 的基础性能是 3000 IOPS、125 MiB/s，与容量无关，单价比 gp2 低约 20%，新集群没有理由继续用 gp2。

### Pod Identity：链路怎么走

Pod 内的 AWS SDK 读到 `AWS_CONTAINER_CREDENTIALS_FULL_URI` 环境变量（EKS 的准入 webhook 自动注入），向节点上的 `eks-pod-identity-agent`（169.254.170.23）请求凭据；agent 拿着 ServiceAccount token 调 EKS Auth API，EKS 按 Pod Identity 关联查到角色，返回短期凭据。整个过程 Pod 拿不到节点角色。

为了防止 Pod 绕过这条链路直接读节点的实例元数据（IMDS），EC2NodeClass 里设置 `httpTokens: required` 和 `httpPutResponseHopLimit: 1`：强制 IMDSv2，且 PUT 响应只能走一跳，容器网络命名空间里的进程拿不到 token。

## 动手实验

**环境**：已完成 [用 Terraform 管理 EKS](terraform-eks) 的实验三，`kubectl get nodes` 能看到两台系统节点；本地有 `kubectl`、`helm`、`envsubst`、`aws` CLI。

先把 Terraform 输出导出成环境变量，后面所有步骤都会用到：

```bash
cd labs/aws/terraform
export AWS_REGION=$(terraform output -raw region)
export CLUSTER_NAME=$(terraform output -raw cluster_name)
export QUEUE_NAME=$(terraform output -raw karpenter_queue_name)
export VPC_ID=$(terraform output -raw vpc_id)
export BUCKET=$(terraform output -raw assets_bucket)
cd ../eks
```

### 实验一：安装 Karpenter 并让它拉起节点

**目标**：一个 CPU 请求放不进系统节点组的 Deployment，在一分钟内由 Karpenter 拉起新节点。

**步骤 1 · 安装 Karpenter**

```bash
envsubst < karpenter-values.yaml > /tmp/karpenter-values.yaml
helm upgrade --install karpenter oci://public.ecr.aws/karpenter/karpenter --version 1.15.3 \
  --namespace kube-system -f /tmp/karpenter-values.yaml --wait
```

```bash
kubectl -n kube-system get pods -l app.kubernetes.io/name=karpenter -o wide
```

预期两个副本都在系统节点上：

```text
NAME                         READY   STATUS    NODE
karpenter-6c9f7d8b5d-abcde   1/1     Running   ip-10-40-12-34.us-west-2.compute.internal
karpenter-6c9f7d8b5d-fghij   1/1     Running   ip-10-40-45-67.us-west-2.compute.internal
```

控制器的 AWS 权限来自 Terraform 建的 Pod Identity 关联，values 里没有任何 IAM 注解。

**步骤 2 · 创建 EC2NodeClass 与 NodePool**

```bash
kubectl apply -f nodepool.yaml
kubectl get ec2nodeclass default -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}{"\n"}'
```

预期输出 `True`。如果是 `False`，看 `kubectl describe ec2nodeclass default` 的条件，最常见的是子网或安全组标签没匹配上（`SubnetsReady=False`），或节点角色名写错。

**步骤 3 · 扩容测试负载**

```bash
kubectl apply -f inflate.yaml
kubectl scale deployment inflate --replicas=10
```

```bash
kubectl get nodeclaims -w
```

预期十几秒内出现一个 NodeClaim，约一分钟后 `READY` 变为 `True`：

```text
NAME            TYPE         CAPACITY   ZONE         NODE                                        READY
general-x7k2p   c7i.4xlarge  spot       us-west-2c   ip-10-40-70-11.us-west-2.compute.internal   True
```

10 个 1 核的 Pod 被装进一台 16 核的 Spot 实例，而不是加 5 台系统节点。

**步骤 4 · 观察整合**

```bash
kubectl scale deployment inflate --replicas=0
kubectl -n kube-system logs deploy/karpenter -f | grep -E "disrupting|deleted"
```

`consolidateAfter: 1m` 过后，日志出现 `disrupting node(s)` 和 `deleted node`，NodeClaim 消失。

### 实验二：安装 LBC 并通过 ALB 暴露应用

**目标**：Ingress 拿到一个 ALB 域名，`curl` 返回 200。

**步骤 1 · 安装 AWS Load Balancer Controller**

```bash
helm repo add eks https://aws.github.io/eks-charts
helm repo update eks
envsubst < lbc-values.yaml > /tmp/lbc-values.yaml
helm upgrade --install aws-load-balancer-controller eks/aws-load-balancer-controller --version 3.7.1 \
  --namespace kube-system -f /tmp/lbc-values.yaml --wait
```

```bash
kubectl get ingressclass
```

预期输出：

```text
NAME   CONTROLLER            PARAMETERS   AGE
alb    ingress.k8s.aws/alb   <none>       30s
```

**步骤 2 · 部署示例应用与 Ingress**

```bash
kubectl apply -f app.yaml
kubectl -n shop rollout status deployment/web
kubectl apply -f ingress-alb.yaml
```

```bash
kubectl -n shop get ingress web -w
```

两三分钟后 `ADDRESS` 出现形如 `k8s-shop-xxxxxxxx-1234567890.us-west-2.elb.amazonaws.com` 的域名。ALB 创建后 DNS 生效还要一两分钟。

**步骤 3 · 验证**

```bash
ALB=$(kubectl -n shop get ingress web -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')
curl -s -o /dev/null -w "%{http_code}\n" "http://$ALB/"
```

预期输出 `200`。再看目标组里注册的是不是 Pod IP：

```bash
TG=$(aws elbv2 describe-target-groups --query "TargetGroups[?contains(TargetGroupName, 'k8s-shop-web')].TargetGroupArn" --output text)
aws elbv2 describe-target-health --target-group-arn "$TG" \
  --query "TargetHealthDescriptions[].{ip:Target.Id,state:TargetHealth.State}" --output table
```

三条记录的 IP 应当与 `kubectl -n shop get pods -o wide` 里的 Pod IP 一致，状态都是 `healthy`。

### 实验三：gp3 存储类

**目标**：PVC 绑定到与 Pod 同一可用区的 gp3 卷。

```bash
kubectl apply -f storageclass-gp3.yaml
kubectl annotate storageclass gp2 storageclass.kubernetes.io/is-default-class=false --overwrite
kubectl get storageclass
```

预期只有 `gp3` 带 `(default)` 标记。EKS 1.30 以后新建的集群里 `gp2` 已经不是默认类，甚至可能不存在，那条 `annotate` 报 NotFound 可以忽略。

```bash
kubectl -n shop create -f - <<'EOF'
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: data
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 10Gi
EOF
kubectl -n shop get pvc data
```

PVC 会停在 `Pending`，事件里写着 `waiting for first consumer to be created before binding`。这正是 `WaitForFirstConsumer` 的效果：没有 Pod 使用它之前不建卷。挂一个 Pod 后它会变成 `Bound`，`kubectl get pv -o jsonpath='{.items[0].spec.nodeAffinity}'` 能看到卷被限定在 Pod 所在的可用区。验证完删掉：

```bash
kubectl -n shop delete pvc data
```

### 实验四：验证 Pod Identity

**目标**：`shop/web` 这个 ServiceAccount 能读写自己的桶，列出全部桶会被拒绝。

```bash
envsubst < pod-identity-check.yaml | kubectl apply -f -
kubectl -n shop wait --for=condition=complete job/pod-identity-check --timeout=180s
kubectl -n shop logs job/pod-identity-check
```

预期输出：

```text
arn:aws:sts::111122223333:assumed-role/shop-prod-web-xxxxxxxx/eks-shop-prod-pod-identi-xxxxxxxx
upload: /tmp/hello.txt to s3://shop-prod-assets-111122223333/hello.txt
2026-12-06 10:00:00          6 hello.txt

An error occurred (AccessDenied) when calling the ListBuckets operation: ...
list-all-buckets denied as expected
```

第一行证明 Pod 拿到的是 `shop-prod-web` 角色而不是节点角色；最后的 AccessDenied 证明权限只覆盖这一个桶。把 Job 的 `serviceAccountName` 改成 `default` 再跑一次，第一行会直接失败，因为 `default` 没有任何关联，IMDS 跳数限制又挡住了节点角色。

### 实验五：升级演练

**目标**：按顺序完成一次小版本升级，节点由 Karpenter 自动轮换。

**步骤 1 · 检查升级就绪**

```bash
aws eks list-insights --cluster-name "$CLUSTER_NAME" \
  --filter categories=UPGRADE_READINESS \
  --query "insights[].{name:name,status:insightStatus.status}" --output table
```

全部 `PASSING` 才继续。`ERROR` 项用 `aws eks describe-insight --id <id>` 查看是哪个客户端还在调用即将移除的 API。

**步骤 2 · 检查 PDB**

```bash
kubectl get pdb -A -o custom-columns=NS:.metadata.namespace,NAME:.metadata.name,ALLOWED:.status.disruptionsAllowed
```

`ALLOWED` 为 0 的 PDB 会让节点排空卡住。`shop/web` 有 3 个副本、`minAvailable: 2`，应当是 1。

**步骤 3 · 升级控制面、附加组件与系统节点组**

在 Terraform 目录改 `kubernetes_version` 并 apply，过程见 [用 Terraform 管理 EKS](terraform-eks) 的实验四。

**步骤 4 · 观察 Karpenter 轮换节点**

控制面升级后，SSM 里 `al2023@latest` 对应的 AMI 会切换到新版本，Karpenter 发现已有节点的 AMI 与 EC2NodeClass 解析结果不一致，给 NodeClaim 打上 `Drifted` 条件并按打断预算逐台替换：

```bash
kubectl get nodeclaims -o custom-columns=NAME:.metadata.name,DRIFTED:'.status.conditions[?(@.type=="Drifted")].status',NODE:.status.nodeName
kubectl get nodes -L karpenter.sh/nodepool -o custom-columns=NAME:.metadata.name,VERSION:.status.nodeInfo.kubeletVersion
```

全部节点的 kubelet 版本变成新版本即完成。生产环境把 AMI 固定为 `al2023@v<日期>`，先在测试集群验证新 AMI，再改 EC2NodeClass 触发同样的漂移替换。

### 清理

```bash
kubectl delete -f ingress-alb.yaml
kubectl delete -f app.yaml
kubectl delete -f inflate.yaml
kubectl delete -f nodepool.yaml
helm -n kube-system uninstall aws-load-balancer-controller karpenter
```

先删 Ingress 再卸载 LBC，否则 ALB 留在账号里继续计费；先删 NodePool 再卸载 Karpenter，否则它创建的实例没人回收。

## 生产基线

| 项 | 基线 | 验证方式 |
| --- | --- | --- |
| 业务节点 | Karpenter NodePool，Spot + 按需，`expireAfter` ≤ 30 天 | `kubectl get nodepools` |
| 系统节点 | 托管节点组 ≥ 2 台，跨可用区 | `kubectl get nodes -L topology.kubernetes.io/zone` |
| IMDS | IMDSv2 必需，跳数 1 | `aws ec2 describe-instances --query "Reservations[].Instances[].MetadataOptions"` |
| 集群访问 | Access Entry，CI 角色限定命名空间 | `aws eks list-access-entries` |
| Pod 权限 | Pod Identity，一个服务一个角色 | `aws eks list-pod-identity-associations` |
| 入口 | LBC + `ip` 目标类型，按业务分组 | `kubectl get ingress -A` |
| 存储 | gp3 默认、加密、`WaitForFirstConsumer` | `kubectl get sc` |
| 升级 | 标准支持期内，Insights 全部通过 | `aws eks list-insights` |
| 日志 | 控制面 `api`、`audit`、`authenticator` 进 CloudWatch | `aws eks describe-cluster --query cluster.logging` |

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Pod 一直 Pending，Karpenter 日志 `no instance type satisfied` | NodePool 要求太窄或达到 `limits` | 放宽实例类别，或提高 `limits.cpu` |
| NodeClaim 创建后很久不 Ready | 节点角色没有 Access Entry，或子网出不了网 | 查 EC2 控制台的系统日志与 NAT 路由 |
| Spot 节点被频繁回收 | 实例池太窄 | 允许更多实例类别与代次，开启 `arm64` |
| Ingress 事件 `couldn't auto-discover subnets` | 公有子网缺 `kubernetes.io/role/elb` 标签 | 在 Terraform 的 `public_subnet_tags` 中补上 |
| 目标组里的 Pod 全部 `unhealthy` | 健康检查路径不对，或节点安全组没放行 ALB | 改 `healthcheck-path`，检查安全组规则 |
| Pod 内 `aws sts get-caller-identity` 返回节点角色 | 没有 Pod Identity 关联，且 IMDS 跳数大于 1 | 建关联，EC2NodeClass 设 `httpPutResponseHopLimit: 1` |
| 节点排空卡住 | PDB 的 `disruptionsAllowed` 为 0 | 增加副本或放宽 PDB |

## 进阶挑战

1. 再建一个只允许 `on-demand`、带污点的 NodePool 给数据库类负载，用 `nodeSelector` 与容忍把 StatefulSet 固定上去。
2. 把 `ingress-alb.yaml` 改写成 Gateway API（LBC 已支持用 `GatewayClass` 创建 ALB/NLB），对比两者在跨命名空间路由上的差异。
3. 用 `amazon-cloudwatch-observability` 附加组件开启 Container Insights，或者用 Amazon Managed Prometheus 接入 [Prometheus 监控栈](../platform/prometheus)。
4. 开启 GuardDuty EKS Runtime Monitoring，在 Pod 里执行一次 `curl 169.254.169.254`，观察告警。

## 小结

EKS 的 Day-1 配置围绕四个控制器展开：Karpenter 决定业务跑在什么机器上，LBC 决定流量怎么进来，EBS CSI 决定数据存在哪里，Pod Identity Agent 决定 Pod 以什么身份访问 AWS。它们都运行在系统节点组上，权限都来自 Terraform 建的 Pod Identity 关联，集群里没有一个长期 Access Key。

升级是持续性工作：EKS 每年发三个小版本，每个版本标准支持 14 个月。把 Insights 检查、PDB 审计和 Karpenter 漂移替换变成固定流程，升级就只是改一个变量。

## 延伸阅读

- [用 Terraform 管理 EKS](terraform-eks)：本文用到的全部 IAM 角色与关联从哪里来。
- [GitHub Actions 交付到 EKS](eks-github-actions)：把示例应用的构建与部署放进流水线。
- [自动伸缩与批处理调度：HPA、KEDA、Karpenter 与 Volcano](autoscaler)：Karpenter 与 HPA、KEDA 的配合。
- [AKS 生产化](aks)：同样的生产基线在 Azure 上怎么做。
- [Karpenter 文档](https://karpenter.sh/docs/)：NodePool、EC2NodeClass 与打断机制的完整说明。
