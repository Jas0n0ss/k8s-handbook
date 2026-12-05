---
level: "L4 · 实战"
difficulty: "进阶"
duration: "70 分钟"
prereq: "Deployment、Service、ConfigMap 与 Secret"
---

# Kustomize 声明式应用管理

> 同一套 Deployment，在 dev 要 1 个副本、`v1.0` 镜像，在 prod 要探针、资源限制、TLS 证书和独立命名空间。为每个环境复制一份完整 YAML，迟早会漂移：改一个镜像 tag 要改四处，漏改一处就是事故。Kustomize 把公共部分写成 base，把差异写成 overlay 里的 patch，再用 `kubectl apply -k` 一次渲染并提交。

先看整体结构：

```mermaid
%% title: Kustomize 的分层渲染与提交
flowchart TD
  base["base<br/>公共资源清单"]:::backend
  dev["dev overlay<br/>副本 · 镜像"]:::frontend
  prod["prod overlay<br/>标签 · 命名空间"]:::frontend
  gen[("生成器<br/>名称带内容 hash")]:::database
  patch["patch<br/>覆盖差异字段"]:::security
  render["kustomize<br/>渲染纯 YAML"]:::cloud
  diff["kubectl diff<br/>对比集群现状"]:::security
  apply["kubectl apply -k<br/>提交"]:::cloud
  cluster[("Kubernetes 集群")]:::database

  dev -->|"引用"| base
  prod -->|"引用"| base
  prod -->|"叠加"| gen
  prod -->|"叠加"| patch
  base -->|"输入"| render
  gen -->|"生成对象"| render
  patch -->|"改写字段"| render
  render -->|"渲染结果"| diff
  diff -->|"确认差异"| apply
  apply -->|"写入"| cluster
```

## 你将学到

- base/overlay 的分层模型，`kustomization.yaml` 各字段的职责边界。
- `configMapGenerator`/`secretGenerator` 的 hash 后缀机制，以及它与滚动更新的关系。
- strategic merge patch 与 JSON6902 patch 各自适合改什么。
- Kustomize 与 Helm 的分工，以及一条能进 CI 的 `kubectl -k` 工作流。

## 为什么需要它

环境之间的差异往往只有三五个字段，却逼着人把整份清单复制四遍。Helm 用模板解决复用，代价是引入 Go template，清单不再是合法 YAML；Kustomize 反过来，把「写好的 YAML」当输入，用 patch 做局部覆盖，输出仍是纯 YAML。它从 kubectl 1.14 起内置，`kubectl kustomize` 与 `apply -k` 无需额外安装。

| 做法 | 输入 | 输出 | 适合 |
| --- | --- | --- | --- |
| 复制目录 | 多份完整 YAML | 无 | 一次性实验 |
| Helm | Chart 模板 + values | 渲染结果 | 第三方组件、需要版本与依赖 |
| Kustomize | base + overlay + patch | 渲染结果 | 自研应用、按环境分层 |

## 核心概念

### base 与 overlay

目录结构本身就是分层：`base/` 放 Deployment、Service 与公共标签，`dev/`、`prod/` 各有一份 `kustomization.yaml`，prod 另有 `patches/` 与 `secrets/`。每个含 `kustomization.yaml` 的目录都是一个 Kustomization，overlay 用 `resources` 引用 `../base`，Kustomize 先渲染 base，再按顺序应用 overlay 的生成器与变换器。

```yaml [base/kustomization.yaml]
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
- deploy-demoapp.yaml
- service-demoapp.yaml
```

`resources` 既能列文件，也能列目录（目录里必须有 `kustomization.yaml`）。base 的改动会自动流到所有 overlay，这是「单一事实来源」的来源。`kubectl kustomize <dir>` 只打印渲染结果、不碰集群；`kubectl apply -k <dir>` 才真正提交，`-k` 与 `-f` 不能同时使用。

::: tip 原书字段与 v1.37 写法
原书 `base/kustomization.yaml` 写的是 `commonLabels`。kustomize v4 起把 `bases`、`patchesStrategicMerge`、`patchesJson6902`、`commonLabels` 标记为废弃，v5 仍能读但会打印 warning：`bases` 换 `resources`，两种 patch 字段合并为 `patches`，`commonLabels` 换 `labels`。本章用新写法，实验里给出对照。
:::

