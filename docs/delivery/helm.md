---
level: "L4 · 实战"
difficulty: "入门到进阶"
duration: "50 分钟"
prereq: "Deployment、Service、Ingress"
---

# Helm 与包管理

> 装了十几个组件之后，`kubectl apply -f` 的清单会变成一堆没人敢改的 YAML：镜像 tag 散落在十几处，回滚靠翻 Git 历史，环境差异靠复制目录。Helm 把「一组资源」打包成带版本、带默认值、可参数化的 Chart，再用 Release 记录每一次变更。

## 你将学到

- Chart、Release、Repository、Values 四个概念各自解决什么问题
- Chart 目录结构，以及 `.Values`、`.Release`、`.Chart`、`.Capabilities` 内置对象
- values 的覆盖顺序、`--set` 的转义陷阱，以及 upgrade / rollback / history 的工作方式
- hooks、子 Chart 依赖、`helm package` 与 OCI 私有仓库

## 为什么需要它

Kubernetes 的声明式 API 解决了「描述期望状态」，但没解决「分发与复用」。一个 ingress-nginx 有十几个资源、几十个可调参数；不同环境要改镜像 tag、副本数、存储类、域名。用原始 YAML 只能复制目录，Kustomize 擅长 patch 却不擅长「打包 + 版本 + 依赖」。Helm 的定位就是 Kubernetes 的包管理器：Chart 是模板化的资源包，Values 是可覆盖的默认配置，Release 是一次安装的实例与版本记录。Helm 3 移除了服务端组件 Tiller，CLI 直接用 kubeconfig 与 API Server 交互，权限模型回到 RBAC。

## 核心概念

### 四个对象

| 概念 | 是什么 | 存在哪 |
| --- | --- | --- |
| Chart | 模板 + 默认值 + 元数据的目录或压缩包 | 仓库或本地 |
| Release | 一个 Chart 在集群中的一次安装实例 | 命名空间内的 Secret |
| Repository | 存放 Chart 包与 `index.yaml` 的 HTTP/OCI 服务 | 远端 |
| Values | 覆盖 Chart 默认值的配置 | `values.yaml`、`-f`、`--set` |

### Chart 目录结构

```text [demo/]
demo/
├── Chart.yaml         # 名称、version、appVersion、依赖声明
├── values.yaml        # 默认值
├── charts/            # 子 Chart（helm dependency update 生成）
├── crds/              # 只安装、不随 upgrade 升级的 CRD
└── templates/         # 资源模板 + _helpers.tpl、NOTES.txt
```

`Chart.yaml` 的 `version` 是 Chart 自身版本，`appVersion` 是被打包应用的版本，两者独立演进——`helm search repo` 展示的是前者。

### 模板：内置对象与常用函数

`templates/` 里是 Go template，渲染时能拿到四个内置对象：`.Values`（合并后的配置）、`.Release`（`Name`、`Namespace`、`Revision`、`IsInstall`、`IsUpgrade`）、`.Chart`（`Chart.yaml` 的内容）、`.Capabilities`（`KubeVersion`、`APIVersions`，用于按集群版本分支）。

```yaml [demo/templates/deployment.yaml]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ include "demo.fullname" . }}
spec:
  replicas: {{ .Values.replicaCount }}
  template:
    spec:
      containers:
        - name: {{ .Chart.Name }}
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}"
          env: [{name: LOG_LEVEL, value: {{ .Values.logLevel | quote }}}]
```

常用函数：`include`（引入 `_helpers.tpl` 的命名模板，可接管道）、`tpl`（把字符串当模板再渲染）、`required`（值缺失直接报错，比渲染出空值好排查）、`default`、`quote`、`toYaml` + `nindent`（把结构体缩进写进 YAML）、`lookup`（查询集群对象，慎用，会让渲染依赖集群状态）。

### values 的覆盖顺序

优先级从低到高：Chart 的 `values.yaml` → 父 Chart 的 `values.yaml`（子 Chart 场景）→ `-f` 文件（多个按顺序，后者覆盖前者）→ `--set`。`--set` 优先级最高，也最容易踩坑：

