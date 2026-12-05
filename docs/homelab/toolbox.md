---
level: "L4 · 实战"
difficulty: "入门"
duration: "45 分钟"
prereq: "Ingress、PVC、Helm 基础"
---

# 工具箱：IT-Tools、Stirling-PDF 与 FreshRSS

> 这一类应用没有数据库、没有复杂依赖，装上就能用，最适合作为 Homelab 的第一批服务。它们也最能体现「自托管」的意义：敏感文件不上传第三方，阅读器不被算法推荐绑架。

| 应用 | 一句话 | 资源 | 数据 | 部署方式 |
| --- | --- | --- | --- | --- |
| IT-Tools | 开发者小工具合集：JWT、JSON/YAML、正则、Crontab | 32 MB | 无 | 原生 Deployment |
| Stirling-PDF | 本地 PDF 工具箱：合并、拆分、压缩、OCR、转 Word | 512 MB | 配置与上传临时文件 | 官方 Helm chart |
| FreshRSS | 高性能 RSS 阅读器 | 128 MB | SQLite + 订阅 | 社区 Helm chart |
| RSSHub | 把没有 RSS 的站点变成 RSS | 256 MB | 缓存 | 可选，配合 FreshRSS |

## 你将学到

- 用一份不到 80 行的原生清单部署一个无状态工具站
- 用官方 chart 部署 Stirling-PDF，并把配置目录持久化
- 用 FreshRSS 订阅 RSS，配合 RSSHub 订阅没有 feed 的站点
- 判断「无状态工具」与「需要持久化配置」的应用在升级时的差异

## 实验一：IT-Tools

**目标**：部署 IT-Tools，通过 `tools.home.arpa` 使用 JWT 解析、JSON 转换等工具；重启 Pod 不丢任何东西。

IT-Tools 是纯前端应用，没有数据库，也没有需要持久化的配置。直接 apply 原生清单即可：

```bash
kubectl apply -f labs/homelab/toolbox/it-tools.yaml
kubectl -n tools rollout status deploy/it-tools --timeout=120s
kubectl -n tools get pod,svc,ingress
```

```yaml [labs/homelab/toolbox/it-tools.yaml]
apiVersion: v1
kind: Namespace
metadata:
  name: tools
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: it-tools
  namespace: tools
spec:
  replicas: 1
  selector:
    matchLabels:
      app: it-tools
  template:
    metadata:
      labels:
        app: it-tools
    spec:
      containers:
        - name: it-tools
          image: corentinth/it-tools:2024.10.22-7ca5933
          ports:
            - containerPort: 80
          resources:
            requests:
              cpu: 10m
              memory: 32Mi
            limits:
              memory: 128Mi
---
apiVersion: v1
kind: Service
metadata:
  name: it-tools
  namespace: tools
spec:
  selector:
    app: it-tools
  ports:
    - port: 80
      targetPort: 80
---
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: it-tools
  namespace: tools
spec:
  ingressClassName: traefik
  rules:
    - host: tools.home.arpa
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: it-tools
                port:
                  number: 80
```

```bash
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: tools.home.arpa' http://192.168.2.210/
```

返回 `200` 即可。IT-Tools 的所有转换都在浏览器里完成，服务端只负责发送静态资源；所以它非常适合放到最外层，不用担心数据泄露。

## 实验二：Stirling-PDF

**目标**：部署 Stirling-PDF，上传一份 PDF 做压缩与拆分；配置目录持久化，升级后设置不丢。

```bash
helm repo add stirling https://docs.stirlingpdf.com/Stirling-PDF-chart/
helm repo update stirling
helm install stirling stirling/stirling-pdf-chart --version 4.0.0 \
  -n tools \
  -f labs/homelab/toolbox/stirling-pdf-values.yaml
```

```yaml [labs/homelab/toolbox/stirling-pdf-values.yaml]
ingress:
  enabled: true
  ingressClassName: traefik
  hosts:
    - name: pdf.home.arpa
      path: /
      tls: false
persistence:
  enabled: true
  size: 5Gi
envs:
  - name: SYSTEM_DEFAULTLOCALE
    value: zh-CN
resources:
  requests:
    cpu: 200m
    memory: 512Mi
  limits:
    memory: 2Gi
```

```bash
kubectl -n tools rollout status deploy/stirling-stirling-pdf-chart --timeout=300s
kubectl -n tools get pvc,ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: pdf.home.arpa' http://192.168.2.210/
```