### 生成器：configMapGenerator 与 secretGenerator

手写 ConfigMap 的痛点是「改了内容却忘了改名字」：Deployment 引用 `demoapp-conf`，内容变了，Pod 不重启，进程还在读旧配置。生成器从文件或字面量生成对象，并在名字后追加内容 hash。

默认产出 `demoapp-conf-<hash>`、`demoapp-ssl-<hash>`。Kustomize 的 nameReference 转换器会把引用它们的 `configMapKeyRef.name`、`volumes[].secret.secretName` 一并改成新名字，所以带 hash 是安全的；内容一变 hash 就变，Pod 模板随之变化，滚动更新自动触发。`generatorOptions.disableNameSuffixHash: true` 会关掉这个机制：名字固定，但失去「改配置即滚动」，原书为让外部引用稳定而关闭它，代价是每次改配置要手动 `kubectl rollout restart`。

::: tip 字面量里的引号
`literals` 的格式是 `key=value`，Kustomize 不会剥掉引号。原书写 `host="0.0.0.0"`，生成出来的值带引号，应用读到的是 `"0.0.0.0"`。除非确实需要引号，一律写 `host=0.0.0.0`。
:::

### 变换器：改名、命名空间与标签

变换器在渲染阶段批量改写资源，避免在 base 里写死环境信息。

| 字段 | 作用 | 注意 |
| --- | --- | --- |
| `namePrefix` / `nameSuffix` | 给所有资源名加前后缀 | 引用处会被同步改写 |
| `namespace` | 设置 `metadata.namespace` | 只影响命名空间级资源 |
| `labels` | 批量加标签 | `includeSelectors: true` 会改 selector |
| `images` / `replicas` | 换镜像、覆盖副本数 | `images.name` 必须精确匹配 |

`commonLabels` 会同时写进 Deployment 的 `spec.selector.matchLabels`，而 selector 在已创建的对象上不可变，直接 apply 会报 `field is immutable`；`labels` 默认 `includeSelectors: false`，只加 metadata 与 Pod 模板标签，所以更安全。

### patch：strategic merge 与 JSON6902

strategic merge patch 长得像原始资源，只写要改的部分，用 `apiVersion`/`kind`/`name` 定位目标。列表按 merge key 合并——`containers` 按 `name` 匹配，所以 patch 里必须写对容器名。

```yaml [prod/patches/deploy-demoapp-env.yaml]
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demoapp
spec:
  template:
    spec:
      containers:
      - name: demoapp
        env:
        - name: PORT
          valueFrom:
            configMapKeyRef: {name: demoapp-conf, key: port}
```

JSON6902 是 RFC 6902 的操作序列，靠路径索引定位，适合改数组元素、删字段、加一个 base 里不存在的端口。

```yaml [prod/patches/patch-service-targetport.yaml]
- op: replace
  path: /spec/ports/0/targetPort
  value: 8080
- op: add
  path: /spec/ports/1
  value: {name: https, protocol: TCP, port: 443, targetPort: 8443}
```

合并语义清晰的用 strategic merge，需要按下标增删改数组的用 JSON6902；`replace` 只能用于已存在的节点，`add` 才能新建，路径写错会直接渲染失败。

### 与 Helm 的分工

二者不冲突，边界按「谁维护这份清单」划：第三方组件用 Helm（版本、依赖、社区 values 都在别人手里），自研应用用 Kustomize（清单在自己仓库，差异只跟环境有关）。

两者可以叠加：用 `helm template` 渲染第三方 Chart，再用 Kustomize 打补丁；或用 `helmCharts` 字段声明式渲染。Argo CD、Flux 原生识别 `kustomization.yaml`，这是它比「脚本 + helm template」更适合声明式交付的原因。

### kubectl -k 工作流