```bash
helm upgrade app ./demo --set env.FOO="a\,b"                  # 逗号要转义，否则被拆成两个键
helm upgrade app ./demo --set-string podAnnotations."prometheus\.io/scrape"="true"   # 键名里的点要转义
helm upgrade app ./demo --set-string image.tag="1.10"         # 否则 1.10 会变成 1.1
```

给 Pod 加 Prometheus 抓取注解是典型例子： `--set-string controller.podAnnotations."prometheus\.io/scrape"="true"`——注解键里带 `/` 和 `.`，不转义就渲染不出预期结构。

### install、upgrade、rollback 与 hooks

```mermaid
%% title: Helm 的渲染、发布与回滚
flowchart LR
  subgraph L_in["输入"]
    c("<b>Chart 模板</b>"):::frontend
    v("<b>values</b><br/>-f / --set"):::frontend
  end
  subgraph L_helm["Helm"]
    r("<b>helm template</b><br/>渲染"):::backend
  end
  subgraph L_cluster["集群"]
    k("<b>kube-apiserver</b>"):::security
    s[("<b>Release Secret</b><br/>v1 … vN")]:::database
  end
  c --> r
  v --> r
  r -- "apply" --> k
  k -- "记录版本" --> s
  s -. "helm rollback" .-> k
```

> 图：每次 install/upgrade 生成一个新 revision 的 Release Secret，rollback 就是拿旧 revision 重新 apply。

`helm upgrade --install` 是幂等的部署入口；`helm history` 列出所有 revision；`helm rollback <release> <revision>` 回到指定版本，它会**生成一个新 revision**而不是删历史。生产上常用 `--atomic`（失败自动回滚，隐含 `--wait`）、`--cleanup-on-fail`（清理本次新建却失败的对象）、`--history-max 10`（限制保留的 revision 数）。

**hooks** 是带注解的普通资源，Helm 在特定时刻 apply 它们：`pre-install`、`post-install`、`pre-upgrade`、`post-upgrade`、`pre-delete`、`post-delete`、`test`。`helm.sh/hook-weight` 控制顺序，`helm.sh/hook-delete-policy` 控制何时删除（`before-hook-creation`、`hook-succeeded`、`hook-failed`）。典型用法是升级前跑一次数据库迁移 Job。

### 依赖、打包与私有仓库

```yaml [demo/Chart.yaml]
apiVersion: v2
name: demo
version: 0.1.0
dependencies:
  - name: redis
    version: "19.x.x"
    repository: oci://harbor.home.arpa/charts   # 依赖可以来自 HTTP 仓库或 OCI 仓库
    condition: redis.enabled      # 由父 values 的开关控制
```

`helm dependency update` 把子 Chart 拉到 `charts/`。分发三步：`helm package demo -d ./repo` 生成 `demo-0.1.0.tgz`；`helm repo index ./repo --url http://<host>` 生成索引，用任意静态服务器托管就是私有仓库；`helm push demo-0.1.0.tgz oci://harbor.home.arpa/charts` 推到 Harbor 的 OCI 仓库，需先 `helm registry login`。

### 生产注意事项

- **values 不是秘密**：Release Secret 里的 values 只是 base64，`helm get values` 有权限就能看。密码应放外部 Secret（`existingSecret`）或走 External Secrets / helm-secrets + SOPS。
- **CRD 不随 upgrade 更新**：`crds/` 只在 install 时安装，升级 Chart 不会升级 CRD，需单独 `kubectl apply`。
- **先 diff 再升级**：`helm diff upgrade`（插件）或 `helm template . | kubectl diff -f -`，比 `--dry-run` 更接近真实结果。
- **固定版本**：`--version` 明确指定 Chart 版本，别让 CI 每次拉到不同的 latest；旧教程里的 `k8s.gcr.io` 镜像地址早已冻结，values 里出现时要换成 `registry.k8s.io`。

## 动手实验

### 实验：从 helm create 到私有仓库，再部署 Harbor

**目标**：生成 Chart、写一个自己的模板、用 values 覆盖默认配置，完成 upgrade / rollback，打包成 HTTP 仓库和 OCI 仓库。

