---
level: "L4 · 实战"
difficulty: "入门到进阶"
duration: "90 分钟"
prereq: "Deployment、Service、Ingress"
---

# Helm 与包管理

> 装了十几个组件之后，`kubectl apply -f` 的清单会变成一堆没人敢改的 YAML：镜像 tag 散落在十几处，回滚靠翻 Git 历史，环境差异靠复制目录。Helm 把「一组资源」打包成带版本、带默认值、可参数化的 Chart，再用 Release 记录每一次变更。本章给一个可以直接 `helm install` 的完整 Chart，再从渲染管线讲到三方合并，最后完成升级、回滚、hooks、依赖与 OCI 分发。

## 你将学到

- Chart、Release、Repository、Values 四个对象各自解决什么问题、存在哪
- 渲染管线：模板拿到哪些内置对象、常用函数怎么用、values 按什么顺序合并
- Release Secret 里存了什么，`upgrade` / `rollback` 为什么能回退
- 三方合并（three-way merge）对升级意味着什么，哪些字段会升级失败
- hooks 的九个时机、权重与清理策略
- 从体检、安装、升级、回滚、测试到打包推送的完整动手路径

## 为什么需要它

Kubernetes 的声明式 API 解决了「描述期望状态」，但没解决「分发与复用」。一个 ingress-nginx 有十几个资源、几十个可调参数；不同环境要改镜像 tag、副本数、存储类、域名。用原始 YAML 只能复制目录，Kustomize 擅长 patch 却不擅长「打包 + 版本 + 依赖」。

Helm 的定位是 Kubernetes 的包管理器：

- **Chart** 是模板化的资源包，把「一组资源」当成一个可版本化的产物；
- **Values** 是可覆盖的默认配置，把环境差异收进一个文件；
- **Release** 是一次安装的实例与版本记录，让回滚成为一条命令；
- **Repository** 是分发渠道，HTTP 目录或 OCI 仓库都能存 Chart。

Helm 3 移除了服务端组件 Tiller，CLI 直接用 kubeconfig 与 API Server 交互，权限模型回到 RBAC。Helm 4 延续了这套模型，主要变化在命令与默认值（例如 `--atomic` 改名为 `--rollback-on-failure`），概念没有变。Helm 3 的最后一个功能版本已于 2026-09-09 发布，安全补丁只维护到 2027-02-10，本章以 Helm 4 为基线。

## 核心概念

### 四个对象

| 概念 | 是什么 | 存在哪 |
| --- | --- | --- |
| Chart | 模板 + 默认值 + 元数据的目录或压缩包 | 仓库、OCI 仓库或本地 |
| Release | 一个 Chart 在集群中的一次安装实例 | 命名空间内的 Secret（默认） |
| Repository | 存放 Chart 包与 `index.yaml` 的 HTTP/OCI 服务 | 远端 |
| Values | 覆盖 Chart 默认值的配置 | `values.yaml`、`-f`、`--set` |

### Chart 目录结构

```text [demo/]
demo/
├── Chart.yaml            # 名称、version、appVersion、依赖声明
├── values.yaml           # 默认值
├── values-dev.yaml       # 环境覆盖（不打包进 Chart，见 .helmignore）
├── values-prod.yaml
├── charts/               # 子 Chart，helm dependency update 生成
├── crds/                 # 只安装、不随 upgrade 升级的 CRD
└── templates/            # 资源模板 + _helpers.tpl + NOTES.txt
    ├── _helpers.tpl
    ├── configmap.yaml
    ├── deployment.yaml
    ├── service.yaml
    ├── ingress.yaml
    ├── hooks/            # 带 helm.sh/hook 注解的 Job
    └── tests/            # helm test 用的 Pod
```

`Chart.yaml` 里的 `version` 是 Chart 自身版本，`appVersion` 是被打包应用的版本，两者独立演进——`helm search repo` 展示的是前者，`helm list` 的 `APP VERSION` 列展示的是后者。

| 文件 | 作用 | 备注 |
| --- | --- | --- |
| `Chart.yaml` | 元数据与依赖 | `apiVersion: v2`；`kubeVersion` 做集群版本门槛 |
| `values.yaml` | 默认值 | 必须能独立渲染出可用结果 |
| `templates/_helpers.tpl` | 命名模板 | 名称、标签、ServiceAccount、公共地址 |
| `templates/NOTES.txt` | 安装后输出 | 可以带模板逻辑，别写死域名 |
| `crds/` | CRD 定义 | 升级不会更新，见后文 |

### 渲染：模板拿到什么

`templates/` 里是 Go template。渲染时能拿到四个内置对象：

| 对象 | 内容 | 典型用法 |
| --- | --- | --- |
| `.Values` | 合并后的 values | `.Values.replicaCount`、`.Values.image.tag` |
| `.Release` | `Name`、`Namespace`、`Revision`、`IsInstall`、`IsUpgrade`、`Service` | 资源命名、条件分支 |
| `.Chart` | `Chart.yaml` 的内容 | `.Chart.AppVersion`、`.Chart.Name` |
| `.Capabilities` | `KubeVersion`、`APIVersions` | 按集群版本选择 apiVersion |

