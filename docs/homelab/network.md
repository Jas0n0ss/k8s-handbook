---
level: "L4 · 实战"
difficulty: "进阶"
duration: "80 分钟"
prereq: "MetalLB、Traefik、cert-manager；OIDC 基础"
---

# 网络、安全与身份：DNS、密码库、SSO 与隧道

> 这一类应用决定 Homelab 的「地基」：DNS 决定家里所有设备能不能上网，密码库决定你的账号安全，身份中心决定其他应用要不要各自维护账号，隧道决定你在外面怎么安全地回来。它们的共同要求是：**先保证自己能访问，再谈暴露到公网**。

| 应用 | 作用 | 资源 | 暴露方式 | 关键风险 |
| --- | --- | --- | --- | --- |
| AdGuard Home | 全屋 DNS 与广告过滤 | 128 MB + 2 GB | MetalLB 固定 IP:53 | 配错上游会导致全家断网 |
| Vaultwarden | Bitwarden 兼容密码库 | 256 MB + 10 GB | HTTPS Ingress | 必须 HTTPS，必须备份 |
| Authentik | IdP：OIDC/SAML/LDAP/Passkey | 1 GB + 10 GB | HTTPS Ingress | 它是「万能钥匙」，必须强认证 |
| Cloudflared | 无公网 IP 的反向隧道 | 128 MB × 2 | 出站连接 | 等于把内网入口交给 Cloudflare |

## 你将学到

- 用 MetalLB 给 AdGuard 一个固定内网 IP，并安全地切换全家 DNS
- 用 cert-manager 给 Vaultwarden 签发证书，配置管理员令牌与关闭注册
- 用 Authentik 建一个 OIDC 应用，并理解「支持 OIDC 的应用」与「只能靠 Forward Auth 的应用」的差别
- 用 Cloudflared 把内网服务发布到自有域名，同时用 Access 策略限制访问者
- 为这些「钥匙类」应用设计备份与恢复顺序

## 核心概念

### DNS 是单点，先准备回滚

AdGuard 一旦接管路由器 DNS，配置错误的表现是「全家所有设备都上不了网」。上线前必须准备两条回滚路径：

- 路由器 DHCP 的 DNS 改回运营商或公共 DNS（最快）。
- AdGuard 的 upstream 保留一个可用的公共 DNS，不要只写 DoH。

另外，AdGuard 的 DNS 服务用 `LoadBalancer` 暴露在 `192.168.2.240:53`。MetalLB 的 L2 模式下，这个 IP 只会在一个节点上响应；节点重启时 DNS 会短暂中断，家用场景可接受，但不能和关键业务共用。

### 密码库必须 HTTPS

Vaultwarden 的 Web 端依赖 Web Crypto API，浏览器只在安全上下文（HTTPS 或 localhost）里提供该 API。用 `http://vault.home.arpa` 打开会看到空白页或「Cannot read properties of undefined」。必须给 Ingress 配 TLS，哪怕证书是私有 CA 签的。

### 身份中心的两种接入方式

| 应用类型 | 接入方式 | 例子 |
| --- | --- | --- |
| 原生支持 OIDC/SAML | 在应用里配置 Authentik 的 Client ID/Secret | Grafana、Argo CD、Dify、Langfuse |
| 只支持账号密码 | 用 Authentik 的 Proxy Provider + Forward Auth | 老版本应用、内部工具 |

Forward Auth 的思路是：Traefik 在转发请求前先问 Authentik「这个请求有没有登录」，没有就跳转登录页，登录后再带用户头转发。它不改变应用本身的登录逻辑，适合「不想改应用代码」的场景，但需要额外部署 outpost。

### 隧道不是 VPN

Cloudflared 建立的是「集群 → Cloudflare 边缘」的出站连接，Cloudflare 把公网请求送进来。它不需要公网 IP，也不开放路由器端口，但意味着：

- 所有流量经过 Cloudflare，敏感服务要评估合规。
- 隧道 Token 就是入口凭证，泄露等于把内网暴露给攻击者。
- 必须在 Cloudflare 侧配 Access 策略（邮箱、Google、GitHub 等），不要只靠应用自己的登录页。

## 实验一：AdGuard Home 接管 DNS