打开 `http://pdf.home.arpa`，上传一份 PDF，依次做「压缩」和「拆分」。所有文件都在集群内处理，不经过第三方；但这也意味着大文件会占内存，给容器留够 1–2 GB 上限。

Stirling-PDF 的配置（`settings.yml`、密钥、备份）在 `/configs`，chart 的 `persistence` 会挂载这个目录。升级前先备份：

```bash
kubectl -n tools exec deploy/stirling-stirling-pdf-chart -- ls -l /configs
```

## 实验三：FreshRSS

**目标**：部署 FreshRSS，通过 `rss.home.arpa` 订阅几个站点；配置定时刷新，重启后订阅与已读状态不丢。

```bash
helm repo add christianhuth https://charts.christianhuth.de
helm repo update christianhuth
helm install freshrss christianhuth/freshrss --version 3.1.0 \
  -n tools \
  -f labs/homelab/toolbox/freshrss-values.yaml
```

```yaml [labs/homelab/toolbox/freshrss-values.yaml]
ingress:
  enabled: true
  className: traefik
  hosts:
    - host: rss.home.arpa
      paths:
        - path: /
          pathType: Prefix
freshrss:
  baseUrl: http://rss.home.arpa
  timezone: Asia/Shanghai
  cronjob:
    type: internal
    minutes: "*/30"
persistence:
  enabled: true
  data:
    size: 5Gi
```

```bash
kubectl -n tools rollout status deploy/freshrss --timeout=300s
kubectl -n tools get pvc,ingress
curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: rss.home.arpa' http://192.168.2.210/
```

首次打开会走安装向导，数据库选 SQLite 即可。添加订阅后，`cronjob.type: internal` 会在容器内每 30 分钟刷新一次；如果 Pod 经常重启，改用 `sidecar` 或外部 CronJob 更稳。

**配合 RSSHub**：很多站点没有 RSS。RSSHub 可以把微博、B 站、知乎等转成 feed，但路由经常因站点改版失效，建议单独部署、按需升级。它的 Helm chart 与镜像更新较快，安装前先看 [RSSHub 部署文档](https://docs.rsshub.app/deploy/)，不要直接套用旧教程里的 chart 仓库。不想维护就先用公共实例，但公共实例有速率限制与可用性风险。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| IT-Tools 404 | Ingress 路径或 Service 端口不对 | `kubectl -n tools get endpoints it-tools` |
| Stirling 上传大文件失败 | Ingress 请求体限制或内存不足 | 调大 body 限制与容器内存 |
| Stirling 升级后设置丢失 | 没开 persistence 或挂载点不是 `/configs` | 检查 PVC 与 `volumeMounts` |
| FreshRSS 刷新不执行 | CronJob 容器没权限或时区不对 | 看 Pod 日志，确认 `TZ` 与 `cronjob` 配置 |
| RSSHub 路由 503 | 目标站点反爬或路由失效 | 升级 RSSHub，或换用其他路由 |
| 页面能开但样式丢失 | Ingress 子路径与 `baseUrl` 不一致 | 让 `baseUrl` 与访问地址完全一致 |

## 清理

```bash
kubectl delete -f labs/homelab/toolbox/it-tools.yaml
helm -n tools uninstall stirling freshrss
kubectl delete namespace tools
```

## 进阶挑战

1. 给 Stirling-PDF 加登录保护：用 Traefik BasicAuth 或 Authentik Forward Auth。
2. 把 FreshRSS 的数据库换成 PostgreSQL，验证多副本与备份。
3. 用 n8n 每天读取 FreshRSS 的 starred 条目，生成一封摘要邮件。
4. 把 IT-Tools 做成离线 PWA，断网时仍可使用常用工具。

## 小结

- 无状态工具优先用原生清单，升级就是换镜像；有配置的应用一定要挂 PVC。
- 自托管 PDF 工具的价值是隐私，代价是要自己承担内存与文件清理。
- RSS 的关键不是阅读器，而是订阅源；RSSHub 能补足没有 feed 的站点，但需要维护。

## 延伸阅读

- [IT-Tools](https://github.com/CorentinTh/it-tools)
- [Stirling-PDF 文档](https://docs.stirlingpdf.com/)
- [FreshRSS 文档](https://freshrss.github.io/FreshRSS/)
- [RSSHub 文档](https://docs.rsshub.app/)
- [Traefik 中间件](/platform/traefik)