常用函数：

- `include`：引入 `_helpers.tpl` 的命名模板，可接管道，比 `template` 灵活；
- `tpl`：把字符串当模板再渲染一次，适合把 values 里的模板片段渲染出来；
- `required`：值缺失时直接报错，比渲染出空值好排查；
- `default`、`quote`、`toYaml` + `nindent`：默认值、字符串化、把结构体按缩进写进 YAML；
- `lookup`：查询集群里的真实对象，慎用——会让渲染结果依赖集群状态，`helm template` 拿到的是空值。

一次 `helm upgrade` 的渲染与提交顺序：

```mermaid
%% title: 一次 Helm 发布：从模板到 Release 记录
flowchart TB
  t["Chart 模板<br/>templates/"]:::frontend
  v["values<br/>默认值 + -f + --set"]:::frontend
  r["helm 渲染<br/>Go template + 内置函数"]:::backend
  d["lint / diff / dry-run<br/>先看差异"]:::security
  a["kube-apiserver<br/>三方合并后写入"]:::security
  s[("Release Secret<br/>revision N")]:::database

  t --> r
  v --> r
  r --> d
  d --> a
  a --> s
```

> 图：模板与 values 合成清单，确认差异后提交，最终把本次发布的元数据写进 Release Secret。

### values 的覆盖顺序

优先级从低到高：

1. Chart 的 `values.yaml`；
2. 父 Chart 的 `values.yaml`（子 Chart 场景，`global` 会向下传递）；
3. `-f` 文件，多个按出现顺序，后者覆盖前者；
4. `--set` / `--set-string` / `--set-file`，优先级最高。

| 写法 | 结果 | 说明 |
| --- | --- | --- |
| `-f values-dev.yaml` | 覆盖默认值 | 推荐：可进 Git、可 review |
| `--set image.tag=1.10` | 变成数字 `1.1` | 类型误判，用 `--set-string` |
| `--set env.FOO="a\,b"` | 逗号被转义 | 不转义会被拆成两个键 |
| `--set podAnnotations."prometheus\.io/scrape"=true` | 键名保住 | 键里的点必须转义 |
| `--set-file config=./app.conf` | 文件内容当值 | 适合塞配置片段 |

`--set` 的优先级最高，也最容易踩坑。生产上更推荐把差异写进 values 文件，`--set` 只用于流水线里注入镜像 tag 这类单值。

### Release 与 revision

每次 `install` / `upgrade` / `rollback` 都会在 Release 所在命名空间写一个新 Secret：

```bash
kubectl -n helm-demo get secret -l owner=helm
```

```text
NAME                       TYPE                 DATA   AGE
sh.helm.release.v1.demo.v1   helm.sh/release.v1   1      3m
sh.helm.release.v1.demo.v2   helm.sh/release.v1   1      90s
```

Secret 名固定为 `sh.helm.release.v1.<release>.v<revision>`，`data.release` 是 gzip + base64 的整个 Release 对象：渲染后的 manifest、合并后的 values、Chart 元数据、状态与时间。

```bash
kubectl -n helm-demo get secret sh.helm.release.v1.demo.v2 \
  -o jsonpath='{.data.release}' | base64 -d | base64 -d | gzip -d | head -c 400
```

```text
{"name":"demo","info":{"first_deployed":"...","last_deployed":"...","status":"deployed"},
 "chart":{"metadata":{"name":"demo","version":"0.2.0"}...},"manifest":"---\n# Source: demo/templates/service.yaml...
```

Release 的状态机：

```mermaid
%% title: Release 的 revision 与回滚
flowchart TB
  i["helm install<br/>revision 1"]:::backend
  u["helm upgrade<br/>revision 2"]:::backend
  f["升级失败<br/>Pod 未 Ready"]:::security
  rb["helm rollback<br/>以旧内容生成新 revision"]:::security
  h[("Release Secret<br/>revision 1 … N")]:::database

  i --> h
  u --> h
  u --> f
  f --> rb
  rb --> h
```

> 图：回滚不删除历史，而是拿旧 revision 的内容生成一个更新的 revision；`helm history` 能看到完整的失败与回滚记录。

几个直接影响运维的参数：

- `--history-max 10`：每个 Release 最多保留 10 个 revision，避免 Secret 无限增长；
- `--wait`：等 Deployment、StatefulSet、Service 等就绪再返回，CI 里应默认打开；
- `--timeout 5m`：等待上限；
- `--rollback-on-failure`（Helm 3 的 `--atomic`）：失败自动回滚，隐含 `--wait`；
- `--cleanup-on-fail`：清理本次新建但失败的对象。

### upgrade 为什么能回退：三方合并

