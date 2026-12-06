---
level: "L1 · 入门"
difficulty: "进阶"
duration: "60 分钟"
prereq: "kubeadm 部署集群、etcd 基础"
---

# etcd 备份与恢复

::: info 本文清单
所有 YAML 与脚本位于 [`labs/ops/etcd-backup/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/ops/etcd-backup)，文末「本文清单文件」一节有完整内容。
:::

etcd 保存了集群的全部状态：所有 Deployment、Secret、RBAC、CRD 对象。控制面节点全部损坏时，只要有 etcd 快照就能把集群“原样”找回来。它和 [Velero](/platform/velero) 互补：Velero 备份的是应用资源和 PV 数据，适合按命名空间恢复；etcd 快照是整个集群的时间点副本。

| 文件 | 说明 |
| --- | --- |
| `etcd-backup-cronjob.yaml` | kubeadm 集群：每 6 小时快照到 NFS，保留 14 份 |

RKE2、k3s、Talos 自带快照命令和定时任务，见各自的 [install](/start/install/) 文档。

先看备份到恢复的链路：

```mermaid
%% title: etcd 快照备份与恢复
flowchart TD
  cron["CronJob<br/>etcd-backup"]:::backend
  job["备份 Job<br/>控制面节点"]:::backend
  etcd[("etcd<br/>127.0.0.1:2379")]:::database
  pvc[("NFS PVC<br/>保留 14 份")]:::database
  stop["移走静态 Pod<br/>暂停写入"]:::security
  restore["etcdutl snapshot restore"]:::backend
  newdir[("新数据目录")]:::database
  back["恢复控制面<br/>从快照"]:::cloud

  cron -->|"每 6 小时"| job
  job -->|"snapshot save"| etcd
  etcd -->|"快照落盘"| pvc
  pvc -->|"取出快照"| restore
  stop -->|"停掉控制面"| restore
  restore -->|"还原到"| newdir
  newdir -->|"替换目录"| back
  back -->|"重启"| etcd
```

## 定时快照

先确认镜像版本与集群 etcd 一致：

```bash
kubectl -n kube-system get pod -l component=etcd -o jsonpath='{..image}'
```

修改 `etcd-backup-cronjob.yaml` 中的镜像后：

```bash
kubectl apply -f etcd-backup-cronjob.yaml
```

立即触发一次测试：

```bash
kubectl -n kube-system create job --from=cronjob/etcd-backup etcd-backup-manual
```

```bash
kubectl -n kube-system logs job/etcd-backup-manual -c rotate
```

## 手动快照（在控制面节点上）

```bash
sudo ETCDCTL_API=3 etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key snapshot save /var/backups/etcd-$(date +%F).db
```

节点上没有 etcdctl 时，可以借用 etcd Pod：`kubectl -n kube-system exec etcd-<节点名> -- etcdctl ...`（证书路径相同）。

查看快照信息：

```bash
sudo etcdutl snapshot status /var/backups/etcd-2026-12-01.db -w table
```

## 恢复演练（kubeadm，单控制面示例）

恢复会把集群退回到快照时刻，之后创建的对象全部丢失。先在实验集群里练习。

1. 停止控制面（把静态 Pod 清单移走，kubelet 会停掉对应容器）：

```bash
sudo mkdir -p /etc/kubernetes/manifests.bak && sudo mv /etc/kubernetes/manifests/*.yaml /etc/kubernetes/manifests.bak/
```

2. 把快照恢复到新的数据目录：

```bash
sudo etcdutl snapshot restore /var/backups/etcd-2026-12-01.db --data-dir /var/lib/etcd-restore
```

3. 替换数据目录并恢复控制面：

```bash
sudo mv /var/lib/etcd /var/lib/etcd.old && sudo mv /var/lib/etcd-restore /var/lib/etcd
```

```bash
sudo mv /etc/kubernetes/manifests.bak/*.yaml /etc/kubernetes/manifests/
```

```bash
kubectl get nodes && kubectl get pods -A
```

多控制面集群需要在每个成员上用同一份快照、各自的 `--name` 和 `--initial-cluster` 参数恢复，步骤见 [官方文档](https://etcd.io/docs/latest/op-guide/recovery/)。

## 常用健康检查

```bash
kubectl -n kube-system exec etcd-cp-1 -- etcdctl --endpoints=https://127.0.0.1:2379 --cacert=/etc/kubernetes/pki/etcd/ca.crt --cert=/etc/kubernetes/pki/etcd/server.crt --key=/etc/kubernetes/pki/etcd/server.key endpoint status --cluster -w table
```

关注：每个成员的 `DB SIZE`（默认配额 2GB，接近时需要 `defrag`）、`IS LEADER` 是否稳定、`RAFT TERM` 是否频繁增长（说明在频繁选主）。

官方文档：https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/

## 本文清单文件

以下文件位于仓库的 [`labs/ops/etcd-backup/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/ops/etcd-backup)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/ops/etcd-backup
```

::: details etcd-backup-cronjob.yaml

````yaml [etcd-backup-cronjob.yaml]
# kubeadm 集群（堆叠 etcd）的 etcd 定时快照。
# 运行在控制面节点上，读取 /etc/kubernetes/pki/etcd 证书，快照保存到 NFS PVC，保留最近 14 份。
# RKE2 / k3s / Talos 自带快照功能，不需要此 CronJob。
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: etcd-backup
  namespace: kube-system
spec:
  accessModes:
    - ReadWriteOnce
  storageClassName: nfs-client
  resources:
    requests:
      storage: 5Gi
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: etcd-backup
  namespace: kube-system
spec:
  schedule: "0 */6 * * *"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 3
  failedJobsHistoryLimit: 3
  jobTemplate:
    spec:
      backoffLimit: 2
      template:
        spec:
          restartPolicy: OnFailure
          hostNetwork: true          # 通过 127.0.0.1:2379 访问本机 etcd
          nodeSelector:
            node-role.kubernetes.io/control-plane: ""
          tolerations:
            - key: node-role.kubernetes.io/control-plane
              operator: Exists
              effect: NoSchedule
          initContainers:
            # etcd 官方镜像没有 shell，这一步直接调用 etcdctl 写到固定文件名
            - name: snapshot
              image: registry.k8s.io/etcd:3.7.4-0   # 与集群 etcd 版本保持一致：kubectl -n kube-system get pod -l component=etcd -o jsonpath='{..image}'
              command:
                - /usr/local/bin/etcdctl
                - --endpoints=https://127.0.0.1:2379
                - --cacert=/etc/kubernetes/pki/etcd/ca.crt
                - --cert=/etc/kubernetes/pki/etcd/healthcheck-client.crt
                - --key=/etc/kubernetes/pki/etcd/healthcheck-client.key
                - snapshot
                - save
                - /backup/latest.db
              volumeMounts:
                - name: etcd-certs
                  mountPath: /etc/kubernetes/pki/etcd
                  readOnly: true
                - name: backup
                  mountPath: /backup
          containers:
            # 按时间重命名并清理旧快照
            - name: rotate
              image: busybox:1.36
              command:
                - sh
                - -c
                - |
                  set -e
                  TS=$(date +%Y%m%d-%H%M%S)
                  mv /backup/latest.db /backup/etcd-$TS.db
                  ls -1t /backup/etcd-*.db | tail -n +15 | xargs -r rm -f
                  ls -lh /backup
              volumeMounts:
                - name: backup
                  mountPath: /backup
          volumes:
            - name: etcd-certs
              hostPath:
                path: /etc/kubernetes/pki/etcd
                type: Directory
            - name: backup
              persistentVolumeClaim:
                claimName: etcd-backup
````

:::
