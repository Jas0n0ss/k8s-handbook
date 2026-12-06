---
level: "L3 · 平台"
difficulty: "进阶"
duration: "65 分钟"
prereq: "Pod 与 Service、Helm 基础"
---

# 日志与 ELK / Loki

> 容器日志默认写在节点磁盘上，Pod 一删就散。要把它变成可检索、可告警的数据，需要一条从采集、传输、存储到查询的链路。本章用 Loki 和 ECK 两套方案走同一条链路，最后给出选型依据。

## 你将学到

- 理解 stdout/CRI 日志文件、`kubectl logs` 与节点 DaemonSet 采集三者的关系。
- 画出 Loki 的 distributor、ingester、querier 读写路径，说明 MinIO 各 bucket 的作用。
- 按 MinIO → Loki → Alloy → Grafana 的顺序部署 Loki Stack，用 LogQL 查询日志。
- 用 ECK 部署 Elasticsearch、Kibana、Filebeat，获取密码并验证索引。

## 为什么需要它

指标告诉你“错误率涨了”，日志才告诉你“为什么”。但 Kubernetes 的日志有三个麻烦：容器是临时的，Pod 重建后旧日志随节点文件一起被清理；日志分散在每个节点，不可能逐台 SSH；业务希望按 namespace、Pod、容器、关键字组合检索，手工 `grep` 无法满足。

因此日志系统必须解决采集、传输与存储、检索三件事。Loki 用“只索引标签、不索引内容”换取低成本，ELK 用倒排索引换取强检索能力，两者没有绝对优劣，只有场景匹配。指标侧见 [Prometheus 监控](prometheus)，资源与弹性见 [调度、资源与弹性](scheduling)。

## 核心概念

### Kubernetes 的日志采集模型

容器运行时把 stdout/stderr 写成 CRI 日志文件，路径形如 `/var/log/pods/<namespace>_<pod>_<uid>/<container>/0.log`；`/var/log/containers/` 下还有带 Pod、命名空间、容器名的符号链接，方便采集器用通配符发现。`kubectl logs` 由 kubelet 读取这些文件，不经过 API Server 的日志存储，所以 Pod 删除后日志通常就没了。

生产做法是在每个节点跑一个 DaemonSet 采集器，用 hostPath 挂载 `/var/log/pods` 和 `/var/log/containers`，通过 Kubernetes SD 发现 Pod 元数据，给日志打上 namespace、pod、container、node 标签后发往后端。kubelet 默认按 `containerLogMaxSize=10Mi`、`containerLogMaxFiles=5` 轮转，采集器必须能处理文件被截断或重命名。

### Loki 的读写路径

写入路径：采集器（Alloy，早期是 Promtail）把日志推到 `loki-gateway`，gateway 转发给 **distributor**；distributor 校验租户和标签，按标签哈希分发给多个 **ingester**，并按 `replication_factor` 写副本；ingester 在内存里压成 chunk、写 WAL，达到阈值后 flush 到对象存储。读取路径：**querier** 从 ingester 取未 flush 的数据，从对象存储取历史 chunk，按时间范围合并、去重后返回。

Loki 只索引标签，不索引正文。`{namespace="default", pod="demoapp-xxx"}` 能快速定位 chunk，但 `|= "OutOfMemory"` 是在 chunk 内逐行扫描。这让存储成本远低于 ELK，代价是全文检索和大范围模糊查询更慢。

```mermaid
%% title: Loki 日志链路
flowchart TB
  al("Alloy<br/>DaemonSet"):::backend -->|"push"| gw("loki-gateway"):::security --> d("distributor"):::backend --> i("ingester"):::backend -->|"flush"| s3[("对象存储<br/>SeaweedFS S3")]:::database
  g("Grafana<br/>看板"):::frontend -->|"LogQL"| gw
  gw --> q("querier"):::backend
  q --> i
  q --> s3
```

> 图：采集器写入经 distributor 到 ingester，ingester flush 到对象存储；querier 同时读 ingester 和对象存储。

MinIO 里通常建三个 bucket：`chunks` 存压缩日志块，`ruler` 存告警规则，`admin` 存管理数据。Loki 访问 MinIO 必须开 `s3ForcePathStyle: true`，因为 MinIO 使用路径风格寻址；没有 TLS 时还要 `insecure: true`。Loki 有单体、简单可扩展和微服务三种模式，实验使用简单可扩展模式。