Helm 不是「删掉再重建」，而是像 `kubectl apply` 一样算三方合并补丁（three-way merge patch）：

- **旧 manifest**：上一个成功 revision 里记录的内容；
- **新 manifest**：本次模板渲染出来的内容；
- **live 对象**：集群当前的实际情况。

补丁只改「新旧 manifest 之间变化了」且「live 没被人改过」的字段。这带来两个必须知道的结果：

1. 集群里由其他控制器负责的字段（HPA 改的 `replicas`、Service 分配的 `clusterIP`、准入 Webhook 注入的 sidecar）通常会被保留；
2. 从模板里删掉的字段，只有 live 值和旧 manifest 一致时才会被删除；如果被人手改过，Helm 会尊重 live，不做删除。

这解释了最常见的升级失败：**不可变字段被改**。Deployment 的 `spec.selector`、StatefulSet 的 `volumeClaimTemplates`、Job 的 `spec.template`、Service 的 `clusterIP` 都属于此类——升级会直接报 `field is immutable`。

```text
Error: UPGRADE FAILED: cannot patch "demo" with kind Deployment:
Deployment.apps "demo" is invalid: spec.selector: Invalid value: ...: field is immutable
```

处理方式是改资源名（`nameOverride`/`fullnameOverride`）或先 `kubectl delete` 再装；`--force` 会用 replace 重建资源，代价是短暂中断。

### hooks 的时机

hooks 是带注解的普通资源，Helm 在特定阶段 apply / delete 它们：

```yaml
annotations:
  "helm.sh/hook": pre-install,pre-upgrade
  "helm.sh/hook-weight": "-5"
  "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
```

| hook | 时机 | 典型用途 |
| --- | --- | --- |
| `pre-install` | 资源提交前 | 建库、准备 Secret |
| `post-install` | 资源就绪后 | 初始化数据、发通知 |
| `pre-upgrade` | 升级前 | 数据库迁移、备份 |
| `post-upgrade` | 升级后 | 冒烟测试、刷新缓存 |
| `pre-rollback` / `post-rollback` | 回滚前后 | 回滚前的反向迁移 |
| `pre-delete` / `post-delete` | 卸载前后 | 清理外部资源、最后备份 |
| `test` | `helm test` 时 | 连通性验证 |

`helm.sh/hook-weight` 控制同一阶段内的顺序（小的先跑），`helm.sh/hook-delete-policy` 控制何时删除：`before-hook-creation`（下次运行前删旧的）、`hook-succeeded`、`hook-failed`。

一次升级中，hook 与资源提交的相对位置：

```mermaid
%% title: 升级时 hook 与资源提交的顺序
flowchart LR
  a["pre-upgrade Job<br/>迁移 / 备份"]:::security
  b["提交模板资源<br/>Deployment 滚动"]:::backend
  c["post-upgrade<br/>冒烟测试"]:::cloud
  d["helm test<br/>Pod 验证"]:::frontend

  a --> b
  b --> c
  c --> d
```

> 图：迁移失败会阻塞本次升级；测试 Pod 独立于发布流程，可以随时重复跑。

### 依赖与分发

子 Chart 在 `Chart.yaml` 里声明，`helm dependency update` 拉到 `charts/`：

```yaml [Chart.yaml]
apiVersion: v2
name: shop
version: 0.3.0
dependencies:
  - name: redis
    version: ">=19.0.0 <21.0.0"
    repository: oci://harbor.home.arpa/charts
    condition: redis.enabled      # 由父 values 的开关控制
    tags:
      - cache
```

父 values 可以直接给子 Chart 传值：

```yaml [values.yaml]
redis:
  enabled: true
  architecture: standalone
  auth:
    enabled: false
  master:
    persistence:
      size: 2Gi
```

`condition` 指向父 values 里的布尔值，`tags` 可以一次开关一组依赖；`global` 下的键会传给所有子 Chart。

分发有三条路：

1. `helm package demo -d ./dist` 打出 `demo-0.2.0.tgz`；
2. `helm repo index ./dist --url http://<host>` 生成 `index.yaml`，任何静态服务器都能当仓库；
3. `helm push dist/demo-0.2.0.tgz oci://harbor.home.arpa/charts` 推到 OCI 仓库，不需要 `index.yaml`。

## 一个完整、可运行的 Chart