**环境**：Helm 4（Helm 3 也可以，差异见文中说明）；集群有 [Traefik](../platform/loadbalancer)（Ingress 实验）。清单位于 [`labs/delivery/helm/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/helm)。

```bash
helm version --short
```

```text
v4.2.3+g43e8b7f
```

```bash
cd k8s-handbook/labs/delivery/helm
```

**步骤 1 · 创建并检查 Chart**

```bash
helm create demo
```

```bash
find demo -type f | sort
```

```text
demo/.helmignore
demo/Chart.yaml
demo/templates/NOTES.txt
demo/templates/_helpers.tpl
demo/templates/deployment.yaml
demo/templates/hpa.yaml
demo/templates/httproute.yaml
demo/templates/ingress.yaml
demo/templates/service.yaml
demo/templates/serviceaccount.yaml
demo/templates/tests/test-connection.yaml
demo/values.yaml
```

`_helpers.tpl` 里定义了 `demo.fullname`、`demo.labels` 等命名模板，其他模板用 `include` 复用；`values.yaml` 是所有可调参数的默认值。

```bash
helm lint demo && helm template demo ./demo | grep -E '^kind:|image:'
```

```text
==> Linting demo
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
kind: ServiceAccount
kind: Service
kind: Deployment
          image: "nginx:1.16.0"
kind: Pod
          image: busybox
```

镜像 tag `1.16.0` 来自 `Chart.yaml` 的 `appVersion`：模板里写的是 `.Values.image.tag | default .Chart.AppVersion`。最后的 `Pod` 是 `helm test` 用的测试 Pod。

**步骤 2 · 用 values 覆盖默认配置**

```yaml [my-values.yaml]
# 覆盖 helm create 生成的默认值：换成 demoapp 镜像、2 副本、开启 Ingress（Traefik）
replicaCount: 2
image:
  repository: ikubernetes/demoapp
  tag: "v1.0"
logLevel: debug          # 供 templates/configmap.yaml 使用（步骤 3 添加）
service:
  type: ClusterIP
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: helm-demo.home.arpa
      paths:
        - path: /
          pathType: Prefix
```

```bash
helm template demo ./demo -f my-values.yaml | grep -E 'replicas:|image:|ingressClassName|host:'
```

```text
  replicas: 2
          image: "ikubernetes/demoapp:v1.0"
  ingressClassName: traefik
    - host: "helm-demo.home.arpa"
```

`helm template` 只在本地渲染、不碰集群，改模板时先用它检查输出。

**步骤 3 · 写一个自己的模板**

```yaml [configmap.yaml]
{{- /* 复制到 demo/templates/configmap.yaml：把 values 渲染成应用配置 */ -}}
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "demo.fullname" . }}-config
  labels:
    {{- include "demo.labels" . | nindent 4 }}
data:
  LOG_LEVEL: {{ .Values.logLevel | default "info" | quote }}
  REPLICAS: {{ .Values.replicaCount | quote }}
  {{- if .Values.ingress.enabled }}
  PUBLIC_URL: "http://{{ (index .Values.ingress.hosts 0).host }}"
  {{- end }}
```

```bash
cp configmap.yaml demo/templates/ && helm template demo ./demo -f my-values.yaml -s templates/configmap.yaml
```

```text
---
# Source: demo/templates/configmap.yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: demo-config
  labels:
    helm.sh/chart: demo-0.1.0
    app.kubernetes.io/name: demo
    app.kubernetes.io/instance: demo
    app.kubernetes.io/version: "1.16.0"
    app.kubernetes.io/managed-by: Helm
data:
  LOG_LEVEL: "debug"
  REPLICAS: "2"
  PUBLIC_URL: "http://helm-demo.home.arpa"
```

几个常用写法都在这里：`include ... | nindent 4` 复用标签并缩进，`default` 提供缺省值，`quote` 保证输出是字符串，`if` 按开关渲染。

**步骤 4 · 安装**

```bash
helm install demo ./demo -n helm-demo --create-namespace -f my-values.yaml --wait
```

```text
NAME: demo
NAMESPACE: helm-demo
STATUS: deployed
REVISION: 1
NOTES:
1. Get the application URL by running these commands:
  http://helm-demo.home.arpa/