### 采集器与部署顺序

Promtail 已于 2026 年初结束支持，官方替代品是 Grafana Alloy，但两者的思路一致。Promtail 以 DaemonSet 运行，配置分三段：`clients` 指定网关和租户 ID，`scrape_configs` 用 `kubernetes_sd_configs` 发现 Pod，`pipeline_stages` 做 CRI 解析、JSON 解析和标签提取。`cri: {}` 去掉 CRI 日志头，`json` 把字段提成临时标签，`labels` 再把需要的字段固化成 Loki 标签。不要把请求 ID、用户 ID 这类高基数字段做成标签。

Alloy 用组件管道表达同样的事：`discovery.kubernetes` 发现 Pod，`discovery.relabel` 整理标签，`loki.source.kubernetes` 读日志，`loki.process` 解析，`loki.write` 写入（见实验中的 `alloy-values.yaml`）。

部署顺序由依赖决定：**对象存储与 bucket → Loki → 采集器 → Grafana**，每一步都为下一步提供依赖。

Loki 启动时就要连对象存储并校验 bucket，所以 MinIO 和 bucket 必须先就绪；采集器（Alloy，原书是 Promtail）启动时就要推日志，所以 Loki gateway 必须先可用；Grafana 只是查询方，放最后。仓库 `Loki-Stack/kubernetes/` 正是按这个顺序组织的。

### LogQL 与 ECK

LogQL 分两类：日志查询以 `{label="value"}` 开头，后接 `|=`、`|~`、`!=`、`!~` 过滤，再做 `json`、`logfmt`、`regexp`、`pattern` 解析；指标查询把日志流变成数值，用 `rate`、`count_over_time`、`bytes_over_time` 等函数，再配合 `sum by`、`topk` 聚合。

| 目的 | LogQL |
| --- | --- |
| 包含关键字 | `{namespace="default"} \|= "error"` |
| 正则匹配 | `{namespace="default"} \|~ "timeout\|refused"` |
| JSON 字段过滤 | `{namespace="default"} \| json \| status >= 500` |
| 每秒日志行数 | `sum by (namespace) (rate({namespace="default"}[5m]))` |

ECK 是 Elastic 官方 Operator，用 CRD 管理 Elasticsearch、Kibana、Beat、Agent、Logstash；Elasticsearch/Kibana 的 API 是 `v1`，Beat 是 `v1beta1`，在 v1.37 上都是当前版本。Elasticsearch 的 HTTP 入口是 `<name>-es-http`，自动生成的 `elastic` 密码在 `<name>-es-elastic-user` Secret 的 `elastic` 键；Kibana 入口是 `<name>-kb-http`。Filebeat 的 Beat CR 以 DaemonSet 运行，通过 autodiscover 读取容器日志，写入 data stream，索引名形如 `.ds-filebeat-8.14.0-YYYY.MM.DD-000001`。

仓库有两处版本不一致：`eck-operator/README.md` 写 Elasticsearch 8.11.3、20Gi、`nfs-csi`，YAML 却是 8.14.0、5Gi、`openebs-hostpath`；Filebeat 的 README 写 8.11.3，YAML 是 8.14.0。以 YAML 为准。

| 维度 | Loki | ELK |
| --- | --- | --- |
| 索引方式 | 只索引标签，正文压缩 | 倒排索引全文检索 |
| 存储成本 | 低 | 高 |
| 查询能力 | 标签定位 + 行过滤 | 强全文检索与聚合 |
| 运维复杂度 | 较低 | 较高，需管分片与 ILM |

## 动手实验

