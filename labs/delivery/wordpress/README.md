# WordPress + MySQL

对应文章：docs/delivery/wordpress.md

| 文件 | 作用 |
| --- | --- |
| `01-namespace.yaml` | namespace `blog` |
| `02-secret.yaml` | MySQL root / 应用账号（先改掉 `ChangeMe-*`） |
| `03-mysql.yaml` | headless Service + MySQL 8.4 StatefulSet |
| `04-wordpress.yaml` | RWX PVC（`nfs-csi`）+ WordPress Deployment（2 副本）+ Service |
| `05-ingress.yaml` | Traefik Ingress `blog.home.arpa` |
| `06-backup-cronjob.yaml` | 每日 mysqldump 到 PVC，保留 7 份 |

```bash
kubectl apply -k .
kubectl -n blog rollout status statefulset/mysql
kubectl -n blog rollout status deployment/wordpress
```

没有 `nfs-csi` 时，按 `04-wordpress.yaml` 顶部注释改成 RWO + `Recreate` + 1 副本。