下面的 Chart 就在 [`labs/delivery/helm/demo/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/helm/demo)，每个文件都能直接 `helm lint` / `helm template`。它覆盖了日常最常用的部分：命名模板、标签、ConfigMap、Deployment、Service、Ingress、`checksum/config`、迁移 hook 和测试 Pod。

### Chart.yaml

```yaml [demo/Chart.yaml]
apiVersion: v2
name: demo
description: K8s 手册的 Helm 示例应用
type: application
version: 0.2.0
appVersion: "v1.0"
kubeVersion: ">=1.27.0-0"
```

### values.yaml

```yaml [demo/values.yaml]
replicaCount: 2

image:
  repository: ikubernetes/demoapp
  tag: ""                 # 为空时回退到 appVersion
  pullPolicy: IfNotPresent

logLevel: info
publicUrl: ""             # 为空时按 ingress 的第一个 host 推导

serviceAccount:
  create: true
  name: ""

podAnnotations: {}
podLabels: {}
podSecurityContext:
  runAsNonRoot: true
  runAsUser: 1000
  fsGroup: 1000
securityContext:
  allowPrivilegeEscalation: false
  capabilities:
    drop: [ALL]

service:
  type: ClusterIP
  port: 80

ingress:
  enabled: false
  className: traefik
  annotations: {}
  hosts:
    - host: helm-demo.home.arpa
      paths:
        - path: /
          pathType: Prefix
  tls: []

resources:
  requests: { cpu: 50m, memory: 64Mi }
  limits: { cpu: 200m, memory: 128Mi }

probes:
  readiness: { path: /readyz, initialDelaySeconds: 3, periodSeconds: 5 }
  liveness: { path: /livez, initialDelaySeconds: 10, periodSeconds: 10 }

env: []
envFrom: []
existingSecret: ""        # 非空时从外部 Secret 注入 SECRET_KEY

maintenance:
  enabled: true
  image: busybox:1.36
  backoffLimit: 1
```

### templates/_helpers.tpl

命名模板集中在 `_helpers.tpl`，其他文件只 `include`：

```yaml [demo/templates/_helpers.tpl]
{{- define "demo.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "demo.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "demo.labels" -}}
helm.sh/chart: {{ include "demo.chart" . }}
app.kubernetes.io/name: {{ include "demo.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "demo.selectorLabels" -}}
app.kubernetes.io/name: {{ include "demo.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
```

核心是 `demo.fullname`：Release 名已经包含 Chart 名时不重复拼接（`demo` 而不是 `demo-demo`），其余情况用 `release-chart`。它是所有资源名的唯一来源，改名时只改一处。

### ConfigMap：把 values 变成配置

```yaml [demo/templates/configmap.yaml]
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ include "demo.fullname" . }}-config
  labels:
    {{- include "demo.labels" . | nindent 4 }}
data:
  LOG_LEVEL: {{ .Values.logLevel | quote }}
  REPLICAS: {{ .Values.replicaCount | quote }}
  PUBLIC_URL: {{ include "demo.publicUrl" . | quote }}
```

`PUBLIC_URL` 来自另一个命名模板：有 `publicUrl` 用它，开了 Ingress 用第一个 host，否则回退到集群内 DNS。这类「推导逻辑」放在 `_helpers.tpl`，模板里只调用，比在 YAML 里堆 `if` 好读。

### Deployment：checksum 触发滚动

```yaml [demo/templates/deployment.yaml]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ include "demo.fullname" . }}
  labels:
    {{- include "demo.labels" . | nindent 4 }}
spec:
  replicas: {{ .Values.replicaCount }}
  selector:
    matchLabels:
      {{- include "demo.selectorLabels" . | nindent 6 }}
  template:
    metadata:
      annotations:
        # 配置内容一变，Pod 模板跟着变，触发滚动更新
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
    spec:
      serviceAccountName: {{ include "demo.serviceAccountName" . }}
      containers:
        - name: {{ .Chart.Name }}
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}"
          ports:
            - name: http
              containerPort: 80
          envFrom:
            - configMapRef:
                name: {{ include "demo.fullname" . }}-config
          {{- if .Values.existingSecret }}
          env:
            - name: SECRET_KEY
              valueFrom:
                secretKeyRef:
                  name: {{ .Values.existingSecret }}
                  key: SECRET_KEY
          {{- end }}
          readinessProbe:
            httpGet:
              path: {{ .Values.probes.readiness.path }}
              port: http
          livenessProbe:
            httpGet:
              path: {{ .Values.probes.liveness.path }}
              port: http
          resources:
            {{- toYaml .Values.resources | nindent 12 }}
```

`checksum/config` 是 Helm 最实用的一个技巧：它把 ConfigMap 渲染结果做 sha256，写进 Pod 模板注解。`helm upgrade` 改了 `logLevel`，ConfigMap 变、注解变、Deployment 的 `spec.template` 变，才会触发滚动；否则 kubectl 只看镜像，Pod 根本不会重启。

### Service 与 Ingress

```yaml [demo/templates/service.yaml]
apiVersion: v1
kind: Service
metadata:
  name: {{ include "demo.fullname" . }}
  labels:
    {{- include "demo.labels" . | nindent 4 }}
spec:
  type: {{ .Values.service.type }}
  ports:
    - name: http
      port: {{ .Values.service.port }}
      targetPort: http
  selector:
    {{- include "demo.selectorLabels" . | nindent 4 }}
