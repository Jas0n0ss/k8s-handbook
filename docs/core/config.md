---
level: "L2 · 核心"
difficulty: "基础"
duration: "40 分钟"
prereq: "Pod 与容器"
---

# 配置与密钥

> 把配置从镜像里拆出来，是十二要素应用的第一条。但「拆出来」不等于「管好了」：环境变量不会自动更新，Secret 默认只是 base64，挂载卷还有 subPath 的坑。

先看配置怎么进容器：

```mermaid
%% title: 配置注入与热更新边界
flowchart TD
  cm[("ConfigMap / Secret")]:::database
  way{"怎么消费？"}:::security
  env["env / envFrom"]:::frontend
  dir["目录挂载"]:::frontend
  sub["subPath 单文件"]:::frontend
  sync["kubelet 同步卷"]:::cloud
  reload["应用重新加载"]:::backend
  restart["重启 Pod"]:::backend

  cm -->|"注入方式"| way
  way -->|"批量环境变量"| env
  way -->|"挂载目录"| dir
  way -->|"绑定单文件"| sub
  env -->|"重启才变"| restart
  sub -->|"永不更新"| restart
  dir -->|"原子切换"| sync
  sync -->|"文件已变"| reload
```

## 你将学到

- ConfigMap 与 Secret 的创建方式与消费方式
- 环境变量、`envFrom`、卷挂载、`subPath` 的行为差异
- 配置热更新的真实边界，以及应用如何感知变更
- Downward API 与 Projected Volume 的组合用法
- Secret 的安全边界：base64 不是加密

## ConfigMap 与 Secret 的区别

| 维度 | ConfigMap | Secret |
| --- | --- | --- |
| 用途 | 非敏感配置 | 密码、Token、证书、密钥 |
| 存储 | etcd 明文 | etcd 中 base64（可配置静态加密） |
| 大小限制 | 1 MiB | 1 MiB |
| 挂载 | 文件 / 环境变量 | 文件 / 环境变量 |
| RBAC | 可读 | 应严格限制 `get/list/watch` |
| 版本化 | 手工 | 可用 SealedSecret / External Secrets |

::: warning base64 不是加密

`data` 字段只是 base64 编码，任何有权限读 Secret 的人都能解码。生产环境应开启 etcd 静态加密、限制 RBAC，并考虑 External Secrets Operator / Sealed Secrets。
:::

## 创建 ConfigMap

### 从字面量

```bash
kubectl create configmap app-config \
  --from-literal=APP_MODE=prod \
  --from-literal=LOG_LEVEL=info \
  -n demo
```

### 从文件

```bash
kubectl create configmap nginx-conf \
  --from-file=myserver.conf=./nginx-conf.d/myserver.conf \
  --from-file=myserver-status.cfg=./nginx-conf.d/myserver-status.cfg \
  -n demo
```

### 从 YAML

```yaml [configmap.yaml]
apiVersion: v1
kind: ConfigMap
metadata:
  name: app-config
  namespace: demo
data:
  APP_MODE: "prod"
  LOG_LEVEL: "info"
  application.yaml: |
    server:
      port: 8080
    logging:
      level: info
```

```bash
kubectl apply -f configmap.yaml
kubectl get configmap app-config -n demo -o yaml
```

## 消费 ConfigMap

### 1. 单个环境变量

```yaml
env:
  - name: APP_MODE
    valueFrom:
      configMapKeyRef:
        name: app-config
        key: APP_MODE
        optional: false
```

### 2. 批量注入

```yaml
envFrom:
  - configMapRef:
      name: app-config
  - secretRef:
      name: mysql-secret
  - prefix: APP_
    configMapRef:
      name: app-config
```

`envFrom` 会把所有 key 变成环境变量。key 必须是合法的环境变量名；非法 key 会被跳过，并在事件中记录。

### 3. 挂载为文件

```yaml
volumes:
  - name: config
    configMap:
      name: nginx-conf
      items:
        - key: myserver.conf
          path: conf.d/myserver.conf
containers:
  - name: nginx
    image: nginx:1.27
    volumeMounts:
      - name: config
        mountPath: /etc/nginx/conf.d
        readOnly: true
```

挂载后目录结构：

```console
/etc/nginx/conf.d/
└── myserver.conf
```

### 4. subPath 的单文件挂载

```yaml
volumeMounts:
  - name: config
    mountPath: /etc/nginx/nginx.conf
    subPath: nginx.conf
```

::: danger subPath 不会热更新

使用 `subPath` 挂载的文件，在 ConfigMap 更新后**不会**同步到容器。这是最常见的热更新坑。需要热更新时，挂载目录而不是单文件，或者接受重启 Pod。
:::

## 消费 Secret

### 创建

