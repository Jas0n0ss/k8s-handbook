---
level: "L4 · 实战"
difficulty: "实战"
duration: "70 分钟"
prereq: "External Secrets、Vault、OIDC、Higress 基础"
---

# 密钥与身份：External Secrets、Vault 与 OIDC

> 当前实战里 `shop-secrets` 还是一份带 `ChangeMe-*` 的 YAML，Higress 的 Key Auth 也停留在控制台配置。这两个问题不解决，「Git 是唯一事实来源」在密钥这一层就是假的：密钥进了 Git，鉴权配置不在 Git。这一章把密钥外置和工作负载身份补齐，并把入口鉴权从共享 Key 升级到 OIDC。

## 你将学到

- External Secrets Operator 如何把 Vault / 云密钥库同步成 Kubernetes Secret
- Vault KV v2、`ClusterSecretStore`、`ExternalSecret` 的最小闭环
- Sealed Secrets 与 External Secrets 的适用边界
- 用 Dex 做实验 IdP，在 Higress 上启用 OIDC 登录
- 密钥轮换、命名空间隔离与「Secret 不再进 Git」的验收方式

## 为什么需要它

三个现实问题：

1. **Secret 进 Git 等于泄露**。即使仓库私有，CI 缓存、fork、日志、离职权限都会扩大暴露面。
2. **共享 Key 无法追溯**。所有调用方共用一个 key，无法知道是谁调的，也无法按用户撤销。
3. **GitOps 出现断点**。Argo CD 能同步 Deployment，却不能同步「不该进 Git 的 Secret」，只能手工 `kubectl create`，漂移无法审计。

External Secrets 的思路是：Git 里只放**引用**（去哪个密钥库取哪个 key），真实值由 Operator 在集群内同步。OIDC 的思路是：入口不再校验共享密钥，而是把用户重定向到 IdP，拿回短期 token。

## 核心概念

```mermaid
%% title: Secret 外置与 OIDC 登录
flowchart TB
  git("Git<br/>ExternalSecret 引用"):::external --> argo("Argo CD"):::cloud
  argo --> eso("External Secrets<br/>Operator"):::security
  eso -->|"读取"| vault[("Vault / 云密钥库")]:::database
  eso -->|"创建/刷新"| secret("K8s Secret<br/>shop-secrets"):::security
  secret --> pods("order / payment / inventory"):::backend
  user("用户"):::external --> hg("Higress"):::security
  hg -->|"OIDC"| dex("Dex / Entra ID"):::cloud
  dex -->|"token"| hg
  hg --> web("web"):::frontend
```

| 组件 | 职责 | 不该做什么 |
| --- | --- | --- |
| Vault | 密钥存储、版本、审计、租约 | 不直接给应用发长期 token |
| External Secrets | 把外部密钥同步成 Secret | 不把值写回 Git |
| Sealed Secrets | 用集群公钥加密 Secret，密文可进 Git | 不适合跨集群大规模轮换 |
| Dex / Entra ID | 身份提供方，签发 OIDC token | 不保存业务权限，权限仍由网关/服务判断 |

## 动手实验

清单在 [`labs/delivery/fullstack/hardening/secrets/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/hardening/secrets) 与 [`oidc/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/hardening/oidc)。

### 步骤 1 · 安装 External Secrets Operator

```bash
helm repo add external-secrets https://charts.external-secrets.io
helm repo update
```

```bash
helm upgrade --install external-secrets external-secrets/external-secrets --version 2.15.0 \
  -n external-secrets --create-namespace \
  -f labs/delivery/fullstack/hardening/secrets/eso-values.yaml \
  --wait --timeout 5m
```

```bash
kubectl -n external-secrets get pods
```

预期三个组件（controller、cert-controller、webhook）都是 `Running`。

### 步骤 2 · 起一个实验 Vault

```bash
kubectl apply -f labs/delivery/fullstack/hardening/secrets/vault-dev.yaml
kubectl -n hardening rollout status deploy/vault --timeout=3m
kubectl -n hardening logs job/vault-seed --tail=20
```

预期最后能看到：

```text
====== Data ======
Key                Value
---                -----
MYSQL_PASSWORD     ChangeMe-MySQL
REDIS_PASSWORD     ChangeMe-Redis
NACOS_USERNAME     nacos
NACOS_PASSWORD     ChangeMe-Nacos
```

> Vault dev 模式数据在内存、root token 固定，**只能用于实验**。生产用 Raft HA + 自动解封 + Kubernetes Auth，ESO 用 `serviceAccountRef` 而不是 token。

### 步骤 3 · 建立 SecretStore 与 ExternalSecret

```bash
kubectl apply -f labs/delivery/fullstack/hardening/secrets/cluster-secret-store.yaml
```

```bash
kubectl -n shop get externalsecret shop-secrets
kubectl -n shop get secret shop-secrets
```

预期：

```text
NAME           STORE           STATUS   READY
shop-secrets   vault-backend   Valid    True
```

验证值确实来自 Vault：

```bash
kubectl -n shop get secret shop-secrets -o jsonpath='{.data.MYSQL_PASSWORD}' | base64 -d; echo
```

```text
ChangeMe-MySQL
```

现在 Git 里只需要提交 `ExternalSecret`，真实值在 Vault。把原来的 `98-shop-secrets.example.yaml` 从部署路径移除，避免两套 Secret 互相覆盖。