```

```yaml [demo/templates/ingress.yaml]
{{- if .Values.ingress.enabled -}}
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: {{ include "demo.fullname" . }}
  {{- with .Values.ingress.annotations }}
  annotations:
    {{- toYaml . | nindent 4 }}
  {{- end }}
spec:
  {{- with .Values.ingress.className }}
  ingressClassName: {{ . }}
  {{- end }}
  rules:
    {{- range .Values.ingress.hosts }}
    - host: {{ .host | quote }}
      http:
        paths:
          {{- range .paths }}
          - path: {{ .path }}
            pathType: {{ .pathType }}
            backend:
              service:
                name: {{ include "demo.fullname" $ }}
                port:
                  name: http
          {{- end }}
    {{- end }}
{{- end }}
```

注意 `range` 里的 `$`：进入循环后 `.` 变成当前元素，要拿根上下文必须用 `$`。

### 迁移 hook 与测试

```yaml [demo/templates/hooks/pre-upgrade-migrate.yaml]
{{- if .Values.maintenance.enabled -}}
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ include "demo.fullname" . }}-migrate
  annotations:
    "helm.sh/hook": pre-install,pre-upgrade
    "helm.sh/hook-weight": "-5"
    "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
spec:
  backoffLimit: {{ .Values.maintenance.backoffLimit }}
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: migrate
          image: {{ .Values.maintenance.image | quote }}
          command:
            - sh
            - -c
            - 'echo "migrate schema at $(date -u +%FT%TZ)"'
{{- end }}
```

```yaml [demo/templates/tests/test-connection.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: {{ include "demo.fullname" . }}-test-connection
  annotations:
    "helm.sh/hook": test
    "helm.sh/hook-delete-policy": before-hook-creation,hook-succeeded
spec:
  restartPolicy: Never
  containers:
    - name: wget
      image: busybox:1.36
      command: ["wget"]
      args: ["-qO-", "http://{{ include "demo.fullname" . }}:{{ .Values.service.port }}/"]
```

### 渲染一下

```bash
cd k8s-handbook/labs/delivery/helm/demo
helm lint .
```

```text
==> Linting .
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
```

```bash
helm template demo . -n helm-demo -f values-dev.yaml --show-only templates/deployment.yaml | sed -n '20,34p'
```

```text
  template:
    metadata:
      annotations:
        checksum/config: 6fcc416be1f012aa3b355b7cfec4c567392f46ff39292c952ba34bed984e14bc
```

到这里已经能看出模板的结果，不用碰集群。

## 动手实验

**目标**：从零安装这个 Chart，完成升级、失败回滚、hooks、测试与打包分发。

**环境**：1.27+ 集群；已装 [Traefik](../platform/loadbalancer)（Ingress 实验用）；Helm 4（Helm 3.14+ 也能跑，`--rollback-on-failure` 换成 `--atomic`；Helm 3 安全补丁 2027-02-10 截止，不建议新环境再用）；清单位于 [`labs/delivery/helm/demo/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/helm/demo)。

<StepRows
  title="从源码到生产：Helm 的六个动作"
  :steps="[
    '1 helm lint<br/>语法与规范|security',
    '2 helm template<br/>本地渲染|backend',
    '3 helm diff<br/>对比集群|security',
    '4 helm upgrade<br/>提交并等待|cloud',
    '5 helm test<br/>连通性验证|frontend',
    '6 package + push<br/>打包分发|database',
  ]"
  :per-row="3"
/>

> 图：日常发布固定走这六步；前两步不碰集群，适合放进 CI 的 PR 阶段。

### 实验一 · 体检与渲染

**目标**：在安装前确认 Chart 能渲染、能通过 lint，并看清 values 如何影响输出。

```bash
helm version --short
```

```text
v4.2.3+g43e8b7f
```

```bash
cd k8s-handbook/labs/delivery/helm/demo && helm lint .
```

```text
==> Linting .
[INFO] Chart.yaml: icon is recommended

1 chart(s) linted, 0 chart(s) failed
```

```bash
helm template demo . -n helm-demo -f values-dev.yaml | grep -E '^kind:|replicas:|image:|host:'
```

```text
kind: ServiceAccount
kind: ConfigMap
kind: Service
kind: Deployment
  replicas: 1
          image: "ikubernetes/demoapp:v1.0"
kind: Ingress
    - host: "demo-dev.home.arpa"
kind: Pod
kind: Job
```

`helm template` 只在本地渲染、不连集群；`--show-only` 可以只看单个文件：

```bash
helm template demo . -n helm-demo -f values-dev.yaml --show-only templates/configmap.yaml
```

```text
data:
  LOG_LEVEL: "debug"
  REPLICAS: "1"
  PUBLIC_URL: "http://demo-dev.home.arpa"
```

### 实验二 · 安装并访问

**目标**：用 dev values 安装，确认所有资源就绪、hook 跑过、页面可访问。

