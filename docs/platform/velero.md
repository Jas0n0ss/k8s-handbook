---
level: "L3 · 平台"
difficulty: "进阶"
duration: "75 分钟"
prereq: "备份与恢复原理、CSI 快照、对象存储"
---

# Velero + SeaweedFS：备份与恢复

::: info 本文清单
所有 YAML 与脚本位于 [`labs/backup/velero/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/backup/velero)，文末「本文清单文件」一节有完整内容。
:::

Velero 把 Kubernetes 资源清单和 PV 数据备份到 S3 兼容存储，支持定时备份、整命名空间恢复和跨集群迁移。

```mermaid
%% title: Velero + SeaweedFS
flowchart LR
  v("Velero<br/>资源清单"):::backend --> s[("SeaweedFS S3<br/>bucket: velero")]:::database
  n("node-agent / Kopia<br/>PV 文件数据"):::backend --> s
  s -->|"restore"| c("同集群或新集群"):::cloud
```

| 文件 | 说明 |
| --- | --- |
| `seaweedfs.yaml` | 单节点 SeaweedFS S3 服务 + 自动建桶 Job |
| `velero-values.yaml` | Velero Helm values：S3 后端、文件系统备份、定时任务 |

> 为什么不是 MinIO：MinIO 社区版已停止在 Docker Hub 发布镜像，这里换成同样提供 S3 接口的 SeaweedFS。如果你已有 NAS 自带的 S3 服务或云对象存储，直接改 `s3Url` 即可。

## 安装

1. 修改两个文件里的 `ChangeMe-velero-secret`，保持一致。

2. 部署 S3 存储并建桶：

```bash
kubectl apply -f seaweedfs.yaml
```

```bash
kubectl -n seaweedfs logs job/create-velero-bucket
```

3. 安装 Velero：

```bash
helm repo add vmware-tanzu https://vmware-tanzu.github.io/helm-charts && helm repo update
```

```bash
helm upgrade --install velero vmware-tanzu/velero --version 12.2.5 -n velero --create-namespace -f velero-values.yaml
```

```bash
kubectl -n velero get backupstoragelocation
```

`PHASE` 显示 `Available` 说明 Velero 已连上 S3。

## 日常操作

```bash
brew install velero
```

```bash
velero backup create apps-manual --include-namespaces apps --wait
```

```bash
velero backup describe apps-manual --details
```

```bash
velero schedule get
```

## 恢复演练

建议定期演练，确认备份真的能用：

```bash
kubectl delete namespace apps
```

```bash
velero restore create --from-backup apps-manual --wait
```

```bash
kubectl -n apps get pods,pvc
```

恢复到另一个命名空间做对比验证：

```bash
velero restore create apps-verify --from-backup apps-manual --namespace-mappings apps:apps-verify
```

## 注意事项

| 项目 | 说明 |
| --- | --- |
| 备份位置 | 示例中 SeaweedFS 数据也在 NFS 上，NFS 坏了备份一起丢。真正的灾备要放到集群和 NAS 之外 |
| PV 数据 | 通过 node-agent 读取 Pod 挂载目录做文件级备份，数据库类应用建议先用应用自身工具导出 |
| 版本匹配 | Velero 与 `velero-plugin-for-aws` 必须按兼容表搭配，升级时两个一起改 |
| kubelet 目录 | kubeadm、k3s、RKE2 默认都是 `/var/lib/kubelet`；MicroK8s 等自定义目录的发行版需修改 `nodeAgent.podVolumePath` |

官方文档：https://velero.io/docs/

## 本文清单文件

以下文件位于仓库的 [`labs/backup/velero/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/backup/velero)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/backup/velero
```

::: details seaweedfs.yaml

````yaml [seaweedfs.yaml]
# SeaweedFS 单节点 S3 存储，作为 Velero 的备份目标。
# MinIO 社区版镜像已不再在 Docker Hub 发布，这里改用 SeaweedFS（Apache-2.0）。
# 生产环境请把备份放到集群外（NAS 的 S3 服务、云对象存储等）。
apiVersion: v1
kind: Namespace
metadata:
  name: seaweedfs
---
# S3 凭据：与 velero-values.yaml 中的 credentials 保持一致，部署前请修改
apiVersion: v1
kind: Secret
metadata:
  name: seaweedfs-s3
  namespace: seaweedfs
type: Opaque
stringData:
  AWS_ACCESS_KEY_ID: velero
  AWS_SECRET_ACCESS_KEY: ChangeMe-velero-secret
  s3.json: |
    {
      "identities": [
        {
          "name": "velero",
          "credentials": [
            { "accessKey": "velero", "secretKey": "ChangeMe-velero-secret" }
          ],
          "actions": ["Admin", "Read", "Write", "List", "Tagging"]
        }
      ]
    }
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: seaweedfs-data
  namespace: seaweedfs
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: nfs-client
  resources:
    requests:
      storage: 50Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: seaweedfs
  namespace: seaweedfs
spec:
  replicas: 1
  strategy:
    type: Recreate
  selector:
    matchLabels:
      app: seaweedfs
  template:
    metadata:
      labels:
        app: seaweedfs
    spec:
      containers:
        - name: seaweedfs
          image: chrislusf/seaweedfs:4.56
          args:
            - server
            - -dir=/data
            - -ip=127.0.0.1
            - -ip.bind=0.0.0.0
            - -master.volumeSizeLimitMB=1024
            - -volume.max=0
            - -s3
            - -s3.port=8333
            - -s3.config=/etc/seaweedfs/s3.json
          ports:
            - name: s3
              containerPort: 8333
          readinessProbe:
            tcpSocket:
              port: s3
            initialDelaySeconds: 10
            periodSeconds: 10
          resources:
            requests:
              cpu: 100m
              memory: 256Mi
            limits:
              memory: 1Gi
          volumeMounts:
            - name: data
              mountPath: /data
            - name: s3-config
              mountPath: /etc/seaweedfs
              readOnly: true
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: seaweedfs-data
        - name: s3-config
          secret:
            secretName: seaweedfs-s3
            items:
              - key: s3.json
                path: s3.json
---
apiVersion: v1
kind: Service
metadata:
  name: seaweedfs
  namespace: seaweedfs
spec:
  selector:
    app: seaweedfs
  ports:
    - name: s3
      port: 8333
      targetPort: s3
---
# 创建 velero 桶（幂等，可重复执行）
apiVersion: batch/v1
kind: Job
metadata:
  name: create-velero-bucket
  namespace: seaweedfs
spec:
  backoffLimit: 10
  template:
    spec:
      restartPolicy: OnFailure
      containers:
        - name: aws-cli
          image: amazon/aws-cli:2.43.0
          envFrom:
            - secretRef:
                name: seaweedfs-s3
          env:
            - name: AWS_DEFAULT_REGION
              value: us-east-1
            - name: AWS_REQUEST_CHECKSUM_CALCULATION
              value: when_required
          command:
            - sh
            - -c
            - |
              E=http://seaweedfs.seaweedfs.svc.cluster.local:8333
              aws --endpoint-url $E s3api head-bucket --bucket velero 2>/dev/null \
                || aws --endpoint-url $E s3 mb s3://velero
              aws --endpoint-url $E s3 ls
````

:::

::: details velero-values.yaml

````yaml [velero-values.yaml]
# Velero Helm values（chart: vmware-tanzu/velero 12.x）
# 安装：helm upgrade --install velero vmware-tanzu/velero --version 12.2.5 -n velero --create-namespace -f velero-values.yaml
#
# 版本对应（见 velero-plugin-for-aws 的兼容表）：Velero v1.18.x <-> plugin v1.14.x

image:
  repository: velero/velero
  tag: v1.18.5

initContainers:
  - name: velero-plugin-for-aws
    image: velero/velero-plugin-for-aws:v1.14.5
    imagePullPolicy: IfNotPresent
    volumeMounts:
      - mountPath: /target
        name: plugins

configuration:
  backupStorageLocation:
    - name: default
      provider: aws
      bucket: velero
      default: true
      config:
        region: us-east-1
        s3ForcePathStyle: "true"
        s3Url: http://seaweedfs.seaweedfs.svc.cluster.local:8333
        # 非 AWS 的 S3 实现建议关闭校验和，避免 XAmzContentSHA256Mismatch
        checksumAlgorithm: ""
  volumeSnapshotLocation: []
  # NFS / local-path 没有 CSI 快照，PV 数据用文件系统备份（Kopia）
  defaultVolumesToFsBackup: true

# 不使用云盘快照
snapshotsEnabled: false

# 文件系统备份需要每个节点运行 node-agent
deployNodeAgent: true
nodeAgent:
  # kubeadm、k3s、RKE2 默认都是此路径；MicroK8s 等自定义了 kubelet 目录的发行版需要修改
  podVolumePath: /var/lib/kubelet/pods

credentials:
  useSecret: true
  secretContents:
    cloud: |
      [default]
      aws_access_key_id=velero
      aws_secret_access_key=ChangeMe-velero-secret

# 定时备份：每天 03:00 备份业务和平台命名空间，保留 7 天
schedules:
  daily-apps:
    disabled: false
    schedule: "0 3 * * *"
    useOwnerReferencesInBackup: false
    template:
      ttl: 168h
      includedNamespaces:
        - apps
        - harbor
        - monitoring
        - argocd
  weekly-cluster:
    disabled: false
    schedule: "0 4 * * 0"
    template:
      ttl: 720h
      # 只备份资源清单（不含 PV 数据），用于整集群重建
      snapshotVolumes: false
      defaultVolumesToFsBackup: false
      excludedNamespaces:
        - kube-system
        - velero
````

:::
