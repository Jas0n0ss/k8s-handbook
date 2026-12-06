---
level: "L3 · 平台"
difficulty: "入门"
duration: "45 分钟"
prereq: "PV/PVC 与 StorageClass"
---

# local-path-provisioner

::: info 本文清单
所有 YAML 与脚本位于 [`labs/storage/local-path/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/storage/local-path)，文末「本文清单文件」一节有完整内容。
:::

Rancher 出品的轻量动态供给器：PVC 创建后，在 Pod 所在节点的 `/opt/local-path-provisioner` 下建一个目录作为卷。k3s 默认自带。

| 文件 | 说明 |
| --- | --- |
| `local-path-storage.yaml` | 官方清单（v0.0.32），创建 `local-path` StorageClass |
| `pvc.yaml` | 128Mi 测试 PVC |
| `pod.yaml` | 挂载该 PVC 的 nginx Pod |

先看延迟绑定的完整流程：

```mermaid
%% title: local-path 卷的延迟绑定流程
flowchart TD
  pvc["PVC<br/>WaitForFirstConsumer"]:::frontend
  sc["StorageClass<br/>local-path"]:::security
  sched["kube-scheduler<br/>选定节点"]:::cloud
  prov["local-path-provisioner<br/>创建目录"]:::backend
  disk[("/opt/local-path-provisioner")]:::database
  pv[("PV<br/>hostPath")]:::database
  pod["业务 Pod"]:::frontend

  pvc -->|"引用"| sc
  sc -->|"延迟绑定"| sched
  sched -->|"指定节点"| prov
  prov -->|"建子目录"| disk
  disk -->|"提供卷"| pv
  pv -->|"绑定"| pvc
  sched -->|"调度"| pod
  pod -->|"挂载"| pv
```

## 安装

```bash
kubectl apply -f local-path-storage.yaml
```

可选：设为默认 StorageClass，未指定 `storageClassName` 的 PVC 都会用它：

```bash
kubectl patch storageclass local-path -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'
```

## 验证

```bash
kubectl apply -f pvc.yaml -f pod.yaml
```

```bash
kubectl get pvc local-path-pvc
```

StorageClass 使用 `WaitForFirstConsumer`，PVC 会在 Pod 调度后才变为 `Bound`。

```bash
kubectl exec volume-test -- sh -c 'echo hello > /data/test && cat /data/test'
```

## 适用范围

| 优点 | 限制 |
| --- | --- |
| 本地盘性能，零依赖 | 数据只在一个节点上，节点故障即数据不可用 |
| 适合数据库、Loki、Prometheus 等对 IO 敏感的组件 | 只支持 `ReadWriteOnce`，Pod 不能漂移到其他节点 |
| 安装只需一个 YAML | 不限制容量，`storage` 请求值只是声明 |

需要高可用时改用 [Longhorn](/platform/longhorn)，需要多 Pod 共享时用 [NFS](/platform/nfs-provisioner)。

官方文档：https://github.com/rancher/local-path-provisioner

## 本文清单文件

以下文件位于仓库的 [`labs/storage/local-path/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/storage/local-path)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/storage/local-path
```

::: details local-path-storage.yaml

````yaml [local-path-storage.yaml]
apiVersion: v1
kind: Namespace
metadata:
  name: local-path-storage

---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: local-path-provisioner-service-account
  namespace: local-path-storage

---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: local-path-provisioner-role
  namespace: local-path-storage
rules:
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list", "watch", "create", "patch", "update", "delete"]

---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: local-path-provisioner-role
rules:
  - apiGroups: [""]
    resources: ["nodes", "persistentvolumeclaims", "configmaps", "pods", "pods/log"]
    verbs: ["get", "list", "watch"]
  - apiGroups: [""]
    resources: ["persistentvolumes"]
    verbs: ["get", "list", "watch", "create", "patch", "update", "delete"]
  - apiGroups: [""]
    resources: ["events"]
    verbs: ["create", "patch"]
  - apiGroups: ["storage.k8s.io"]
    resources: ["storageclasses"]
    verbs: ["get", "list", "watch"]

---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: local-path-provisioner-bind
  namespace: local-path-storage
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: local-path-provisioner-role
subjects:
  - kind: ServiceAccount
    name: local-path-provisioner-service-account
    namespace: local-path-storage

---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: local-path-provisioner-bind
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: local-path-provisioner-role
subjects:
  - kind: ServiceAccount
    name: local-path-provisioner-service-account
    namespace: local-path-storage

---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: local-path-provisioner
  namespace: local-path-storage
spec:
  replicas: 1
  selector:
    matchLabels:
      app: local-path-provisioner
  template:
    metadata:
      labels:
        app: local-path-provisioner
    spec:
      serviceAccountName: local-path-provisioner-service-account
      containers:
        - name: local-path-provisioner
          image: rancher/local-path-provisioner:v0.0.32
          imagePullPolicy: IfNotPresent
          command:
            - local-path-provisioner
            - --debug
            - start
            - --config
            - /etc/config/config.json
          volumeMounts:
            - name: config-volume
              mountPath: /etc/config/
          env:
            - name: POD_NAMESPACE
              valueFrom:
                fieldRef:
                  fieldPath: metadata.namespace
            - name: CONFIG_MOUNT_PATH
              value: /etc/config/
      volumes:
        - name: config-volume
          configMap:
            name: local-path-config

---
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: local-path
provisioner: rancher.io/local-path
volumeBindingMode: WaitForFirstConsumer
reclaimPolicy: Delete

---
kind: ConfigMap
apiVersion: v1
metadata:
  name: local-path-config
  namespace: local-path-storage
data:
  config.json: |-
    {
            "nodePathMap":[
            {
                    "node":"DEFAULT_PATH_FOR_NON_LISTED_NODES",
                    "paths":["/opt/local-path-provisioner"]
            }
            ]
    }
  setup: |-
    #!/bin/sh
    set -eu
    mkdir -m 0777 -p "$VOL_DIR"
  teardown: |-
    #!/bin/sh
    set -eu
    rm -rf "$VOL_DIR"
  helperPod.yaml: |-
    apiVersion: v1
    kind: Pod
    metadata:
      name: helper-pod
    spec:
      priorityClassName: system-node-critical
      tolerations:
        - key: node.kubernetes.io/disk-pressure
          operator: Exists
          effect: NoSchedule
      containers:
      - name: helper-pod
        image: busybox:1.37
        imagePullPolicy: IfNotPresent
````

:::

::: details pod.yaml

````yaml [pod.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: volume-test
spec:
  containers:
  - name: volume-test
    image: nginx:stable-alpine
    imagePullPolicy: IfNotPresent
    volumeMounts:
    - name: volv
      mountPath: /data
    ports:
    - containerPort: 80
  volumes:
  - name: volv
    persistentVolumeClaim:
      claimName: local-path-pvc
````

:::

::: details pvc.yaml

````yaml [pvc.yaml]
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: local-path-pvc
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: local-path
  resources:
    requests:
      storage: 128Mi
````

:::