```bash
helm upgrade --install demo . -n helm-demo --create-namespace \
  -f values-dev.yaml --rollback-on-failure --wait --timeout 5m
```

```text
NAME: demo
NAMESPACE: helm-demo
STATUS: deployed
REVISION: 1
NOTES:
demo 0.2.0 已安装到命名空间 helm-demo。

访问地址：
  http://demo-dev.home.arpa
```

`--wait` 会等到 Deployment 可用才返回；`--rollback-on-failure` 让失败自动回滚。安装时 `pre-install` hook 先跑，迁移 Job 成功后才提交资源：

```bash
kubectl -n helm-demo get deploy,svc,ingress,cm,sa -l app.kubernetes.io/instance=demo
```

```text
NAME                   READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/demo   1/1     1            1           45s

NAME           TYPE        CLUSTER-IP     PORT(S)   AGE
service/demo   ClusterIP   10.96.140.21   80/TCP    45s

NAME                             CLASS     HOSTS                 ADDRESS         PORTS
ingress.networking.k8s.io/demo   traefik   demo-dev.home.arpa    192.168.2.210   80

NAME                    DATA   AGE
configmap/demo-config   3      45s
```

验证入口（实验环境用 VIP + Host 头，不依赖 DNS）：

```bash
curl -s -H 'Host: demo-dev.home.arpa' http://192.168.2.210/ | cut -c1-40
```

```text
iKubernetes demoapp v1.0 !! ClientIP: 1
```

`helm get values` 只显示你覆盖的部分，`-a` 才是合并后的全量：

```bash
helm get values demo -n helm-demo
```

```text
USER-SUPPLIED VALUES:
ingress:
  className: traefik
  enabled: true
  hosts:
  - host: demo-dev.home.arpa
    paths:
    - path: /
      pathType: Prefix
logLevel: debug
replicaCount: 1
resources:
  limits:
    cpu: 100m
    memory: 64Mi
  requests:
    cpu: 20m
    memory: 32Mi
```

### 实验三 · values 分层与 `--set` 的坑

**目标**：同一张 Chart 用两套 values 产出不同结果，并看清 `--set` 的类型与转义陷阱。

```bash
helm template demo . -n helm-demo -f values-prod.yaml | grep -E 'replicas:|image:|secretName|SECRET_KEY'
```

```text
  replicas: 3
          image: "ikubernetes/demoapp:v1.1"
            - name: SECRET_KEY
      secretName: demo-tls
```

数字陷阱：`--set image.tag=1.10` 会被当成浮点数，渲染成 `1.1`：

```bash
helm template demo . -n helm-demo -f values-dev.yaml --set image.tag=1.10 | grep 'image:'
```

```text
          image: "ikubernetes/demoapp:1.1"
```

```bash
helm template demo . -n helm-demo -f values-dev.yaml --set-string image.tag=1.10 | grep 'image:'
```

```text
          image: "ikubernetes/demoapp:1.10"
```

键名里的点同样要转义；给 Pod 加 Prometheus 注解时写成：

```bash
--set podAnnotations."prometheus\.io/scrape"=true
```

生产上更稳的做法是把差异写进 `values-prod.yaml`，`--set` 只注入流水线生成的镜像 tag。

### 实验四 · 改配置触发滚动、升级与回滚

**目标**：看到 `checksum/config` 让 Pod 滚动，再做一次失败升级并回滚。

```bash
helm upgrade demo . -n helm-demo -f values-dev.yaml --set logLevel=warn --wait
```

```text
Release "demo" has been upgraded. Happy Helming!
NAME: demo
STATUS: deployed
REVISION: 2
```

```bash
kubectl -n helm-demo get rs -l app.kubernetes.io/instance=demo
```

```text
NAME              DESIRED   CURRENT   READY   AGE
demo-6f8c9d7b4    1         1         1       20s
demo-5c7b9f6d8    0         0         0       3m
```

只改了一个日志级别，ConfigMap 内容变、`checksum/config` 变、Pod 模板变，于是出现新 ReplicaSet——这就是「配置变更触发滚动」的完整因果。

```bash
kubectl -n helm-demo get cm demo-config -o jsonpath='{.data.LOG_LEVEL}'; echo
```

```text
warn
```

现在故意做一次失败升级（镜像不存在）：

```bash
helm upgrade demo . -n helm-demo -f values-dev.yaml \
  --set image.tag=v9.9 --rollback-on-failure --timeout 60s
```

```text
Error: UPGRADE FAILED: release demo failed, and has been rolled back due to
rollback-on-failure being set: context deadline exceeded
```

```bash
helm history demo -n helm-demo
```

```text
REVISION   UPDATED                  STATUS       CHART        APP VERSION   DESCRIPTION
1          ...                      superseded   demo-0.2.0   v1.0          Install complete
2          ...                      superseded   demo-0.2.0   v1.0          Upgrade complete
3          ...                      failed       demo-0.2.0   v1.0          Upgrade "demo" failed
4          ...                      deployed     demo-0.2.0   v1.0          Rollback to 2
```

