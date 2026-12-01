# 私有云综合案例：从裸机到业务

对应文章：docs/delivery/private-cloud.md

| 文件 | 作用 |
| --- | --- |
| `install-addons.sh` | 第 3~5 层：MetalLB、Traefik、csi-driver-nfs、metrics-server（版本固定） |
| `nfs-csi-storageclass.yaml` | 指向 `192.168.2.101:/nfs` 的 StorageClass `nfs-csi` |
| `smoke-test.yaml` | 端到端冒烟：RWX 卷 + 跨节点副本 + Ingress + LoadBalancer |
| `acceptance.sh` | 按层验收，退出码 = 失败项数 |

第 1~2 层（主机准备、kubeadm、CNI）复用 `labs/start/environment/` 与 `labs/start/cluster-install/`。

```bash
bash labs/delivery/private-cloud/install-addons.sh
kubectl apply -f labs/delivery/private-cloud/smoke-test.yaml
bash labs/delivery/private-cloud/acceptance.sh
```
