# GitLab（Omnibus 单实例）+ GitLab Runner

对应文章：docs/delivery/gitlab.md

| 文件 | 作用 |
| --- | --- |
| `kustomization.yaml` | 汇总下面四个清单，`kubectl apply -k .` |
| `00-namespace.yaml` | namespace `gitlab` |
| `01-secret.yaml` | 初始 root 密码（先改掉 `ChangeMe-Shop-8xQ2-2026`） |
| `02-config.yaml` | `gitlab.rb` 片段，经 `GITLAB_OMNIBUS_CONFIG` 注入 |
| `03-gitlab.yaml` | StatefulSet + Service + SSH LoadBalancer + Traefik Ingress |
| `runner-values.yaml` | gitlab-runner chart 0.95.1 的 values |
| `gitlab-ci.yml` | 演示流水线，推送时改名为 `.gitlab-ci.yml` |

```bash
kubectl apply -k .
kubectl -n gitlab rollout status statefulset/gitlab --timeout=20m
```

前置：默认 StorageClass、Traefik（IngressClass `traefik`）、MetalLB（地址池含 192.168.2.211）。