### 步骤 4 · Sealed Secrets 作为轻量替代

没有 Vault 时，可以用 Sealed Secrets：

```bash
helm repo add sealed-secrets https://bitnami-labs.github.io/sealed-secrets
helm upgrade --install sealed-secrets sealed-secrets/sealed-secrets --version 2.22.0 -n kube-system
```

```bash
kubectl -n shop create secret generic shop-secrets \
  --from-literal=MYSQL_PASSWORD='ChangeMe-MySQL' \
  --dry-run=client -o yaml > /tmp/shop-secrets.yaml
kubeseal --format yaml < /tmp/shop-secrets.yaml > sealed-shop-secrets.yaml
kubectl apply -f sealed-shop-secrets.yaml
```

选型：

| 方案 | 优点 | 代价 |
| --- | --- | --- |
| External Secrets + Vault | 集中管理、版本、审计、轮换 | 多一个 Vault 要运维 |
| Sealed Secrets | 轻量，密文可直接进 Git | 轮换与跨集群管理弱 |
| 云密钥库 + ESO | 托管、与云 IAM 集成 | 绑定云厂商 |

### 步骤 5 · 用 Dex 起一个 OIDC IdP

```bash
kubectl apply -f labs/delivery/fullstack/hardening/oidc/dex.yaml
kubectl -n hardening rollout status deploy/dex --timeout=3m
```

把域名写进 hosts：

```bash
echo "192.168.2.220 dex.home.arpa" | sudo tee -a /etc/hosts
curl -k https://dex.home.arpa/.well-known/openid-configuration | jq '.issuer, .authorization_endpoint'
```

预期：

```json
"https://dex.home.arpa"
"https://dex.home.arpa/auth"
```

### 步骤 6 · 在 Higress 启用 OIDC

配置在 [`higress-oidc-config.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/hardening/oidc/higress-oidc-config.yaml)。控制台步骤：

1. 打开 Higress 控制台 → 插件市场 → **OIDC 认证** → 启用。
2. 粘贴 `config.yaml` 内容。
3. 在 `shop.home.arpa` 路由上应用该插件。

无痕窗口打开 `https://shop.home.arpa`，应跳转到 Dex，登录：

```text
用户名：admin@home.arpa
密码：ChangeMe-OIDC
```

登录后回到商城页面。退出地址：

```text
https://shop.home.arpa/oauth2/sign_out
```

> OIDC 插件目前由控制台管理，不在 Ingress 注解里。生产做法：控制台配置一次 → 导出配置 → 提交到部署仓库；或者用 WasmPlugin CR 固化，但字段随版本变化，升级时要回归。

## 生产边界

- Vault 用 Raft + 三副本，启用 audit device；不要把 root token 放进 Secret。
- ESO 用 Vault Kubernetes Auth：每个命名空间一个 ServiceAccount，Vault role 限定路径。
- Secret 轮换后应用要能重载：Java 用 Spring Cloud 刷新，Go/Rust 需要监听文件或重启；当前 demo 是重启生效。
- OIDC 客户端 secret 放 Vault，Higress 插件配置从 Vault/ExternalSecret 渲染，不写进 Git。
- 给 OIDC 加分组/角色映射，`admin` 与普通用户走不同 AuthorizationPolicy。
- 退出、会话过期、cookie 域、HTTPS 必须一起验证。

## 常见问题与排错

**ExternalSecret 一直 `SecretSyncedError`**

```bash
kubectl -n shop describe externalsecret shop-secrets
kubectl -n external-secrets logs deploy/external-secrets --tail=50
```

常见原因：Vault 地址不可达、token 错、KV v2 路径写成 `secret/data/shop`（ESO 的 `path` 是 `secret`，remoteRef 才是 `shop`）。

**Secret 创建了但 Pod 没更新**

Secret 更新不会自动重启 Pod。演示里执行：

```bash
kubectl -n shop rollout restart deploy/order-service deploy/payment-service deploy/inventory-service
```

**OIDC 回调 404 / redirect_uri_mismatch**

Dex 的 `redirectURIs` 必须与 Higress 的 `redirect_url` 完全一致，包括协议、域名、路径和结尾斜杠。

**登录后 403**

认证成功不等于授权。检查 Higress 路由的插件规则、Istio `AuthorizationPolicy` 是否允许该身份；先看网关访问日志里的 `response_code` 与 `x-forwarded-user`。

## 进阶挑战

1. 把 Dex 换成 Entra ID，配 group claim，并让 `shop-admin` 组才能访问 `/admin`。
2. 用 Vault 的动态数据库凭据替换静态 MySQL 密码，观察租约到期后的重连。
3. 用 ESO 的 `PushSecret` 把签名公钥回写到 Vault，形成单向同步。
4. 给 ExternalSecret 加 `refreshInterval: 1m`，验证轮换后不重启 Pod 的失败现象。

## 小结

密钥与身份要拿到三个可验证的结果，装几个组件并不重要：

- Git 里没有明文 Secret，只有引用；
- Secret 由 Operator 同步，漂移可发现；
- 入口鉴权从共享 Key 升级为可追溯的用户身份。

下一章把「镜像是否可信」补上：签名、SBOM 与准入验签。