```

```bash
kubectl -n helm-demo get deploy,svc,ingress,cm -l app.kubernetes.io/instance=demo
```

```text
NAME                   READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/demo   2/2     2            2           30s

NAME           TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)   AGE
service/demo   ClusterIP   10.96.140.21   <none>        80/TCP    30s

NAME                             CLASS     HOSTS                 ADDRESS         PORTS   AGE
ingress.networking.k8s.io/demo   traefik   helm-demo.home.arpa   192.168.2.210   80      30s

NAME                    DATA   AGE
configmap/demo-config   3      30s
```

```bash
curl -s -H 'Host: helm-demo.home.arpa' http://192.168.2.210/ | cut -c1-40
```

```text
iKubernetes demoapp v1.0 !! ClientIP: 1
```

`helm get values` 只显示你覆盖的部分，加 `-a` 才是合并后的全量值：

```bash
helm get values demo -n helm-demo | head -5
```

```text
USER-SUPPLIED VALUES:
image:
  repository: ikubernetes/demoapp
  tag: v1.0
ingress:
```

**步骤 5 · upgrade 与 rollback**

```bash
helm upgrade demo ./demo -n helm-demo -f my-values.yaml --set image.tag=v1.1 --rollback-on-failure
```

Helm 4 把 Helm 3 的 `--atomic` 改名为 `--rollback-on-failure`：升级失败（例如新 Pod 起不来）时自动回滚到上一个成功版本。

再故意做一次失败的升级——镜像不存在：

```bash
helm upgrade demo ./demo -n helm-demo -f my-values.yaml --set image.tag=v9.9 --rollback-on-failure --timeout 60s
```

```text
Error: UPGRADE FAILED: release demo failed, and has been rolled back due to rollback-on-failure being set: context deadline exceeded
```

```bash
helm history demo -n helm-demo
```

```text
REVISION   UPDATED                    STATUS       CHART        APP VERSION   DESCRIPTION
1          Mon Dec  1 13:00:00 2026   superseded   demo-0.1.0   1.16.0        Install complete
2          Mon Dec  1 13:01:00 2026   superseded   demo-0.1.0   1.16.0        Upgrade complete
3          Mon Dec  1 13:02:00 2026   failed       demo-0.1.0   1.16.0        Upgrade "demo" failed: context deadline exceeded
4          Mon Dec  1 13:03:00 2026   deployed     demo-0.1.0   1.16.0        Rollback to 2
```

手动回滚到第一个版本：

```bash
helm rollback demo 1 -n helm-demo && kubectl -n helm-demo get deploy demo -o jsonpath='{..image}'; echo
```

```text
Rollback was a success! Happy Helming!
ikubernetes/demoapp:v1.0
```

回滚不会删除历史，而是以 revision 1 的内容生成新的 revision 5。查看任一版本实际下发的清单：`helm get manifest demo -n helm-demo --revision 2`。

**步骤 6 · 打包成 HTTP 仓库**

```bash
helm package demo -d ./repo && helm repo index ./repo --url http://127.0.0.1:8879
```

```text
Successfully packaged chart and saved it to: repo/demo-0.1.0.tgz
```

`index.yaml` 就是仓库的目录：每个 Chart 的名字、版本、下载地址和摘要。任何静态 HTTP 服务器都能当 Helm 仓库：

```bash
python3 -m http.server 8879 -d ./repo &
```

```bash
helm repo add local http://127.0.0.1:8879 && helm search repo local/demo
```

```text
NAME         CHART VERSION   APP VERSION   DESCRIPTION
local/demo   0.1.0           1.16.0        A Helm chart for Kubernetes
```

**步骤 7 · 推送到 OCI 仓库（Harbor）**

Harbor 2.x 原生支持 OCI 格式的 Chart，不需要 `index.yaml`。按 [Harbor](../platform/harbor) 部署好后，先在 Harbor 界面创建项目 `charts`：

```bash
helm registry login harbor.home.arpa -u admin
```

```bash
helm push repo/demo-0.1.0.tgz oci://harbor.home.arpa/charts
```

```text
Pushed: harbor.home.arpa/charts/demo:0.1.0
Digest: sha256:4f2c...e9a0
```

```bash
helm show chart oci://harbor.home.arpa/charts/demo --version 0.1.0 | head -3
```

自签名证书时，加 `--ca-file harbor.crt`（`helm registry login` 和 `helm push` 都支持）。OCI 仓库直接按地址安装，不需要 `helm repo add`：

```bash
helm install demo2 oci://harbor.home.arpa/charts/demo --version 0.1.0 -n helm-demo -f my-values.yaml --set ingress.enabled=false
```

**步骤 8 · 用 Helm 部署真实软件：Harbor**

Harbor 的完整 values（clusterIP 暴露、NFS 持久化、Traefik 入口）和部署步骤见 [Harbor](../platform/harbor)。它展示了生产中使用第三方 Chart 的常规流程：`helm show values` 导出默认值 → 只保留需要改的部分写成自己的 values 文件 → `helm upgrade --install` → 把 values 文件放进 Git。

```bash
helm show values harbor/harbor --version 1.19.4 | grep -nE '^(expose|externalURL|persistence|harborAdminPassword):'
```

**步骤 9 · 清理**

```bash
kill %1 2>/dev/null; helm uninstall demo demo2 -n helm-demo; kubectl delete namespace helm-demo
```

```bash
helm repo remove local; rm -rf demo repo
```

### 验证清单

- [ ] `helm list -n helm-demo` 能看到 demo，`STATUS=deployed`
- [ ] `helm history demo -n helm-demo` 中有一次 `failed` 升级和随后的自动回滚
- [ ] `kubectl -n helm-demo get deploy demo -o jsonpath='{..image}'` 显示回滚后的 tag
- [ ] `helm search repo local/demo` 能查到刚打包的 Chart
- [ ] `helm push` 到 Harbor 成功，能用 `oci://` 地址安装

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| `cannot re-use a name that is still in use` | 同名 Release 已存在（可能在 `failed` 状态） | `helm list -a` 确认后 `helm uninstall`，日常用 `helm upgrade --install` |
| 渲染结果出现 `<no value>` | values 路径写错、子 Chart 未传 `global` | `helm get values -a` 对照 `values.yaml`；用 `required` 让缺失直接报错 |
| `--set` 的值没生效 | 键名含 `.` 未转义，或数字被转成 int | 改用 `--set-string`，键名写成 `a\.b` |
| upgrade 后 Pod 没更新 | 模板没引用改动的值（镜像 tag 写死） | `helm get manifest` 与 `helm template` 对比，确认渲染结果真的变了 |
| `--atomic` 超时回滚 | `--timeout` 太短、镜像拉取慢、readiness 未就绪 | 提高 `--timeout`；`kubectl -n <ns> get pod,events` 看卡在哪 |

