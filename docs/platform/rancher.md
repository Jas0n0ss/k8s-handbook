---
level: "L3 · 平台"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Traefik、cert-manager、Helm"
---

# Rancher

::: info 本文清单
所有 YAML 与脚本位于 [`labs/platform/rancher/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/rancher)，文末「本文清单文件」一节有完整内容。
:::

Rancher 是多集群管理平台：图形化管理工作负载、导入或创建下游集群、统一认证和 RBAC。下面是三种常见安装方式，按你的网络环境选一种。

先看三种暴露方式怎么选：

```mermaid
%% title: Rancher 三种暴露方式的选择
flowchart TD
  pub{"有公网域名？"}
  multi{"要管多集群吗？"}
  a["方式 A<br/>HTTP IngressRoute"]:::frontend
  b["方式 B<br/>Let's Encrypt"]:::security
  c["方式 C<br/>私有 CA"]:::security
  tr["Traefik<br/>域名路由"]:::cloud
  rs["Rancher<br/>cattle-system"]:::backend
  ag["cattle-agent<br/>下游集群"]:::messagebus

  pub -->|"否"| multi
  pub -->|"是"| b
  multi -->|"否"| a
  multi -->|"是"| c
  a -->|"接入"| tr
  b -->|"接入"| tr
  c -->|"接入"| tr
  tr -->|"转发"| rs
  rs -->|"HTTPS 管理"| ag
```

| 文件 | 说明 |
| --- | --- |
| `values.yml` | 方式 A 的 Helm values：`tls: external`、单副本、关闭 chart 自带 Ingress |
| `rancher-ingressroute.yaml` | 方式 A 的 Traefik IngressRoute（`rancher.home.arpa`） |
| `private-ca-issuer.yaml` | 方式 C 的 cert-manager ClusterIssuer |

前置条件：已安装 Helm 3 和 [Traefik](/platform/traefik)。Rancher 对 Kubernetes 版本有上限要求（2.16 要求 `< 1.38`），安装前查看[支持矩阵](https://www.suse.com/suse-rancher/support-matrix/)。

```bash
helm repo add rancher-stable https://releases.rancher.com/server-charts/stable && helm repo update
```

---

## 方式 A：内网 HTTP + Traefik IngressRoute（本仓库默认）

适合家用实验环境，与 `network/traefik/values.yaml`（只开 IngressRoute）配合使用。

```bash
helm upgrade --install rancher rancher-stable/rancher --version 2.16.0 -n cattle-system --create-namespace -f values.yml
```

```bash
kubectl apply -f rancher-ingressroute.yaml
```

```bash
kubectl -n cattle-system rollout status deploy/rancher
```

浏览器打开 `http://rancher.home.arpa`，用 `values.yml` 中的 `bootstrapPassword` 登录。忘记时可以这样取回：

```bash
kubectl get secret -n cattle-system bootstrap-secret -o go-template='{{.data.bootstrapPassword|base64decode}}{{"\n"}}'
```

注意：导入下游集群时，cattle-agent 需要通过 HTTPS 连接 Rancher。纯 HTTP 只适合单集群体验，要管理多个集群请用方式 B 或 C。

---

## 方式 B：公网域名 + Let's Encrypt

需要一个你拥有的公网域名，DNS A 记录指向集群入口 IP，且公网能访问 80 端口。Traefik 需开启 Ingress provider（使用 `network/traefik/tls-values.yml`）。

```bash
helm repo add jetstack https://charts.jetstack.io && helm repo update
```

```bash
helm upgrade --install cert-manager jetstack/cert-manager --version v1.21.3 -n cert-manager --create-namespace --set crds.enabled=true
```

```bash
helm upgrade --install rancher rancher-stable/rancher --version 2.16.0 -n cattle-system --create-namespace --set hostname=rancher.example.com --set replicas=1 --set ingress.tls.source=letsEncrypt --set letsEncrypt.email=you@example.com --set letsEncrypt.ingress.class=traefik --set ingress.ingressClassName=traefik
```

```bash
kubectl -n cattle-system rollout status deploy/rancher
```

---

## 方式 C：内网 + 私有 CA（cert-manager 签发）

### C.1 生成私有根 CA

```bash
openssl genrsa -out rootCA.key 4096
```

```bash
openssl req -x509 -new -nodes -key rootCA.key -sha256 -days 3650 -out rootCA.crt -subj "/CN=Homelab Private CA"
```

妥善保管 `rootCA.key`，不要提交到 Git；把 `rootCA.crt` 导入客户端系统或浏览器的受信任根证书。

### C.2 安装 cert-manager 并创建 ClusterIssuer

```bash
helm upgrade --install cert-manager jetstack/cert-manager --version v1.21.3 -n cert-manager --create-namespace --set crds.enabled=true
```

```bash
kubectl -n cert-manager create secret tls private-ca --cert=rootCA.crt --key=rootCA.key
```

```bash
kubectl apply -f private-ca-issuer.yaml
```

### C.3 把 CA 证书交给 Rancher

`privateCA=true` 时，Rancher 需要在 `cattle-system` 中读取名为 `tls-ca` 的 Secret，键名必须是 `cacerts.pem`，下游集群的 agent 用它校验 Rancher 证书：

```bash
kubectl create namespace cattle-system
```

```bash
kubectl -n cattle-system create secret generic tls-ca --from-file=cacerts.pem=rootCA.crt
```

### C.4 签发 Rancher 证书并安装

`rancher-certificate.yaml`：

```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata:
  name: rancher-cert
  namespace: cattle-system
spec:
  secretName: tls-rancher-ingress
  issuerRef:
    name: private-ca-issuer
    kind: ClusterIssuer
  commonName: rancher.home.arpa
  dnsNames:
    - rancher.home.arpa
```

```bash
kubectl apply -f rancher-certificate.yaml
```

```bash
helm upgrade --install rancher rancher-stable/rancher --version 2.16.0 -n cattle-system --set hostname=rancher.home.arpa --set replicas=1 --set ingress.tls.source=secret --set privateCA=true --set ingress.ingressClassName=traefik
```

```bash
kubectl -n cattle-system get certificate,ingress
```

内网域名建议用 RFC 8375 保留的 `home.arpa`。`.local` 是 mDNS 专用后缀，部分系统解析会出问题。

---

## 排障

| 现象 | 处理 |
| --- | --- |
| 页面一直跳转或 404 | 确认 `hostname` 与 IngressRoute / Ingress 的域名一致 |
| Ingress 不生效 | 方式 B/C 依赖 Traefik 的 Ingress provider，`values.yaml` 版 Traefik 默认未开启 |
| 下游集群 agent 报证书错误 | 方式 C 缺少 `tls-ca` Secret，或 Secret 键名不是 `cacerts.pem` |
| `helm install` 报 kubeVersion 不满足 | 集群版本超出该 Rancher 版本的支持范围，换匹配的 Rancher 版本 |

官方文档：https://ranchermanager.docs.rancher.com/getting-started/installation-and-upgrade/install-upgrade-on-a-kubernetes-cluster

## 本文清单文件

以下文件位于仓库的 [`labs/platform/rancher/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/rancher)，克隆仓库后可直接使用：

```bash
git clone https://github.com/Jas0n0ss/k8s-handbook.git
cd k8s-handbook/labs/platform/rancher
```

::: details private-ca-issuer.yaml

````yaml [private-ca-issuer.yaml]
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: private-ca-issuer
spec:
  ca:
    secretName: private-ca
````

:::

::: details rancher-ingressroute.yaml

````yaml [rancher-ingressroute.yaml]
# rancher-ingressroute.yaml
apiVersion: traefik.io/v1alpha1
kind: IngressRoute
metadata:
  name: rancher-http-route
  namespace: cattle-system  # 必须与 Rancher 在同一命名空间
spec:
  entryPoints:
    - web # 监听 HTTP (80端口)
  routes:
    - match: Host(`rancher.home.arpa`)
      kind: Rule
      services:
        - name: rancher # 请确认此名称与 `kubectl get svc -n cattle-system` 输出一致
          port: 80
````

:::

::: details values.yml

````yaml [values.yml]
# Rancher Helm values（chart: rancher-stable/rancher 2.16）
# 场景：内网，Traefik IngressRoute 暴露 rancher.home.arpa，TLS 在 Traefik 终结或不启用。
# 安装：helm upgrade --install rancher rancher-stable/rancher --version 2.16.0 -n cattle-system --create-namespace -f values.yml

# 必须与 rancher-ingressroute.yaml 中的 Host 一致
hostname: rancher.home.arpa

# 首次登录的引导密码，部署前修改；登录后 Rancher 会要求设置新密码
bootstrapPassword: "ChangeMe-rancher"

# 不使用 chart 自带的 Ingress，改用 rancher-ingressroute.yaml
ingress:
  enabled: false

# TLS 由外部（Traefik）负责，Rancher 本身只提供 HTTP
tls: external

# 家用集群单副本即可；Rancher 的数据存在 Kubernetes API（etcd）里，不需要 PV
replicas: 1

resources:
  requests:
    cpu: 200m
    memory: 512Mi
  limits:
    memory: 2Gi
````

:::
