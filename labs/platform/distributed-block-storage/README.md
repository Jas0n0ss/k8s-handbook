# 分布式块存储实验清单

配套文章：[分布式块存储：Ceph、Longhorn、Mayastor 与云盘](../../../docs/platform/distributed-block-storage.md)

| 文件 | 用途 | 前置 |
| --- | --- | --- |
| `mayastor-storageclass.yaml` | Mayastor 3 副本 StorageClass | 3 节点、hugepages、nvme-tcp |
| `mayastor-pvc-pod.yaml` | Mayastor PVC + 写入压测 Pod | 已 apply StorageClass |
| `piraeus-linstorcluster.yaml` | Piraeus LINSTOR 集群与 LVM 存储池 | DRBD 内核模块、LVM `vg1` |
| `piraeus-storageclass.yaml` | Piraeus 3 副本 StorageClass | 已 apply LinstorCluster |
| `piraeus-pvc-pod.yaml` | Piraeus PVC + Pod | 已 apply StorageClass |
| `aws-ebs-gp3-storageclass.yaml` | AWS EBS gp3 | EBS CSI add-on |
| `gce-pd-ssd-storageclass.yaml` | GCP PD SSD | GCE PD CSI |
| `azure-disk-premium-storageclass.yaml` | Azure Premium Disk | Azure Disk CSI |
| `alibaba-essd-storageclass.yaml` | 阿里云 ESSD | Alibaba Cloud Disk CSI |
| `cloud-pvc-pod.yaml` | 公有云通用 PVC/Pod | 改 `storageClassName` |

Ceph RBD 与 Longhorn 的实验在 [`../storage-ceph-longhorn/`](../storage-ceph-longhorn/)。

## 快速验证

```bash
kubectl apply -f mayastor-storageclass.yaml
kubectl apply -f mayastor-pvc-pod.yaml
kubectl wait --for=condition=Ready pod/mayastor-demo --timeout=180s
kubectl exec mayastor-demo -- df -h /data
```

云上：

```bash
kubectl apply -f aws-ebs-gp3-storageclass.yaml
kubectl apply -f cloud-pvc-pod.yaml
kubectl get pvc,pod -o wide
```