手动回滚到任意版本：

```bash
helm rollback demo 1 -n helm-demo --wait
```

```text
Rollback was a success! Happy Helming!
```

```bash
kubectl -n helm-demo get deploy demo -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
```

```text
ikubernetes/demoapp:v1.0
```

回滚不删历史，而是以 revision 1 的内容生成 revision 5。查看某次发布实际下发的清单：

```bash
helm get manifest demo -n helm-demo --revision 2 | head -20
```

### 实验五 · hooks 与 `helm test`

**目标**：确认迁移 Job 在安装/升级前执行，测试 Pod 能独立验证连通性。

```bash
kubectl -n helm-demo get job -l app.kubernetes.io/instance=demo
```

```text
No resources found in helm-demo namespace.
```

Job 被 `hook-succeeded` 策略删掉了——验证「跑过」要看 Release 或事件：

```bash
kubectl -n helm-demo get events --field-selector reason=Completed | grep -i migrate | tail -3
```

```bash
helm test demo -n helm-demo
```

```text
NAME: demo
LAST DEPLOYED: ...
TEST SUITE:     demo-test-connection
Last Started:   ...
Last Completed: ...
Phase:          Succeeded
```

`helm test` 会创建带 `helm.sh/hook: test` 注解的 Pod，跑完按策略清理；它不依赖发布流程，可以随时重复执行。

### 实验六 · 子 Chart 依赖（可选）

**目标**：给 Chart 加一个 redis 子 Chart，用 `condition` 开关。

需要能访问外部 Chart 仓库。先在 `Chart.yaml` 追加：

```yaml [demo/Chart.yaml]
dependencies:
  - name: redis
    version: ">=19.0.0 <21.0.0"
    repository: https://charts.bitnami.com/bitnami
    condition: redis.enabled
```

```bash
helm dependency update .
```

```text
Hang tight while we grab the latest from your chart repositories...
Update Complete. ⎈Happy Helming!⎈
Saving 1 charts
Downloading redis from repo https://charts.bitnami.com/bitnami
```

```bash
helm template demo . -n helm-demo -f values-dev.yaml --set redis.enabled=true | grep -c 'kind:'
```

父 values 里 `redis.enabled` 为 `false` 时，子 Chart 完全不渲染；为 `true` 时它的资源会一起提交，前缀是 `demo-redis`。

### 实验七 · 打包与分发

**目标**：产出 `.tgz`，分别用 HTTP 仓库和 OCI 仓库安装。

```bash
helm package . -d ./dist
```

```text
Successfully packaged chart and saved it to: dist/demo-0.2.0.tgz
```

HTTP 仓库（任意静态服务器）：

```bash
helm repo index dist --url http://127.0.0.1:8879
python3 -m http.server 8879 -d dist &
helm repo add local http://127.0.0.1:8879
helm search repo local/demo
```

```text
NAME         CHART VERSION   APP VERSION   DESCRIPTION
local/demo   0.2.0           v1.0          K8s 手册的 Helm 示例应用
```

OCI 仓库（Harbor 2.x 原生支持，不需要 `index.yaml`）：

```bash
helm registry login harbor.home.arpa -u admin
helm push dist/demo-0.2.0.tgz oci://harbor.home.arpa/charts
```

```text
Pushed: harbor.home.arpa/charts/demo:0.2.0
Digest: sha256:4f2c...e9a0
```

```bash
helm show chart oci://harbor.home.arpa/charts/demo --version 0.2.0 | head -3
helm install demo2 oci://harbor.home.arpa/charts/demo --version 0.2.0 \
  -n helm-demo -f values-dev.yaml --set ingress.enabled=false
```

自签名证书时给 `helm registry login` 和 `helm push` 都加 `--ca-file harbor.crt`。Harbor 的部署细节见 [Harbor](../platform/harbor)。

### 清理

```bash
helm uninstall demo demo2 -n helm-demo --keep-history
kubectl delete namespace helm-demo
helm repo remove local
kill %1 2>/dev/null
rm -rf dist
```

### 验证清单

- [ ] `helm lint` 无错误，`helm template` 能看到 ConfigMap 的 `LOG_LEVEL`
- [ ] `helm list -n helm-demo` 中 `STATUS=deployed`
- [ ] 改 `logLevel` 后出现新 ReplicaSet，旧 Pod 被替换
- [ ] `helm history` 中能看到一次 `failed` 升级和随后的 rollback
- [ ] `helm test` 的 Phase 为 `Succeeded`
- [ ] `helm push` 成功，能直接用 `oci://` 地址安装

## 原理进阶

### 三方合并与字段所有权

Helm 的升级不是「全量覆盖」，而是像 `kubectl apply` 一样做三方合并。理解这一点，才能解释三个常见现象：