**环境**：3 个工作节点、每台至少 4 GB 内存，有默认 StorageClass；清单位于 [`labs/platform/logging/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/logging)。只想要一个轻量的日志方案，看 [Loki + Alloy 实战](./loki-alloy)（单体模式、文件系统存储）。

```bash
cd k8s-handbook/labs/platform/logging
```

```bash
helm repo add grafana https://grafana.github.io/helm-charts && helm repo add grafana-community https://grafana-community.github.io/helm-charts && helm repo add elastic https://helm.elastic.co && helm repo update
```

### 实验一：SimpleScalable 模式的 Loki

**目标**：按「对象存储 → Loki → 采集器 → Grafana」的依赖顺序部署，理解 Loki 读写分离与多租户。

**步骤 1 · 对象存储**

SimpleScalable 模式要求对象存储。原书用 MinIO，但 MinIO 社区版镜像已不再在 Docker Hub 发布，这里换成同样兼容 S3 的 SeaweedFS：

```yaml [seaweedfs-loki.yaml]
# Loki 的对象存储：单节点 SeaweedFS S3，自动创建 chunks / ruler / admin 三个桶
# MinIO 社区版镜像已停止在 Docker Hub 发布，这里与 Velero 章节一样使用 SeaweedFS
apiVersion: v1
kind: Namespace
metadata:
  name: loki
---
apiVersion: v1
kind: Secret
metadata:
  name: loki-s3
  namespace: loki
type: Opaque
stringData:
  AWS_ACCESS_KEY_ID: loki
  AWS_SECRET_ACCESS_KEY: ChangeMe-loki-secret
  s3.json: |
    {"identities":[{"name":"loki","credentials":[{"accessKey":"loki","secretKey":"ChangeMe-loki-secret"}],"actions":["Admin","Read","Write","List","Tagging"]}]}
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: seaweedfs-data
  namespace: loki
spec:
  accessModes: [ReadWriteOnce]
  resources:
    requests:
      storage: 10Gi
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: seaweedfs
  namespace: loki
spec:
  replicas: 1
  strategy: {type: Recreate}
  selector:
    matchLabels: {app: seaweedfs}
  template:
    metadata:
      labels: {app: seaweedfs}
    spec:
      containers:
        - name: seaweedfs
          image: chrislusf/seaweedfs:4.56
          args: [server, -dir=/data, -ip=127.0.0.1, -ip.bind=0.0.0.0, -master.volumeSizeLimitMB=1024, -volume.max=0, -s3, -s3.port=8333, -s3.config=/etc/seaweedfs/s3.json]
          ports: [{name: s3, containerPort: 8333}]
          readinessProbe:
            tcpSocket: {port: s3}
            initialDelaySeconds: 10
          volumeMounts:
            - {name: data, mountPath: /data}
            - {name: s3-config, mountPath: /etc/seaweedfs, readOnly: true}
      volumes:
        - name: data
          persistentVolumeClaim: {claimName: seaweedfs-data}
        - name: s3-config
          secret:
            secretName: loki-s3
            items: [{key: s3.json, path: s3.json}]
---
apiVersion: v1
kind: Service
metadata:
  name: seaweedfs
  namespace: loki
spec:
  selector: {app: seaweedfs}
  ports: [{name: s3, port: 8333, targetPort: s3}]
---
apiVersion: batch/v1
kind: Job
metadata:
  name: create-loki-buckets
  namespace: loki
spec:
  backoffLimit: 10
  template:
    spec:
      restartPolicy: OnFailure
      containers:
        - name: aws-cli
          image: amazon/aws-cli:2.43.0
          envFrom: [{secretRef: {name: loki-s3}}]
          env:
            - {name: AWS_DEFAULT_REGION, value: us-east-1}
            - {name: AWS_REQUEST_CHECKSUM_CALCULATION, value: when_required}
          command:
            - sh
            - -c
            - |
              E=http://seaweedfs.loki.svc.cluster.local:8333
              for b in chunks ruler admin; do
                aws --endpoint-url $E s3api head-bucket --bucket $b 2>/dev/null || aws --endpoint-url $E s3 mb s3://$b
              done
              aws --endpoint-url $E s3 ls
```

```bash
kubectl apply -f seaweedfs-loki.yaml
```

```bash
kubectl -n loki wait --for=condition=complete job/create-loki-buckets --timeout=180s && kubectl -n loki logs job/create-loki-buckets | tail -3
```

```text
2026-12-01 10:00:00 admin
2026-12-01 10:00:00 chunks
2026-12-01 10:00:00 ruler
```

三个桶分别存放日志块（chunks）、告警规则（ruler）和管理数据（admin）。

**步骤 2 · Loki**

```yaml [loki-values.yaml]
# Loki SimpleScalable 模式（读、写、后端三类组件分开部署），数据存到 SeaweedFS S3
# helm upgrade --install loki grafana/loki --version 7.7.0 -n loki -f loki-values.yaml
deploymentMode: SimpleScalable
loki:
  auth_enabled: true            # 多租户：请求必须带 X-Scope-OrgID
  commonConfig:
    replication_factor: 1
  storage:
    type: s3
    bucketNames: {chunks: chunks, ruler: ruler, admin: admin}
    s3:
      endpoint: seaweedfs.loki.svc.cluster.local:8333
      region: us-east-1
      accessKeyId: loki
      secretAccessKey: ChangeMe-loki-secret
      s3ForcePathStyle: true
      insecure: true
  schemaConfig:
    configs:
      - from: "2024-04-01"
        store: tsdb
        object_store: s3
        schema: v13
        index: {prefix: index_, period: 24h}
write: {replicas: 1}
read: {replicas: 1}
backend: {replicas: 1}
chunksCache: {enabled: false}
resultsCache: {enabled: false}
lokiCanary: {enabled: false}
test: {enabled: false}
```

```bash
helm upgrade --install loki grafana/loki --version 7.7.0 -n loki -f loki-values.yaml
```

```bash
kubectl -n loki get pods -l app.kubernetes.io/name=loki
```

```text
NAME             READY   STATUS    RESTARTS   AGE
loki-backend-0   2/2     Running   0          2m
loki-read-0      1/1     Running   0          2m
loki-write-0     1/1     Running   0          2m
```

三类组件对应 Loki 的读写路径：`write`（distributor + ingester）接收日志并写对象存储，`read`（querier）执行查询，`backend`（compactor、index gateway、ruler）做压缩、索引和告警。另有一个 `loki-gateway`（nginx）把请求按路径分发给它们。

**步骤 3 · 采集器 Alloy**

Promtail 已结束支持，用 Alloy 采集所有 Pod 的日志，并以租户 `tenant1` 写入：

```yaml [alloy-values.yaml]
# Grafana Alloy 采集所有 Pod 日志，以租户 tenant1 写入 Loki（Promtail 已结束支持）
# helm upgrade --install alloy grafana/alloy --version 1.16.0 -n loki -f alloy-values.yaml
controller:
  type: deployment
  replicas: 1
alloy:
  configMap:
    content: |
      discovery.kubernetes "pods" {
        role = "pod"
      }
      discovery.relabel "pods" {
        targets = discovery.kubernetes.pods.targets
        rule {
          source_labels = ["__meta_kubernetes_namespace"]
          target_label  = "namespace"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_name"]
          target_label  = "pod"
        }
        rule {
          source_labels = ["__meta_kubernetes_pod_container_name"]
          target_label  = "container"
        }
      }
      loki.source.kubernetes "pods" {
        targets    = discovery.relabel.pods.output
        forward_to = [loki.write.default.receiver]
      }
      loki.write "default" {
        endpoint {
          url       = "http://loki-gateway.loki.svc.cluster.local/loki/api/v1/push"
          tenant_id = "tenant1"
        }
      }
```

```bash
helm upgrade --install alloy grafana/alloy --version 1.16.0 -n loki -f alloy-values.yaml
```

制造一些日志：

```bash
kubectl create deploy logger --image=busybox:1.36 -- sh -c 'i=0; while true; do i=$((i+1)); echo "level=info msg=\"order created\" id=$i"; [ $((i % 5)) -eq 0 ] && echo "level=error msg=\"payment failed\" id=$i"; sleep 2; done'
```

**步骤 4 · 直接查询 Loki API**

```bash
kubectl -n loki port-forward svc/loki-gateway 3100:80 &
```

```bash
curl -s -G -H 'X-Scope-OrgID: tenant1' http://127.0.0.1:3100/loki/api/v1/query_range --data-urlencode 'query={namespace="default", container="logger"} |= "error"' --data-urlencode 'limit=3' | jq -r '.data.result[].values[][1]'
```

```text
level=error msg="payment failed" id=40
level=error msg="payment failed" id=35
level=error msg="payment failed" id=30
```

不带租户头会被拒绝，这就是多租户隔离：

```bash
curl -s -G http://127.0.0.1:3100/loki/api/v1/labels
```

```text
no org id
```

用 LogQL 把日志变成指标——每分钟的错误数：

```bash
curl -s -G -H 'X-Scope-OrgID: tenant1' http://127.0.0.1:3100/loki/api/v1/query --data-urlencode 'query=sum(count_over_time({container="logger"} |= "error" [1m]))' | jq -r '.data.result[0].value[1]'
```

```text
6
```

每 10 秒一条错误日志，1 分钟正好 6 条。确认数据确实写进了对象存储：

```bash
kubectl -n loki run s3ls --rm -it --restart=Never --image=amazon/aws-cli:2.43.0 --env=AWS_ACCESS_KEY_ID=loki --env=AWS_SECRET_ACCESS_KEY=ChangeMe-loki-secret --env=AWS_DEFAULT_REGION=us-east-1 -- --endpoint-url http://seaweedfs:8333 s3 ls s3://chunks --recursive | head -3
```

日志块会在 ingester 刷盘后出现（默认几分钟到 1 小时），刚部署时可能还是空的。

**步骤 5 · Grafana**

```yaml [grafana-values.yaml]
# 独立的 Grafana，预置 Loki 数据源（租户 tenant1）
adminUser: admin
adminPassword: ChangeMe-grafana
datasources:
  datasources.yaml:
    apiVersion: 1
    datasources:
      - name: loki
        type: loki
        url: http://loki-gateway.loki.svc.cluster.local
        jsonData:
          httpHeaderName1: X-Scope-OrgID
        secureJsonData:
          httpHeaderValue1: tenant1
```

```bash
helm upgrade --install grafana grafana-community/grafana --version 14.7.1 -n loki -f grafana-values.yaml
```

```bash
kubectl -n loki port-forward svc/grafana 3000:80
```

浏览器打开 `http://localhost:3000`，用 `admin / ChangeMe-grafana` 登录，进入 Explore，选择数据源 `loki`，输入 `{container="logger"} |= "error"`。

### 实验二：ECK 部署 Elasticsearch + Kibana + Filebeat

**目标**：用 Operator 方式部署 Elastic 栈，对比 Loki「只索引标签」与 Elasticsearch「全文索引」的区别。

**步骤 1 · 安装 ECK Operator**

```bash
helm install elastic-operator elastic/eck-operator --version 3.5.0 -n elastic-system --create-namespace
```

```bash
kubectl -n elastic-system get pods
```

```text
NAME                 READY   STATUS    RESTARTS   AGE
elastic-operator-0   1/1     Running   0          40s
```

**步骤 2 · 部署整套栈**

[`eck-stack.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/platform/logging/eck-stack.yaml) 取自 ECK 官方示例，包含 `Elasticsearch`（1 个节点）、`Kibana` 和以 DaemonSet 运行的 `Beat`（Filebeat，按 Pod 自动发现日志文件）：

```bash
kubectl create namespace eck && kubectl apply -n eck -f eck-stack.yaml
```

```bash
kubectl -n eck get elasticsearch,kibana,beat
```

```text
NAME                                                       HEALTH   NODES   VERSION   PHASE   AGE
elasticsearch.elasticsearch.k8s.elastic.co/elasticsearch   green    1       9.4.3     Ready   4m

NAME                                     HEALTH   NODES   VERSION   AGE
kibana.kibana.k8s.elastic.co/kibana      green    1       9.4.3     4m

NAME                                 HEALTH   AVAILABLE   EXPECTED   TYPE       VERSION   AGE
beat.beat.k8s.elastic.co/filebeat    green    4           4          filebeat   9.4.3     4m
```

Operator 自动生成了证书和 `elastic` 用户的密码：

```bash
PASSWORD=$(kubectl -n eck get secret elasticsearch-es-elastic-user -o go-template='{{.data.elastic | base64decode}}')
```

```bash
kubectl -n eck port-forward svc/elasticsearch-es-http 9200 &
```

```bash
curl -sk -u "elastic:$PASSWORD" 'https://127.0.0.1:9200/_cat/indices/.ds-filebeat-*?v&h=index,docs.count,store.size'
```

```text
index                                        docs.count store.size
.ds-filebeat-9.4.3-2026.12.01-000001              48213     21.3mb
```

全文检索 logger 的错误日志：

```bash
curl -sk -u "elastic:$PASSWORD" 'https://127.0.0.1:9200/filebeat-*/_search?size=1&q=message:payment' | jq -r '.hits.total.value, .hits.hits[0]._source.message'
```

```text
412
level=error msg="payment failed" id=410
```

Kibana：

```bash
kubectl -n eck port-forward svc/kibana-kb-http 5601
```

浏览器打开 `https://localhost:5601`（自签名证书），用 `elastic` 和上面的密码登录，在 Discover 中查看 `filebeat-*`。

注意对比两套系统的存储量：同样的日志，Elasticsearch 为全文建了索引，体积明显更大，但可以任意字段检索；Loki 只索引标签，存储小、写入快，查询时再扫描内容。

### 清理

```bash
kill %1 %2 2>/dev/null; kubectl delete deploy logger
```

```bash
kubectl delete namespace eck && helm uninstall elastic-operator -n elastic-system && kubectl delete namespace elastic-system
```

```bash
helm uninstall grafana alloy loki -n loki && kubectl delete namespace loki
```

### 验证清单

- [ ] MinIO Tenant 就绪，`chunks`、`ruler`、`admin` 三个 bucket 存在。
- [ ] Loki 的 read/write/backend Pod 均 Running，gateway Service 可访问。
- [ ] Alloy Pod Ready，`kubectl -n loki logs deploy/alloy` 中没有 push 报错。
- [ ] 带 `X-Scope-OrgID: tenant1` 的 LogQL 查询能返回日志行。
- [ ] ECK 的 Elasticsearch 为 green，`myes-es-elastic-user` 能解出密码。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| Alloy 日志里出现 `401 no org id` | 请求没带租户头 | `loki.write` 的 `endpoint` 加 `tenant_id`，Grafana 数据源加 `X-Scope-OrgID` |
| Loki 报 `x509: certificate signed by unknown authority` | MinIO 开了 TLS，Loki 却按 HTTP 连 | 关闭 `requestAutoCert`，或给 Loki 配正确 CA |
| Loki 报 `NoSuchBucket` | bucket 没创建，或 endpoint 少了端口 | 先建 chunks/ruler/admin，endpoint 写 `:9000` |
| Alloy 报 `pods/log` forbidden | `loki.source.kubernetes` 通过 API 读日志，缺 RBAC | 保持 chart 的 `rbac.create: true`，或给 ServiceAccount 补 `pods/log` 的 get 权限 |
| Elasticsearch Pod Pending | StorageClass 不存在或容量不足 | `kubectl describe pvc` 看事件，换可用 StorageClass |
| Filebeat 没有生成索引 | `kibanaRef` 指向不存在的 Kibana，或 RBAC 不足 | 先部署 Kibana，确认 Beat Pod 日志无连接错误 |

## 进阶挑战

1. 给 Alloy 加一个 `loki.process`，用 `stage.json` 与 `stage.labels`，把 `level` 和 `status` 提成标签，比较查询性能与基数变化。
2. 用 Loki Ruler 配置“5 分钟内 error 超过 100 行”的告警，并接入 Alertmanager。

## 小结

- 容器日志落在节点文件里，`kubectl logs` 只是 kubelet 的读取接口，生产必须用 DaemonSet 采集。
- Loki 只索引标签，写入经 distributor/ingester，读取由 querier 合并 ingester 与对象存储的数据。
- MinIO 提供 S3 兼容后端，bucket 要在 Loki 启动前创建，endpoint 要带 `:9000` 并开启 path-style。
- Loki 胜在成本和运维简单，ELK 胜在全文检索和聚合，选型看查询模式而不是流行度。

## 延伸阅读

- [Kubernetes：日志架构](https://kubernetes.io/docs/concepts/cluster-administration/logging/)
- [Grafana Loki 文档](https://grafana.com/docs/loki/latest/)
- [Elastic Cloud on Kubernetes](https://www.elastic.co/guide/en/cloud-on-k8s/current/index.html)
- [原仓库 Loki-Stack 示例](https://github.com/iKubernetes/learning-k8s/tree/master/Loki-Stack)
- [原仓库 ECK 示例](https://github.com/iKubernetes/learning-k8s/tree/master/eck-operator)