```bash
kubectl kustomize demoapp/prod > /tmp/prod.yaml   # 只渲染，便于 review 与存证
kubectl diff -k demoapp/prod                      # 与集群现状对比，CI 里最有价值的一步
kubectl apply -k demoapp/prod                     # 提交
```

顺序是「渲染 → diff → apply」：`kubectl diff` 显示服务器端将要发生的变化，比 `apply --dry-run` 更接近真实结果。CI 里把 `/tmp/prod.yaml` 作为制品存档，线上事故时能立刻回答「当时到底 apply 了什么」。

## 动手实验

### 实验：base 到 dev/prod 两级 overlay

**目标**：一份 base 支撑 dev 与 prod，prod 额外叠加生成器、探针、TLS 卷与 Service 端口；观察「改配置即滚动」。

**环境**：任意 1.30+ 集群，kubectl 1.27+（内置 kustomize v5）；本机有 `openssl`。完整目录在 [`labs/delivery/kustomize/demoapp/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/kustomize/demoapp)：

```text
demoapp/
├── base/
│   ├── kustomization.yaml
│   ├── deploy-demoapp.yaml
│   └── service-demoapp.yaml
├── dev/
│   ├── kustomization.yaml
│   └── namespace.yaml
└── prod/
    ├── kustomization.yaml
    ├── namespace.yaml
    ├── patches/
    │   ├── deploy-demoapp-env.yaml
    │   ├── deploy-demoapp-probes.yaml
    │   └── patch-service-targetport.yaml
    └── secrets/          # 证书在本地生成，不入库
```

```bash
cd k8s-handbook/labs/delivery/kustomize
```

**步骤 1 · base 并渲染**

```yaml [base/kustomization.yaml]
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - deploy-demoapp.yaml
  - service-demoapp.yaml
labels:
  - pairs:
      app.kubernetes.io/part-of: demoapp
```

base 中的 Deployment 是 1 个副本的 `ikubernetes/demoapp:v1.0`，Service 暴露 80。

```bash
kubectl kustomize demoapp/base | grep -E '^kind:|part-of|image:|replicas:'
```

```text
kind: Service
    app.kubernetes.io/part-of: demoapp
kind: Deployment
    app.kubernetes.io/part-of: demoapp
  replicas: 1
        app.kubernetes.io/part-of: demoapp
        image: ikubernetes/demoapp:v1.0
```

`labels` 把标签加到了每个资源的 metadata 和 Pod 模板上，但**没有**改 selector（默认 `includeSelectors: false`）。

**步骤 2 · dev overlay：只改副本与镜像**

```yaml [dev/kustomization.yaml]
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../base
  - namespace.yaml
namespace: dev
labels:
  - pairs: {environment: dev}
images:
  - name: ikubernetes/demoapp
    newTag: v1.1
replicas:
  - name: demoapp
    count: 2
```

```bash
kubectl apply -k demoapp/dev
```

```text
namespace/dev created
service/demoapp created
deployment.apps/demoapp created
```

```bash
kubectl -n dev get deploy demoapp -o jsonpath='{.spec.replicas} {..image}{"\n"}'
```

```text
2 ikubernetes/demoapp:v1.1
```

overlay 中的 `namespace` 写进了渲染结果，所以 `kubectl apply -k` 不需要 `-n`。反过来，`kubectl apply -k demoapp/base -n dev` 的 `-n` 只作用于这次请求，不会写进清单，GitOps 工具读取同一目录时就会部署到别的命名空间。

**步骤 3 · prod overlay：生成器 + patch**

先生成实验证书：

```bash
openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=demoapp" -keyout demoapp/prod/secrets/tls.key -out demoapp/prod/secrets/tls.crt
```

```yaml [prod/kustomization.yaml]
apiVersion: kustomize.config.k8s.io/v1beta1
kind: Kustomization
resources:
  - ../base
  - namespace.yaml
namespace: prod
labels:
  - pairs: {environment: prod}
images:
  - name: ikubernetes/demoapp
    newTag: v1.2
replicas:
  - name: demoapp
    count: 3
configMapGenerator:
  - name: demoapp-conf
    literals:
      - port=8080
      - host=0.0.0.0
secretGenerator:
  - name: demoapp-ssl
    files:
      - secrets/tls.crt
      - secrets/tls.key
    type: kubernetes.io/tls
patches:
  - path: patches/deploy-demoapp-env.yaml
  - path: patches/deploy-demoapp-probes.yaml
  - target:
      version: v1
      kind: Service
      name: demoapp
    path: patches/patch-service-targetport.yaml
```

```yaml [prod/patches/deploy-demoapp-env.yaml]
# strategic merge patch：从生成的 ConfigMap 注入端口和监听地址，并挂载 TLS 证书
apiVersion: apps/v1
kind: Deployment
metadata:
  name: demoapp
spec:
  template:
    spec:
      containers:
        - name: demoapp
          env:
            - name: PORT
              valueFrom:
                configMapKeyRef: {name: demoapp-conf, key: port}
            - name: HOST
              valueFrom:
                configMapKeyRef: {name: demoapp-conf, key: host}
          volumeMounts:
            - name: certs
              mountPath: /etc/demoapp/certs
              readOnly: true
      volumes:
        - name: certs
          secret:
            secretName: demoapp-ssl
```

```yaml [prod/patches/patch-service-targetport.yaml]
# JSON6902 patch：按下标修改端口，并新增一个 base 中不存在的端口
- op: replace
  path: /spec/ports/0/targetPort
  value: 8080
- op: add
  path: /spec/ports/1
  value: {name: https, protocol: TCP, port: 443, targetPort: 8443}
```

`deploy-demoapp-probes.yaml` 给容器加 8080 端口上的 `/livez`、`/readyz` 探针。demoapp 读取 `PORT` 环境变量决定监听端口，所以 prod 中应用监听 8080，Service 的 `targetPort` 也被 JSON6902 改成 8080。

::: tip 原书 prod 的两处问题
原书的 patch 以 `demoapp.port` 为键引用 ConfigMap，而生成器产出的键是 `port`，Pod 会卡在 `CreateContainerConfigError`，这里统一成 `port`。另外，在 strategic merge patch 里改容器端口要小心：`containers[].ports` 的合并键是 `containerPort` 而不是 `name`，写一个新端口会被**追加**而不是替换，同名端口会让 Deployment 校验失败。
:::

**步骤 4 · 渲染、预览、提交**

先只渲染，看生成器和 patch 的结果：

```bash
kubectl kustomize demoapp/prod | grep -E '^kind:|name: demoapp-(conf|ssl)|targetPort|image:|replicas:'
```

```text
kind: ConfigMap
  name: demoapp-conf-85bhm9d64h
kind: Secret
  name: demoapp-ssl-d8d57thcg5
kind: Service
    targetPort: 8080
    targetPort: 8443
kind: Deployment
  replicas: 3
                name: demoapp-conf-85bhm9d64h
                name: demoapp-conf-85bhm9d64h
        image: ikubernetes/demoapp:v1.2
            secretName: demoapp-ssl-d8d57thcg5
```

ConfigMap 和 Secret 的名字带上了内容 hash，Deployment 里所有引用它们的地方都被同步改写。

```bash
kubectl apply -k demoapp/prod && kubectl -n prod rollout status deploy/demoapp
```

```bash
kubectl -n prod run t --rm -it --restart=Never --image=busybox:1.36 -- wget -qO- http://demoapp/
```

```text
iKubernetes demoapp v1.2 !! ClientIP: 10.244.2.60, ServerName: demoapp-6f7d8c9b5d-x2k8p, ServerIP: 10.244.1.80!
```

Service 的 80 端口转发到容器的 8080，证明 ConfigMap 注入的 `PORT` 和 Service 的 patch 都生效了。

**步骤 5 · 改配置即滚动**

把 `prod/kustomization.yaml` 中的 `port=8080` 改成 `port=8081`，同时把 probes patch 和 Service patch 中的 8080 改成 8081，先 diff 再 apply：

```bash
kubectl diff -k demoapp/prod | grep -E '^[+-] ' | grep -vE 'generation|resourceVersion' | head -8
```

```text
-  name: demoapp-conf-85bhm9d64h
+  name: demoapp-conf-m7g9t2f4bk
-                name: demoapp-conf-85bhm9d64h
+                name: demoapp-conf-m7g9t2f4bk
```

```bash
kubectl apply -k demoapp/prod && kubectl -n prod rollout status deploy/demoapp
```

ConfigMap 内容变 → 名字 hash 变 → Pod 模板变 → Deployment 自动滚动。如果用 `disableNameSuffixHash: true` 关掉 hash，ConfigMap 会被原地修改，已运行的 Pod 却不会重启，环境变量还是旧值。

**步骤 6 · 清理**

```bash
kubectl delete -k demoapp/prod && kubectl delete -k demoapp/dev
```

```bash
rm -f demoapp/prod/secrets/tls.*
```

旧版本生成的 ConfigMap（`demoapp-conf-85bhm9d64h`）不会被 `apply` 自动删除，长期运行时用 `kubectl apply --prune` 或交给 Argo CD 的 prune 处理。

### 验证清单

- [ ] `kubectl kustomize demoapp/prod` 里所有命名空间级资源都是 `namespace: prod`。
- [ ] ConfigMap 与 Secret 名字带 hash，Deployment 里的引用同步更新。
- [ ] Pod 有 `livenessProbe` 与 `readinessProbe`，容器内 `/etc/demoapp/certs/tls.crt` 存在。
- [ ] 修改 ConfigMap 字面量后，ConfigMap 名字 hash 改变且 Deployment 自动滚动。
- [ ] Service 的 `targetPort` 是 8080，且多出 443→8443。
- [ ] dev 副本数为 2、镜像 `v1.1`，prod 为 `v1.2`，两者互不影响。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| `accumulating resources: no such file` | `resources` 路径写错，或目录里没有 `kustomization.yaml` | 在 overlay 目录跑 `kubectl kustomize .` 逐步定位 |
| Pod `CreateContainerConfigError` | patch 引用的 ConfigMap 键与生成器不一致 | `kubectl -n prod get cm -o yaml` 对照 `configMapKeyRef.key` |
| patch 完全不生效 | 目标的 `kind`/`name` 与渲染结果不符 | 先渲染，确认对象的真实名字 |
| `field is immutable` | 用了 `commonLabels` 或 `includeSelectors: true`，改了 selector | 去掉 selector 变更，或删掉 Deployment 重建 |
| 改了 ConfigMap 但 Pod 没重启 | `disableNameSuffixHash: true` 关掉了 hash | 移除该选项，或手动 `kubectl rollout restart` |
| JSON6902 报 `path not found` | 数组下标不存在，或 `replace` 用在空节点 | 先 `add` 再 `replace`，或改用 strategic merge |

## 进阶挑战

1. 把原书那份裸的 sidecar 片段（`deploy-demoapp-add-sidecar.yaml` 只有 `- name: proxy` 一段）改写成合法的 strategic merge patch 接入 `patches`，验证容器顺序与 `postStart`。
2. 用 `components/` 抽出「可观测性组件」，给 dev 与 prod 同时注入 Prometheus 注解与 sidecar，只在 prod 打开。
3. 在 CI 里跑 `kubectl kustomize` + `kubectl diff -k`，把渲染结果与 diff 作为制品；再对比同一应用用 Helm 渲染的差异。

## 小结

- base 放公共资源，overlay 只写差异；`kubectl kustomize` 渲染，`kubectl apply -k` 提交。
- 生成器的 hash 后缀让「配置变更」变成「对象变更」，nameReference 会同步改写引用。
- strategic merge 按名字合并列表，JSON6902 按下标操作；Kustomize 管按环境分层，Helm 管第三方组件的打包分发。

## 延伸阅读

- [Kustomize 官方参考](https://kubectl.docs.kubernetes.io/references/kustomize/)
- [Kustomize 入门指南](https://kubectl.docs.kubernetes.io/guides/introduction/kustomize/)
- [原书第 14 章代码](https://github.com/iKubernetes/Kubernetes_Advanced_Practical_2rd/tree/main/chapter14)
- 相关章节：[Helm 与包管理](helm)、[WordPress 实战](wordpress)