**目标**：部署 AdGuard Home，通过 `192.168.2.240:53` 提供 DNS，`adguard.home.arpa` 管理；验证广告域名被拦截，再切换路由器 DNS。

**环境**：已装 MetalLB 且地址池包含 `192.168.2.240`（见 [MetalLB](/platform/metallb)）。清单在 [`labs/homelab/network/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/homelab/network)。

```bash
kubectl apply -f labs/homelab/network/adguard.yaml
kubectl -n dns rollout status deploy/adguard --timeout=180s
kubectl -n dns get pod,svc
```

```console
NAME                       TYPE           CLUSTER-IP      EXTERNAL-IP     PORT(S)
service/adguard-dns        LoadBalancer   10.96.10.11     192.168.2.240   53:30531/TCP,53:30531/UDP
service/adguard-web        ClusterIP      10.96.10.12     <none>          3000/TCP
```

**初始化**：浏览器打开 `http://adguard.home.arpa`，会跳到安装向导，设置管理员账号与上游 DNS。建议上游写成：

```text
https://dns.quad9.net/dns-query
https://dns.alidns.com/dns-query
```

国内网络环境下，纯国外 DoH 可能超时；至少保留一个可用的国内上游，再在「过滤器」里加广告规则（如 AdGuard DNS filter、EasyList China）。

**验证 DNS**：

```bash
dig @192.168.2.240 example.com +short
dig @192.168.2.240 doubleclick.net +short
```

```console
93.184.216.34
0.0.0.0
```

第二条返回 `0.0.0.0` 或空，说明拦截生效。确认无误后，把路由器的 DHCP DNS 改成 `192.168.2.240`，再把 AdGuard 自己的上游指向公共 DNS，避免环回。

如果安装向导里把管理端口从 `3000` 改成了 `80`，记得同步修改 Ingress 后端端口和 Service 的 `targetPort`。

**注意**：不要在同一台机器上把 AdGuard 的上游写成自己的 DNS；也不要让 AdGuard 依赖它正在保护的域名（例如 `adguard.home.arpa` 的解析）。

## 实验二：Vaultwarden 密码库

**目标**：部署 Vaultwarden，HTTPS 可访问，关闭公开注册，配置管理员令牌；手机 App 能同步。

**步骤 1 · 准备证书**

确保 `lab-ca` ClusterIssuer 可用（见 [cert-manager](/platform/cert-manager)）：

```bash
kubectl get clusterissuer lab-ca
```

**步骤 2 · 安装**

```bash
helm repo add vaultwarden https://guerzon.github.io/vaultwarden
helm repo update vaultwarden
helm install vaultwarden vaultwarden/vaultwarden --version 0.46.4 \
  -n vault --create-namespace \
  -f labs/homelab/network/vaultwarden-values.yaml
```

```yaml [labs/homelab/network/vaultwarden-values.yaml]
domain: https://vault.home.arpa
# 首次部署先允许注册，创建账号后改成 false 再 helm upgrade
signupsAllowed: true
adminToken:
  value: "ChangeMe-vaultwarden-admin"
storage:
  data:
    name: vaultwarden-data
    size: 10Gi
    path: /data
ingress:
  enabled: true
  class: traefik
  hostname: vault.home.arpa
  tls: true
  tlsSecret: vaultwarden-tls
  additionalAnnotations:
    cert-manager.io/cluster-issuer: lab-ca
```

`domain` 必须与实际访问地址完全一致（协议、域名、端口），否则 WebSocket 和邀请链接会错。生产环境把 `adminToken` 换成 Argon2 哈希，而不是明文。

**步骤 3 · 验收**

```bash
kubectl -n vault rollout status sts/vaultwarden --timeout=300s
kubectl -n vault get certificate,ingress
curl -sk https://vault.home.arpa/alive
```

```console
OK
```

打开 `https://vault.home.arpa` 注册第一个账号（values 里先保留 `signupsAllowed: true`），建完后把它改成 `false` 并 `helm upgrade`，避免任何人都能注册。也可以配置 SMTP 后用 `/admin` 的邀请功能。手机 App 的服务器地址填 `https://vault.home.arpa`；私有 CA 需要把根证书装到手机信任链，或者改用公网可信证书。

**备份**：Vaultwarden 的数据都在 `/data`（SQLite 数据库、附件、RSA 密钥、配置）。备份 PVC 即可，但恢复时要注意文件权限：

```bash
kubectl -n vault exec sts/vaultwarden -- ls -l /data
```

## 实验三：Authentik 身份中心

**目标**：部署 Authentik，完成初始管理员设置，创建一个 OIDC 应用；理解如何给 Grafana 这类支持 OIDC 的应用接 SSO。

**步骤 1 · 部署 PostgreSQL**

```bash
kubectl create namespace auth
kubectl apply -f labs/homelab/network/authentik-db.yaml
kubectl -n auth rollout status sts/authentik-pg --timeout=180s
```

完整清单见 `labs/homelab/network/authentik-db.yaml`；数据库名、用户、密码要与 chart values 完全一致。

**步骤 2 · 安装 Authentik**

```bash
helm repo add authentik https://charts.goauthentik.io
helm repo update authentik
helm install authentik authentik/authentik --version 2026.11.0 \
  -n auth \
  -f labs/homelab/network/authentik-values.yaml
```

```yaml [labs/homelab/network/authentik-values.yaml]
authentik:
  secret_key: "ChangeMe-authentik-secret-key"
  postgresql:
    host: authentik-pg
    name: authentik
    user: authentik
    password: "ChangeMe-authentik-db"
postgresql:
  enabled: false
server:
  ingress:
    enabled: true
    ingressClassName: traefik
    hosts:
      - auth.home.arpa
```

chart 自带一个可选的 PostgreSQL 子 chart（默认关闭，且依赖 Bitnami 镜像）；这里明确关掉它，用上一步独立部署的数据库。`secret_key` 用于加密数据库中的敏感字段，必须长期稳定，丢了会导致已有 OIDC 客户端密钥无法解密。

**步骤 3 · 初始设置**

```bash
kubectl -n auth rollout status deploy/authentik-server --timeout=600s
kubectl -n auth get pod,ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: auth.home.arpa' http://192.168.2.210/
```

打开 `http://auth.home.arpa/if/flow/initial-setup/`，设置 `akadmin` 密码。然后在「Applications → Providers」创建一个 OIDC Provider：

| 字段 | 值 |
| --- | --- |
| Provider 类型 | OAuth2/OpenID Provider |
| Client type | Confidential |
| Redirect URI | 目标应用的回调地址，如 `https://grafana.home.arpa/login/generic_oauth` |
| Scopes | `openid profile email` |

创建 Application 并绑定 Provider，把 Client ID / Secret 填到目标应用。Grafana 的配置在 `grafana.ini` 的 `[auth.generic_oauth]` 段，Argo CD 在 `oidc.config`，Dify/Langfuse 也都有自己的 OIDC 配置项。接好后用「无痕窗口」验证：未登录会跳到 Authentik，登录后跳回应用。

**Forward Auth（可选）**：对于不支持 OIDC 的应用，部署 Authentik 的 Proxy Outpost，在 Traefik 上加 `forwardAuth` Middleware，把认证结果通过请求头传给后端。这一步会改变流量路径，先在测试 Ingress 上验证，再批量推广。

## 实验四：Cloudflared 隧道

**目标**：不开放路由器端口，把 `https://app.example.com` 发布到集群内的 Traefik，并用 Cloudflare Access 限制为指定邮箱。

**步骤 1 · 在 Cloudflare 创建隧道**

在 Zero Trust → Networks → Tunnels 创建 Tunnel，选择 `cloudflared`，复制 Token。添加 Public Hostname：

| 字段 | 值 |
| --- | --- |
| Subdomain | `app` |
| Domain | 你的域名 |
| Service | `http://traefik.kube-system.svc.cluster.local:80` |

**步骤 2 · 部署到集群**

把真实 Token 写进 Secret，不要提交到 Git：

```bash
kubectl create namespace tunnel
kubectl -n tunnel create secret generic cloudflared-token \
  --from-literal=TUNNEL_TOKEN='<你的 Tunnel Token>'
kubectl apply -f labs/homelab/network/cloudflared.yaml
```

```yaml
spec:
  replicas: 2
  template:
    spec:
      containers:
        - name: cloudflared
          image: cloudflare/cloudflared:2026.11.2
          args: ["tunnel", "--no-autoupdate", "run"]
          env:
            - name: TUNNEL_TOKEN
              valueFrom:
                secretKeyRef:
                  name: cloudflared-token
                  key: TUNNEL_TOKEN
```

**步骤 3 · 验收**

```bash
kubectl -n tunnel rollout status deploy/cloudflared --timeout=180s
kubectl -n tunnel logs deploy/cloudflared --tail=20
```

日志里出现 `Registered tunnel connection` 且有多条连接（2 副本各 4 条）即成功。访问 `https://app.example.com`，确认能到 Traefik。

**步骤 4 · 加访问策略**

在 Cloudflare Zero Trust → Access → Applications 里给这个域名加策略，只允许你的邮箱或 Google 账号。不要在隧道后面直接暴露 Vaultwarden 的 `/admin` 或 Authentik 的 `/if/admin`；这些路径应该只在内网或 VPN 内可达。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 切换 DNS 后全家断网 | AdGuard 上游不可用或 Pod 挂了 | 路由器 DNS 先改回公共 DNS，再查 AdGuard 日志 |
| AdGuard `dig` 超时 | MetalLB 未宣告 IP 或防火墙拦 53 | `kubectl -n dns get svc` 看 EXTERNAL-IP，检查节点防火墙 |
| Vaultwarden 页面空白 | 用 HTTP 访问，Web Crypto 不可用 | 配 HTTPS；私有 CA 要把根证书装进信任链 |
| Vaultwarden 注册关不掉 | 只改了 chart 值但没重启/环境变量错 | 进 `/admin` 检查设置，核对 `SIGNUPS_ALLOWED` |
| Authentik 登录循环 | `secret_key` 变了或回调地址不匹配 | 固定 secret_key，核对 Redirect URI |
| Authentik 初始化页 404 | 已经完成过初始化 | 直接访问 `/if/admin/`，或在数据库里重置 |
| cloudflared 反复重启 | Token 错误或出站 7844/UDP 被拦 | 看日志；换 `protocol: http2` 或放行出站 |
| 隧道通了但 502 | Public Hostname 指向的服务名/端口错 | 改成 Traefik 的 Service FQDN 与端口 |

## 备份与恢复顺序

1. **Authentik**：PostgreSQL dump + `secret_key`。恢复后所有 OIDC 客户端仍然有效。
2. **Vaultwarden**：`/data` 整个目录。恢复后检查文件所有者与权限。
3. **AdGuard**：`/opt/adguardhome` 下的配置与统计。丢了重新配置也可接受。
4. **Cloudflared**：无状态，重建后重新拿 Token 即可；隧道配置在 Cloudflare 侧。

## 清理

```bash
helm -n vault uninstall vaultwarden
helm -n auth uninstall authentik
kubectl delete -f labs/homelab/network/adguard.yaml
kubectl delete -f labs/homelab/network/cloudflared.yaml
kubectl delete namespace vault auth dns tunnel
```

删除 AdGuard 前先把路由器 DNS 改回公共 DNS，否则清理完会断网。

## 进阶挑战

1. 给 AdGuard 配 DNS-over-HTTPS 与客户端分组，让孩子的设备走家庭过滤策略。
2. 用 Authentik 的 Passkey 登录 `akadmin`，并强制所有管理员启用 MFA。
3. 把 Grafana 接到 Authentik OIDC，禁用本地密码登录。
4. 用 Cloudflared + Access 发布一个只允许公司邮箱访问的内部工具，验证未授权邮箱被拒。

## 小结

- DNS、密码库、身份中心是「钥匙类」基础设施，先保证回滚路径，再上线。
- Vaultwarden 必须 HTTPS；Authentik 的 `secret_key` 必须长期稳定。
- Cloudflared 解决「没有公网 IP」的问题，但不替代身份认证；Access 策略要单独配。
- 这些应用的备份优先级高于普通应用，恢复顺序是「数据库 → 配置 → 应用」。

## 延伸阅读

- [AdGuard Home 文档](https://adguard.com/kb/)
- [Vaultwarden Wiki](https://github.com/dani-garcia/vaultwarden/wiki)
- [Authentik 文档](https://docs.goauthentik.io/)
- [Cloudflare Tunnel 文档](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/)
- [MetalLB](/platform/metallb)
- [cert-manager](/platform/cert-manager)