## 进阶挑战

1. 加一个 `templates/configmap.yaml`，用 `toYaml` + `nindent` 把 `.Values.env` 渲染成 ConfigMap 的 `data`，再用 `checksum/config` 注解触发滚动更新。
2. 加一个 `post-install` hook Job 打印访问地址，并用 `helm.sh/hook-delete-policy` 控制它何时被清理。
3. 用 `helm dependency update` 引入 redis 子 Chart，通过 `condition` 在 `prod` 环境关掉它。

## 小结

- Chart 是模板包，Release 是安装实例，Values 是覆盖层，Repository 是分发渠道，四者职责不同。
- 模板靠 `.Values` / `.Release` / `.Chart` / `.Capabilities` 拿上下文，`include` + `nindent` 是组织 YAML 的主力。
- 覆盖顺序是「Chart 默认 < `-f` < `--set`」，`--set` 的转义与类型是最高频的坑。
- upgrade 产生新 revision，rollback 以旧 revision 生成更新的 revision；`--atomic` 把失败变成自动回滚。

## 延伸阅读

- [Helm 官方文档](https://helm.sh/docs/)
- [Chart 模板指南](https://helm.sh/docs/chart_template_guide/)
- [原仓库示例：helm-examples](https://github.com/iKubernetes/learning-k8s/tree/master/helm-examples)
- 相关章节：[Jenkins 流水线](jenkins)、[备份与恢复：Velero](../platform/backup)
