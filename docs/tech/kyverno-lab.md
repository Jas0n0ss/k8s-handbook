# Kyverno：策略即代码

::: info 本文清单
所有 YAML 与脚本位于 [`labs/security/kyverno/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/security/kyverno)，文末「本文清单文件」一节有完整内容。
:::

用 YAML 写集群准入策略：校验（validate）、变更（mutate）、生成（generate）资源，不用学新的策略语言。

| 文件 | 说明 |
| --- | --- |
| `values.yaml` | Helm values，单副本，排除系统命名空间 |
| `policies/disallow-latest-tag.yaml` | 禁止 `latest` 或无标签镜像（Audit） |
| `policies/require-requests-limits.yaml` | 要求 CPU/内存 requests 和内存 limit（Audit） |
| `policies/disallow-privileged.yaml` | 禁止特权容器（Enforce，系统组件命名空间除外） |
| `policies/add-default-labels.yaml` | 自动给 Deployment/StatefulSet 补 `team` 标签（Mutate） |

先看策略在准入链上的位置：

```mermaid
%% title: Kyverno 准入校验与报告链路
flowchart TD
  git["Argo CD<br/>同步策略"]:::cloud
  api["kube-apiserver<br/>准入链"]:::backend
  adm["admission controller<br/>mutate / validate"]:::security
  pol[("ClusterPolicy<br/>YAML 规则")]:::database
  dec{"违规?"}:::security
  wl["Pod / Deployment"]:::cloud
  bg["background controller<br/>扫描存量资源"]:::backend
  rpt["reports controller"]:::backend
  report[("PolicyReport<br/>fail 记录")]:::database

  git -->|"下发"| pol
  api -->|"准入请求"| adm
  adm -->|"读取规则"| pol
  adm -->|"校验结果"| dec
  dec -->|"通过"| wl
  dec -->|"Audit 记录"| rpt
  dec -->|"Enforce 拒绝"| api
  bg -->|"后台评估"| wl
  bg -->|"上报结果"| rpt
  rpt -->|"生成报告"| report
```

## 安装

```bash
helm repo add kyverno https://kyverno.github.io/kyverno/ && helm repo update
```

```bash
helm upgrade --install kyverno kyverno/kyverno -n kyverno --create-namespace -f values.yaml
```

```bash
kubectl apply -f policies/
```

也可以交给 Argo CD 管理，见 [gitops/argocd/applications/kyverno-policies.yaml](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/gitops/argocd/applications/kyverno-policies.yaml)。

## 查看结果

```bash
kubectl get clusterpolicy
```

```bash
kubectl get policyreport -A
```

```bash
kubectl get policyreport -n apps -o jsonpath='{range .items[*].results[?(@.result=="fail")]}{.policy}{"\t"}{.resources[0].name}{"\t"}{.message}{"\n"}{end}'
```

本仓库的 LunaTV 使用了 `:latest` 镜像，安装策略后会在 `apps` 命名空间的报告里看到对应的 `fail` 记录，这正是 Audit 模式的用途：先发现问题，再决定是否强制。

## 试一下 Enforce

```bash
kubectl run priv-test --image=busybox:1.36 --overrides='{"spec":{"containers":[{"name":"priv-test","image":"busybox:1.36","securityContext":{"privileged":true}}]}}'
```

预期被拒绝，并返回策略中的 message。

## 从 Audit 切到 Enforce

1. 观察一段时间的 PolicyReport，修复所有 `fail`。
2. 把策略中的 `failureAction: Audit` 改为 `Enforce`。
3. 推送到 Git，由 Argo CD 同步。

更多现成策略：https://kyverno.io/policies/

官方文档：https://kyverno.io/docs/

## 本文清单文件

以下文件位于仓库的 [`labs/security/kyverno/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/security/kyverno)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/security/kyverno
```

::: details policies/add-default-labels.yaml

````yaml [policies/add-default-labels.yaml]
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: add-team-label
  annotations:
    policies.kyverno.io/title: 自动补充 team 标签
    policies.kyverno.io/category: Mutation
    policies.kyverno.io/description: >-
      变更（mutate）策略示例：新建的 Deployment 如果没有 team 标签，自动补上 team=homelab，
      方便在 Grafana / Loki 中按团队过滤。
spec:
  rules:
    - name: add-team-label
      match:
        any:
          - resources:
              kinds:
                - Deployment
                - StatefulSet
      mutate:
        patchStrategicMerge:
          metadata:
            labels:
              +(team): homelab
````

:::

::: details policies/disallow-latest-tag.yaml

````yaml [policies/disallow-latest-tag.yaml]
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: disallow-latest-tag
  annotations:
    policies.kyverno.io/title: 禁止使用 latest 标签
    policies.kyverno.io/category: Best Practices
    policies.kyverno.io/description: >-
      latest 标签会让同一份清单在不同时间拉到不同镜像，无法回滚和审计。
      要求所有容器镜像显式指定版本。
spec:
  background: true
  rules:
    - name: require-image-tag
      match:
        any:
          - resources:
              kinds:
                - Pod
      validate:
        failureAction: Audit   # 先审计；确认无误后改为 Enforce
        message: "镜像必须带版本标签，且不能是 latest。"
        foreach:
          - list: "request.object.spec.[ephemeralContainers, initContainers, containers][]"
            deny:
              conditions:
                any:
                  - key: "{{ element.image }}"
                    operator: Equals
                    value: "*:latest"
                  - key: "{{ contains(element.image, ':') }}"
                    operator: Equals
                    value: false
````

:::

::: details policies/disallow-privileged.yaml

````yaml [policies/disallow-privileged.yaml]
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: disallow-privileged-containers
  annotations:
    policies.kyverno.io/title: 禁止特权容器
    policies.kyverno.io/category: Pod Security Standards (Baseline)
    policies.kyverno.io/description: >-
      特权容器几乎等同于节点 root，只有 CNI、存储驱动等系统组件需要。
spec:
  background: true
  rules:
    - name: privileged-containers
      match:
        any:
          - resources:
              kinds:
                - Pod
      exclude:
        any:
          - resources:
              namespaces:
                - kube-system
                - longhorn-system
                - metallb-system
                - velero
      validate:
        failureAction: Enforce
        message: "不允许 privileged 容器。"
        pattern:
          spec:
            =(ephemeralContainers):
              - =(securityContext):
                  =(privileged): "false"
            =(initContainers):
              - =(securityContext):
                  =(privileged): "false"
            containers:
              - =(securityContext):
                  =(privileged): "false"
````

:::

::: details policies/require-requests-limits.yaml

````yaml [policies/require-requests-limits.yaml]
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: require-requests-limits
  annotations:
    policies.kyverno.io/title: 要求设置资源请求与内存上限
    policies.kyverno.io/category: Best Practices
    policies.kyverno.io/description: >-
      没有 requests 的 Pod 会让调度器失去依据，没有内存 limit 的 Pod 可能拖垮整个节点。
spec:
  background: true
  rules:
    - name: validate-resources
      match:
        any:
          - resources:
              kinds:
                - Pod
      validate:
        failureAction: Audit
        message: "容器需要设置 resources.requests.cpu、resources.requests.memory 和 resources.limits.memory。"
        pattern:
          spec:
            containers:
              - resources:
                  requests:
                    cpu: "?*"
                    memory: "?*"
                  limits:
                    memory: "?*"
````

:::

::: details values.yaml

````yaml [values.yaml]
# Kyverno Helm values（chart: kyverno/kyverno 3.x，Kyverno v1.20）
# 安装：helm upgrade --install kyverno kyverno/kyverno -n kyverno --create-namespace -f values.yaml

admissionController:
  replicas: 1          # 家用集群单副本；生产建议 3
backgroundController:
  replicas: 1
cleanupController:
  replicas: 1
reportsController:
  replicas: 1

config:
  # 不对系统命名空间做策略校验，避免误伤
  resourceFiltersExcludeNamespaces:
    - kube-system
    - kyverno
````

:::