1. **HPA 改过的 `replicas` 会被保留**——Helm 没改它，live 与旧 manifest 一致，不产生补丁；
2. **手改的字段会「粘住」**——live 值偏离旧 manifest，Helm 视为他人所有，不覆盖；
3. **模板里删掉的字段不一定消失**——只有 live 仍等于旧 manifest 时才会删。

字段所有权在 `kubectl get <obj> -o yaml` 的 `metadata.managedFields` 里能看到；Helm 自己不用 managedFields，它用 Release 里保存的旧 manifest 做参照。

### CRD 与不可变字段

- `crds/` 下的 CRD 只在 install 时创建，**upgrade 不会更新**。升级 CRD 要单独 `kubectl apply`，或改用 `helm upgrade --install` 之外的流程；
- Deployment 的 `spec.selector`、StatefulSet 的 `volumeClaimTemplates`、Job 的 `spec.template`、Service 的 `clusterIP` 都是不可变的。要么换资源名，要么先删后建；
- `helm upgrade --force` 用 replace 重建资源，能绕过部分不可变限制，但会中断服务，生产慎用。

### values 不是秘密

Release Secret 里的 values 只是 base64，不是加密。`helm get values -a` 有权限就能看，`kubectl get secret` 同理。所以：

- 密码、token、私钥放外部 Secret（`existingSecret`），或用 External Secrets / helm-secrets + SOPS；
- `--set password=...` 会进 shell history 和 CI 日志，改用 `--set-file` 或环境变量注入的 values 文件；
- 生产上把 values 文件纳入 Git 审核，敏感值走独立的 secrets 仓库。

### Helm、Kustomize 与 GitOps 的分工

| 工具 | 擅长 | 不擅长 | 常用组合 |
| --- | --- | --- | --- |
| Helm | 打包、版本、依赖、回滚 | 环境 patch 表达能力有限 | Chart + 多套 values |
| Kustomize | 基于 base 的 patch、无模板 | 依赖管理与版本发布 | base + overlay |
| Argo CD | Git 即事实、持续同步、漂移检测 | 不负责打包 | Argo CD 渲染 Helm/Kustomize |

常见做法是：第三方组件用 Helm Chart，自己的应用用 Helm 或 Kustomize，最后由 Argo CD 从 Git 同步。三者不互斥，关键是「谁负责渲染、谁负责记录版本」。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| `cannot re-use a name that is still in use` | 同名 Release 已存在（可能在 `failed` 状态） | `helm list -a` 确认后 `helm uninstall`；日常用 `helm upgrade --install` |
| 渲染出现 `<no value>` | values 路径写错、子 Chart 未传值 | `helm get values -a` 对照；用 `required` 让缺失直接报错 |
| `--set` 不生效 | 键名含点未转义、数字被转类型 | 改 `--set-string`，键名写 `a\.b` |
| 升级后 Pod 没变 | 模板没引用改动的值；缺 `checksum/config` | `helm get manifest` 与 `helm template` 对比 |
| `field is immutable` | 改了 selector、clusterIP、volumeClaimTemplates | 换资源名，或先删后建 |
| hook 一直 Pending | 镜像拉取失败、Job 权限不足 | `kubectl -n <ns> describe job <name>` 看事件 |
| `--rollback-on-failure` 超时回滚 | `--timeout` 太短、readiness 未就绪 | 提高超时；`kubectl get pod,events` 定位 |

## 进阶挑战

1. 给 Chart 加一个 `templates/secret.yaml`，用 `lookup` 保留已有密码，避免每次升级都轮换。
2. 用 library chart 抽出团队公共的标签与命名模板，给两个应用 Chart 复用。
3. 把 `helm diff upgrade` 接进 CI，PR 阶段输出「本次会改哪些资源」，合并后再执行 `helm upgrade`。
4. 用 `helm pull` + `helm template` 离线渲染第三方 Chart，做一次供应链审计（镜像来源、RBAC、hostNetwork）。

## 小结

- Chart 是模板包，Release 是安装实例，Values 是覆盖层，Repository 是分发渠道。
- 模板靠 `.Values` / `.Release` / `.Chart` / `.Capabilities` 拿上下文，`include` + `nindent` 是组织 YAML 的主力。
- 覆盖顺序是「Chart 默认 < 父 values < `-f` < `--set`」，`--set` 的类型与转义是最高频的坑。
- 每次发布写一个 Release Secret，rollback 以旧内容生成新 revision；`--rollback-on-failure` 把失败变成自动回退。
- 升级是三方合并，不可变字段与 CRD 是两类必须提前知道的边界。

## 延伸阅读

- [Helm 官方文档](https://helm.sh/docs/)
- [Chart 模板指南](https://helm.sh/docs/chart_template_guide/)
- [Helm 最佳实践](https://helm.sh/docs/chart_best_practices/)
- 相关章节：[Kustomize](kustomize)、[Harbor](../platform/harbor)、[Jenkins 流水线](jenkins)、[GitOps](fullstack/gitops)