```bash
kubectl create secret generic mysql-secret \
  --from-literal=MYSQL_ROOT_PASSWORD='S3cure!Pass' \
  --from-literal=MYSQL_PASSWORD='appPass' \
  -n demo

kubectl create secret tls demo-tls \
  --cert=./tls/tls.crt \
  --key=./tls/tls.key \
  -n demo
```

### YAML 形式

```yaml [secret.yaml]
apiVersion: v1
kind: Secret
metadata:
  name: mysql-secret
  namespace: demo
type: Opaque
data:
  MYSQL_ROOT_PASSWORD: UzNjdXJlIVBhc3M=
  MYSQL_PASSWORD: YXBwUGFzcw==
```

生成 base64：

```bash
echo -n 'S3cure!Pass' | base64
```

解码验证：

```bash
kubectl get secret mysql-secret -n demo -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 -d
```

### 常见 Secret 类型

| 类型 | 用途 | 必填 key |
| --- | --- | --- |
| `Opaque` | 通用 | 自定义 |
| `kubernetes.io/tls` | TLS 证书 | `tls.crt`、`tls.key` |
| `kubernetes.io/dockerconfigjson` | 镜像仓库凭据 | `.dockerconfigjson` |
| `kubernetes.io/basic-auth` | 用户名密码 | `username`、`password` |
| `kubernetes.io/ssh-auth` | SSH 私钥 | `ssh-privatekey` |

### 镜像拉取凭据

```bash
kubectl create secret docker-registry regcred \
  --docker-server=registry.example.com \
  --docker-username=robot \
  --docker-password='***' \
  --docker-email=dev@example.com \
  -n demo
```

```yaml
spec:
  imagePullSecrets:
    - name: regcred
```

## 热更新：到底谁会变

| 消费方式 | 更新后是否生效 | 说明 |
| --- | --- | --- |
| 环境变量（`env` / `envFrom`） | 否 | 进程启动时读取，必须重启 Pod |
| 卷挂载（目录） | 是（有延迟） | kubelet 周期同步，通常几十秒 |
| 卷挂载（`subPath`） | 否 | 单文件绑定，不更新 |
| `immutable: true` | 否 | 禁止修改，只能删了重建 |

即使文件更新了，应用也未必会重新加载。常见做法：

1. **应用支持 SIGHUP / 文件监听**：最理想；
2. **滚动重启**：`kubectl rollout restart deploy/app`；
3. **Checksum 注解**：Helm 中把 ConfigMap 的 hash 写进 Pod template，配置变则 Pod 重建；
4. **配置热加载 Sidecar**：如 reloader，监听 ConfigMap 变化并触发重启。

```yaml [checksum-annotation.yaml]
spec:
  template:
    metadata:
      annotations:
        checksum/config: {{ include (print $.Template.BasePath "/configmap.yaml") . | sha256sum }}
```

## Downward API

Downward API 把 Pod / 容器的元数据注入容器，不需要额外对象。

```yaml [downward-api.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: downward-demo
  namespace: demo
  labels:
    app: demo
spec:
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "env; sleep 3600"]
      env:
        - name: POD_NAME
          valueFrom:
            fieldRef:
              fieldPath: metadata.name
        - name: POD_NAMESPACE
          valueFrom:
            fieldRef:
              fieldPath: metadata.namespace
        - name: NODE_NAME
          valueFrom:
            fieldRef:
              fieldPath: spec.nodeName
        - name: CPU_LIMIT
          valueFrom:
            resourceFieldRef:
              containerName: app
              resource: limits.cpu
      volumeMounts:
        - name: podinfo
          mountPath: /etc/podinfo
  volumes:
    - name: podinfo
      downwardAPI:
        items:
          - path: labels
            fieldRef:
              fieldPath: metadata.labels
          - path: annotations
            fieldRef:
              fieldPath: metadata.annotations
```

## Projected Volume

Projected Volume 把多个来源（Secret、ConfigMap、Downward API、ServiceAccount Token）投影到同一个目录，适合需要把证书、配置、Token 放在一起的场景。

```yaml [projected.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: projected-demo
spec:
  containers:
    - name: app
      image: nginx:1.27
      volumeMounts:
        - name: all-in-one
          mountPath: /etc/app
          readOnly: true
  volumes:
    - name: all-in-one
      projected:
        sources:
          - configMap:
              name: app-config
          - secret:
              name: demo-tls
          - downwardAPI:
              items:
                - path: pod-name
                  fieldRef:
                    fieldPath: metadata.name
          - serviceAccountToken:
              path: token
              expirationSeconds: 3600
              audience: api
```

## 动手实验

**环境**：任意集群；清单位于 [`labs/core/config/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/core/config)。

```bash
cd k8s-handbook/labs/core/config
```

```bash
kubectl create namespace demo
```

### 实验一：ConfigMap 与 Secret 注入为环境变量

**步骤 1 · 创建 ConfigMap 和 Secret**

```bash
kubectl apply -f configmap.yaml -f secret.yaml
```

```bash
kubectl get cm app-config -n demo -o jsonpath='{.data}' | jq
```

```json
{
  "APP_MODE": "prod",
  "LOG_LEVEL": "info",
  "application.yaml": "server:\n  port: 8080\nlogging:\n  level: info\n"
}
```

Secret 的值只是 base64 编码，任何能读取 Secret 的人都能还原：

```bash
kubectl get secret mysql-secret -n demo -o jsonpath='{.data.MYSQL_ROOT_PASSWORD}' | base64 -d; echo
```

```text
S3cure!Pass
```

所以保护 Secret 靠的是 RBAC（谁能 `get secrets`）和 etcd 静态加密，而不是 base64。

**步骤 2 · 注入到 Pod**

```yaml [env-demo.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: env-demo
  namespace: demo
spec:
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "sleep 3600"]
      envFrom:
        - configMapRef:
            name: app-config
      env:
        - name: DB_PASSWORD
          valueFrom:
            secretKeyRef:
              name: mysql-secret
              key: MYSQL_PASSWORD
```

```bash
kubectl apply -f env-demo.yaml && kubectl wait -n demo --for=condition=Ready pod/env-demo
```

```bash
kubectl exec -n demo env-demo -- env | grep -E 'APP_MODE|LOG_LEVEL|DB_PASSWORD|application'
```

```text
APP_MODE=prod
LOG_LEVEL=info
DB_PASSWORD=appPass
```

`application.yaml` 没有出现：它不是合法的环境变量名（含 `.`），`envFrom` 会跳过并记录事件：

```bash
kubectl get events -n demo --field-selector involvedObject.name=env-demo | grep -i invalid
```

```text
Warning   InvalidEnvironmentVariableNames   pod/env-demo   Keys [application.yaml] from the EnvFrom configMap demo/app-config were skipped since they are considered invalid environment variable names.
```

这类配置文件应该用卷挂载，见实验二。

**步骤 3 · 引用不存在的 key 会怎样**

```bash
kubectl run broken -n demo --image=busybox:1.36 --overrides='{"spec":{"containers":[{"name":"broken","image":"busybox:1.36","command":["sleep","3600"],"env":[{"name":"X","valueFrom":{"configMapKeyRef":{"name":"app-config","key":"NOT_THERE"}}}]}]}}'
```

```bash
kubectl get pod broken -n demo
```

```text
NAME     READY   STATUS                       RESTARTS   AGE
broken   0/1     CreateContainerConfigError   0          10s
```

```bash
kubectl describe pod broken -n demo | grep -m1 'couldn'
```

```text
  Warning  Failed  5s (x3 over 10s)  kubelet  Error: couldn't find key NOT_THERE in ConfigMap demo/app-config
```

```bash
kubectl delete pod broken -n demo
```

### 实验二：三种挂载方式谁会热更新

**目标**：同一个 ConfigMap 用目录挂载、`subPath` 挂载、环境变量三种方式注入，更新后比较结果。

```yaml [hot-reload.yaml]
apiVersion: v1
kind: ConfigMap
metadata:
  name: reload-config
  namespace: demo
data:
  greeting: "version 1"
---
apiVersion: v1
kind: Pod
metadata:
  name: reload-demo
  namespace: demo
spec:
  containers:
    - name: app
      image: busybox:1.36
      command: ["sh", "-c", "sleep 3600"]
      env:
        - name: GREETING
          valueFrom:
            configMapKeyRef:
              name: reload-config
              key: greeting
      volumeMounts:
        - name: cfg
          mountPath: /config-dir          # 目录挂载：会热更新
        - name: cfg
          mountPath: /config-file/greeting
          subPath: greeting               # subPath：不会热更新
  volumes:
    - name: cfg
      configMap:
        name: reload-config
```

```bash
kubectl apply -f hot-reload.yaml && kubectl wait -n demo --for=condition=Ready pod/reload-demo
```

写一个小函数，一次看三处：

```bash
check() { kubectl exec -n demo reload-demo -- sh -c 'echo "dir:     $(cat /config-dir/greeting)"; echo "subPath: $(cat /config-file/greeting)"; echo "env:     $GREETING"'; }
```

```bash
check
```

```text
dir:     version 1
subPath: version 1
env:     version 1
```

更新 ConfigMap：

```bash
kubectl patch cm reload-config -n demo -p '{"data":{"greeting":"version 2"}}'
```

kubelet 定期同步卷内容，通常 1 分钟内生效：

```bash
sleep 60; check
```

```text
dir:     version 2
subPath: version 1
env:     version 1
```

只有目录挂载更新了。原理：目录挂载里的文件其实是指向 `..data` 的符号链接，kubelet 写好新版本后原子地切换链接；`subPath` 是把单个文件直接绑定挂载进容器，环境变量在进程启动时就固定了，两者都要重启 Pod 才能拿到新值：

```bash
kubectl exec -n demo reload-demo -- ls -la /config-dir
```

```text
lrwxrwxrwx    1 root root  31 Dec  1 11:20 ..data -> ..2026_12_01_11_20_05.123456789
drwxr-xr-x    2 root root  60 Dec  1 11:20 ..2026_12_01_11_20_05.123456789
lrwxrwxrwx    1 root root  15 Dec  1 11:18 greeting -> ..data/greeting
```

文件更新了，应用是否重新读取是另一回事：nginx 要 `nginx -s reload`，很多应用只在启动时读配置。所以生产中更常见的做法是：配置变化时触发一次滚动更新（例如 Deployment 上的 checksum 注解，或 `kubectl rollout restart`）。

### 实验三：Downward API 让 Pod 知道自己是谁

```bash
kubectl apply -f downward-api.yaml && kubectl wait -n demo --for=condition=Ready pod/downward-demo
```

```bash
kubectl logs -n demo downward-demo | grep -E 'POD_|NODE_NAME|CPU_LIMIT'
```

```text
POD_NAME=downward-demo
POD_NAMESPACE=demo
NODE_NAME=worker-2
CPU_LIMIT=4
```

容器没有设置 CPU limit，所以 `limits.cpu` 取的是节点可分配的 CPU 数。标签以文件形式挂载，修改标签后文件会更新：

```bash
kubectl label pod downward-demo -n demo tier=backend && sleep 60 && kubectl exec -n demo downward-demo -- cat /etc/podinfo/labels
```

```text
app="demo"
tier="backend"
```

### 实验四：不可变 ConfigMap

```bash
kubectl apply -f immutable-cm.yaml
```

```bash
kubectl patch cm immutable-config -n demo -p '{"data":{"key":"changed"}}'
```

```text
The ConfigMap "immutable-config" is invalid: data: Forbidden: field is immutable when `immutable` is set
```

不可变的 ConfigMap 只能删除重建。好处是 kubelet 不再监听它的变化，大量 Pod 引用时能显著降低 API Server 压力，也防止误改生产配置。

### 清理

```bash
kubectl delete namespace demo
```

## 排错表

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `CreateContainerConfigError` | 引用的 ConfigMap/Secret 不存在或 key 缺失 | `describe pod` 看具体 key |
| 环境变量为空 | key 名不匹配 / `envFrom` 非法 key | `kubectl get cm -o yaml` 对照 |
| 挂载目录为空 | `items` 路径写错 | 检查 `path` 与 `mountPath` |
| 更新不生效 | 用了 `subPath` / 环境变量 | 改为目录挂载或重启 |
| Secret 解码乱码 | 编码时带了换行 | 用 `echo -n` 或 `printf` |
| TLS Secret 不被 Ingress 识别 | 缺少 `tls.crt` / `tls.key` | 检查类型与 key |
| 镜像拉取 401 | 没配 `imagePullSecrets` | 创建 docker-registry Secret |

## 进阶挑战

1. 用 `immutable: true` 保护一个生产配置，设计一次安全的配置变更流程。
2. 用 Projected Volume 同时挂载 ConfigMap、TLS Secret 和 ServiceAccount Token。
3. 写一个脚本，比较 ConfigMap 更新前后 Pod 内文件的内容与 mtime。
4. 给 Deployment 加 checksum 注解，验证配置变更会触发滚动更新。
5. 用 `kubectl auth can-i get secrets` 检查当前用户是否有权读取 Secret。

## 小结

- ConfigMap 管普通配置，Secret 管敏感数据；Secret 的 base64 不是加密。
- 环境变量不会热更新，目录挂载会，`subPath` 不会。
- Downward API 注入元数据，Projected Volume 把多个来源合并到一个目录。
- 生产环境要限制 Secret 的 RBAC，并考虑外部密钥管理。

## 延伸阅读

- [ConfigMap](https://kubernetes.io/docs/concepts/configuration/configmap/)
- [Secret](https://kubernetes.io/docs/concepts/configuration/secret/)
- [Projected Volume](https://kubernetes.io/docs/concepts/storage/projected-volumes/)
- 原仓库示例：[examples/configmaps_and_secrets](https://github.com/iKubernetes/learning-k8s/tree/master/examples/configmaps_and_secrets)
- 下一章：[存储与持久化](storage)
