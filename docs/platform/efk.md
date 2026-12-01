---
level: "L3 · 平台"
difficulty: "进阶"
duration: "90 分钟"
prereq: "Helm 基础、PV/PVC 与日志采集模型"
---

# 集群日志系统：EFK 与 Fluent Bit

> `kubectl logs` 只能看当下，Pod 一删日志就散在节点磁盘里。要把全集群日志变成可检索、可聚合、可保留的数据，需要一条「采集 → 传输 → 存储 → 查询」的链路。本章用 Elasticsearch + Fluent Bit + Kibana 搭出这条链路，讲清每个 values 键在做什么，再与 Loki 做一次选型对照。

## 你将学到

- Kubernetes 日志从 CRI 文件到后端索引的完整路径，以及每一跳的边界。
- EFK 各组件的角色划分：Fluent Bit 采集、Elasticsearch 存储与检索、Kibana 查询。
- book-repo 中 elasticsearch、kibana、fluent-bit 三份 values 的关键键位与坑。
- 索引命名、Kibana 检索与 EFK/Loki 的选型依据。

## 为什么需要它

容器日志有三个绕不开的问题：Pod 是临时的，重建后旧日志随节点文件清理；日志分散在每个节点，不可能逐台 SSH；排障要按 namespace、Pod、关键字、状态码组合检索，`grep` 撑不住。指标能告诉你「错误率涨了」，只有日志能告诉你「哪个请求、什么堆栈」。EFK 是最经典的组合——Fluent Bit 采集、Elasticsearch 建倒排索引、Kibana 提供检索界面，代价是资源与运维成本都高于 Loki。

## 核心概念

### 日志采集模型

容器运行时把 stdout/stderr 写成 CRI 日志文件，路径形如 `/var/log/pods/<namespace>_<pod>_<uid>/<container>/0.log`；`/var/log/containers/` 下还有带 Pod、命名空间、容器名的符号链接，采集器用通配符就能发现全部容器。`kubectl logs` 由 kubelet 直接读这些文件，不经过 API Server 存储，所以 Pod 删除后日志通常就没了。

生产做法是在每个节点跑一个 DaemonSet：用 hostPath 挂载 `/var/log/containers` 与 `/var/log/pods`，通过 API 补充 Pod 元数据，给每行打上 namespace、pod、container、node 标签后发往后端。kubelet 默认按 `containerLogMaxSize=10Mi`、`containerLogMaxFiles=5` 轮转，采集器必须能处理文件被截断或重命名。

### EFK 架构

三段职责：采集端是 Fluent Bit DaemonSet，负责 tail、解析、补元数据、输出；存储端是 Elasticsearch，按角色分为 master、coordinating、data、ingest；查询端是 Kibana，连 coordinating 节点的 9200 端口。

```mermaid
%% title: EFK 日志链路
flowchart LR
  subgraph L_node["每个节点"]
    p("<b>Pod stdout/<br/>stderr</b>"):::frontend
    f("<b>/var/log/<br/>containers</b>"):::external
    j("<b>journald</b><br/>kubelet"):::external
    fb("<b>Fluent Bit</b><br/>DaemonSet"):::backend
  end
  subgraph L_es["Elasticsearch"]
    co("<b>ES<br/>coordinating</b><br/>:9200"):::security
    da[("<b>ES data 节点</b>")]:::database
  end
  subgraph L_ui["查询"]
    kb("<b>Kibana</b><br/>:5601"):::frontend
  end
  p --> f
  f --> fb
  j --> fb
  fb -- "k8s-cluster-* / k8s-node-*" --> co
  co --> da
  kb -- "查询" --> co
```

> 图：Pod 日志与 kubelet 日志在节点侧汇入 Fluent Bit，coordinating 只做路由与聚合，数据落在 data 节点，Kibana 通过 9200 检索。

原书用 bitnami 的 `elasticsearch` Chart，release 名为 `es`，因此 Service 是 `es-elasticsearch-coordinating-only`（fullname 规则为 `<release>-<chart>`）。Fluent Bit 与 Kibana 都指向这个名字，换 release 名要同步改两处 values。下面的实验改用 ECK 部署（Bitnami 已停止提供免费公共镜像），对应的 Service 是 `elasticsearch-es-http`，道理相同：采集端和 Kibana 都要指向这个名字。

### values 里的关键配置

Elasticsearch 的 values 决定拓扑与容量，最该看懂的是这几项：

| 键 | 原书值 | 含义与判断 |
| --- | --- | --- |
| `master.replicas` | 2 | 准主节点。偶数不满足多数派，一台故障就选不出 master，生产用 3 |
| `coordinating.replicas` | 2 | 客户端入口，Service 端口 9200，不存数据 |
| `data.replicas` / `size` | 2 / 10Gi | 存分片与副本，`storageClass: longhorn` 动态供给 |
| `heapSize` | 512m / 128m / 2048m | JVM 堆，建议不超过容器 limit 的 50%，留出堆外内存 |
| `ingest.enabled` | false | 需要 ingest pipeline 时才开 |
| `metrics.enabled` | true | 用 Pod 注解暴露指标；有 Operator 时改开 `serviceMonitor` |

Kibana 的 values 只有三件事值得记：`persistence.storageClass: longhorn`、`ingress.hosts[0].name: kibana.home.arpa`，以及 `elasticsearch.hosts` 指向 `es-elasticsearch-coordinating-only.logging.svc.cluster.local.`、端口 9200。末尾那个点是绝对 FQDN 写法，能解析，但与其他清单风格不一致，排错时容易被误认为域名写错。

Fluent Bit 的 values 全部是「一段段配置文本」，拼进 ConfigMap 后成为 `fluent-bit.conf`：

```yaml [fluent-bit-values.yaml（节选）]
kind: DaemonSet
config:
  inputs: |
    [INPUT]
        Name tail
        Path /var/log/containers/*.log
        Parser cri
        Tag kube.*
        Mem_Buf_Limit 5MB
        Skip_Long_Lines On
  filters: |
    [FILTER]
        Name kubernetes
        Match kube.*
        Merge_Log On
        Keep_Log Off
        K8S-Logging.Exclude On
  outputs: |
    [OUTPUT]
        Name es
        Match kube.*
        Host es-elasticsearch-coordinating-only.logging.svc.cluster.local
        Logstash_Format On
        Logstash_Prefix k8s-cluster
        Replace_Dots On
```

几个键的实际作用：`Parser cri` 剥掉 CRI 头（`时间戳 stdout F`）并取到正确时间；原书用的是 `Parser docker`，在 containerd 集群上时间解析会失败，同目录的 `fluent-fluent-bit-with-parsers-values.yaml` 才是改好的版本。`Merge_Log On` 把容器输出的 JSON 展开成字段；`Mem_Buf_Limit 5MB` 与 `Skip_Long_Lines On` 用丢超长行换内存安全；`Logstash_Format On` + `Logstash_Prefix` 让索引按天滚成 `k8s-cluster-2026.11.08`；`Replace_Dots On` 把字段名里的点换成下划线，否则 ES 会把 `kubernetes.pod_name` 当成嵌套对象路径。

::: tip Type 在 ES 7 之后无效
原书 outputs 里写了 `Type flb_type`，那是 ES 6 的 mapping type。ES 7 起类型被移除，这个键不再生效，字段映射要交给 index template 或 component template 管理。
:::

### 索引与检索

日志按天分索引，Kibana 里建 `k8s-cluster-*` 的 index pattern 才能检索，时间字段选 `@timestamp`。分索引的好处是生命周期管理简单：ILM 按「热 → 温 → 删」滚动，删除即删整个索引，比在大索引里 delete by query 便宜。代价是索引数随天数线性增长，分片要提前规划：单分片 10–50GB 是常见区间，日增量小就该用 rollover 而不是一天一个索引。

```bash
kubectl -n logging port-forward svc/es-elasticsearch-coordinating-only 9200:9200
curl -s 'http://127.0.0.1:9200/_cat/indices/k8s-cluster-*?v&h=index,docs.count,store.size'
```

### EFK 与 Loki 的选型

| 维度 | EFK | Loki |
| --- | --- | --- |
| 索引方式 | 倒排索引，全文可查 | 只索引标签，正文压缩 |
| 存储成本 | 高，通常 3–10 倍 | 低 |
| 查询能力 | 全文检索、聚合、KQL/Lucene | LogQL 标签定位 + 行过滤 |
| 资源占用 | JVM 堆 + 分片，节点要求高 | 轻量，后端可用对象存储 |
| 运维复杂度 | 高，分片、副本、ILM 都要管 | 低 |

判断标准很简单：需要「任意字段全文搜索、聚合分析、给非运维人员用」选 EFK；需要「按 namespace/Pod 定位、低成本长期保留、与 Prometheus 共用 Grafana」选 Loki。两者也可以并存，热数据进 Loki，审计与合规数据进 EFK。

### 资源与生产注意事项

- **master 必须奇数**：2 个 master 是原书 values 的妥协，生产至少 3 个，且与 data 节点分离。
- **堆与 limit 配套**：`heapSize` 只是 JVM 堆，容器 limit 还要加上 Lucene 的堆外缓存；只设 requests 会拖垮节点。
- **磁盘水位**：默认 85% 触发只读、90% 开始迁分片、95% 写不进去，必须提前扩容或调 ILM。
- **采集端要有背压**：ES 不可用时内存缓冲会涨到 `Mem_Buf_Limit` 上限然后丢日志，生产应开 filesystem 缓冲并设 `storage.total_limit_size`。

## 动手实验

### 实验：ECK + Fluent Bit 搭建 EFK

**目标**：Elasticsearch 存储与检索、Fluent Bit 以 DaemonSet 采集每个节点的容器日志、Kibana 展示，验证 JSON 日志被展开成字段。

**环境**：1.30+ 集群，有默认 StorageClass，至少一个节点有 3 GB 以上空闲内存；清单位于 [`labs/platform/efk/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/platform/efk)。

::: warning 与原书方案的差异
原书使用 Bitnami 的 Elasticsearch / Kibana chart 和本地的 Fluent Bit 1.5 chart 包。Bitnami 已于 2025 年停止免费提供公共镜像，旧 chart 拉不到镜像；这里改用官方的 ECK Operator 部署 Elasticsearch 与 Kibana，用 Fluent Bit 官方 chart 采集。
:::

```bash
cd k8s-handbook/labs/platform/efk
```

**步骤 1 · 安装 ECK Operator 与 Fluent Bit 仓库**

```bash
helm repo add elastic https://helm.elastic.co && helm repo add fluent https://fluent.github.io/helm-charts && helm repo update
```

```bash
helm upgrade --install elastic-operator elastic/eck-operator -n elastic-system --create-namespace
```

```bash
kubectl create namespace logging
```

**步骤 2 · 部署 Elasticsearch 与 Kibana**

```yaml [es-kibana.yaml]
# 由 ECK Operator 管理的 Elasticsearch（1 节点）与 Kibana
# 前置：helm install elastic-operator elastic/eck-operator -n elastic-system --create-namespace
apiVersion: elasticsearch.k8s.elastic.co/v1
kind: Elasticsearch
metadata:
  name: elasticsearch
  namespace: logging
spec:
  version: 9.4.3
  nodeSets:
    - name: default
      count: 1                       # 实验环境 1 个节点；生产至少 3 个
      config:
        node.store.allow_mmap: false # 不要求节点调大 vm.max_map_count
      podTemplate:
        spec:
          containers:
            - name: elasticsearch
              resources:
                requests: {cpu: 500m, memory: 2Gi}
                limits: {memory: 2Gi}
      volumeClaimTemplates:
        - metadata:
            name: elasticsearch-data
          spec:
            accessModes: [ReadWriteOnce]
            resources:
              requests:
                storage: 10Gi
---
apiVersion: kibana.k8s.elastic.co/v1
kind: Kibana
metadata:
  name: kibana
  namespace: logging
spec:
  version: 9.4.3
  count: 1
  elasticsearchRef:
    name: elasticsearch
```

```bash
kubectl apply -f es-kibana.yaml
```

```bash
kubectl -n logging get elasticsearch,kibana -w
```

```text
NAME                                                       HEALTH    NODES   VERSION   PHASE             AGE
elasticsearch.elasticsearch.k8s.elastic.co/elasticsearch   unknown           9.4.3     ApplyingChanges   10s
elasticsearch.elasticsearch.k8s.elastic.co/elasticsearch   green     1       9.4.3     Ready             2m

NAME                                  HEALTH   NODES   VERSION   AGE
kibana.kibana.k8s.elastic.co/kibana   green    1       9.4.3     3m
```

ECK 自动完成了三件事：签发 TLS 证书、生成 `elastic` 用户密码（Secret `elasticsearch-es-elastic-user`）、创建 HTTP Service `elasticsearch-es-http`。验证集群健康：

```bash
PASSWORD=$(kubectl -n logging get secret elasticsearch-es-elastic-user -o go-template='{{.data.elastic | base64decode}}')
```

```bash
kubectl -n logging port-forward svc/elasticsearch-es-http 9200 &
```

```bash
curl -sk -u "elastic:$PASSWORD" 'https://127.0.0.1:9200/_cluster/health' | jq '{status, number_of_nodes, active_shards}'
```

```json
{
  "status": "green",
  "number_of_nodes": 1,
  "active_shards": 4
}
```

单节点时，副本分片无处分配，有副本的索引会让状态变成 `yellow`，这在实验环境中是正常的。

**步骤 3 · 部署 Fluent Bit**

```yaml [fluent-bit-values.yaml]
# Fluent Bit 官方 chart：沿用默认的 tail 输入（解析 CRI 格式）与 kubernetes 过滤器，
# 只把输出改为 ECK 管理的 Elasticsearch。
# helm upgrade --install fluent-bit fluent/fluent-bit -n logging -f fluent-bit-values.yaml
env:
  - name: ES_PASSWORD
    valueFrom:
      secretKeyRef:
        name: elasticsearch-es-elastic-user   # ECK 自动生成的 elastic 用户密码
        key: elastic
tolerations:
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
config:
  outputs: |
    [OUTPUT]
        Name               es
        Match              kube.*
        Host               elasticsearch-es-http.logging.svc
        Port               9200
        HTTP_User          elastic
        HTTP_Passwd        ${ES_PASSWORD}
        tls                On
        tls.verify         Off
        Logstash_Format    On
        Logstash_Prefix    k8s-cluster
        Suppress_Type_Name On
        Replace_Dots       On
        Retry_Limit        False
```

chart 默认的配置已经包含：`tail` 输入读取 `/var/log/containers/*.log` 并用 `cri` 解析器去掉容器运行时的日志前缀，`kubernetes` 过滤器补充 Pod 元数据并用 `Merge_Log On` 展开 JSON。这里只改输出：

| 输出参数 | 作用 |
| --- | --- |
| `HTTP_Passwd ${ES_PASSWORD}` | 从 ECK 生成的 Secret 注入的环境变量读取密码 |
| `tls.verify Off` | ECK 使用自签名 CA，实验中跳过校验；生产应挂载 CA 并开启校验 |
| `Logstash_Format` / `Logstash_Prefix` | 按天生成 `k8s-cluster-YYYY.MM.DD` 索引 |
| `Suppress_Type_Name On` | Elasticsearch 8 起移除了 type，必须开启 |

```bash
helm upgrade --install fluent-bit fluent/fluent-bit -n logging -f fluent-bit-values.yaml
```

```bash
kubectl -n logging get ds fluent-bit
```

```text
NAME         DESIRED   CURRENT   READY   UP-TO-DATE   AVAILABLE   NODE SELECTOR   AGE
fluent-bit   4         4         4       4            4           <none>          40s
```

4 个节点各一个，包括控制面（values 中加了容忍）。检查有没有写入错误：

```bash
kubectl -n logging logs ds/fluent-bit --tail=5
```

日志中没有 `[output:es:es.0] HTTP status=401` 或 `connection refused` 就说明连接正常。

**步骤 4 · 制造 JSON 日志并检索**

```bash
kubectl run loggen --image=busybox:1.36 --restart=Never -- sh -c 'for i in $(seq 1 50); do echo "{\"level\":\"info\",\"msg\":\"hello-efk\",\"i\":$i}"; sleep 1; done'
```

```bash
sleep 30 && curl -sk -u "elastic:$PASSWORD" 'https://127.0.0.1:9200/_cat/indices/k8s-cluster-*?v&h=index,docs.count'
```

```text
index                   docs.count
k8s-cluster-2026.12.01       18342
```

```bash
curl -sk -u "elastic:$PASSWORD" 'https://127.0.0.1:9200/k8s-cluster-*/_search?q=msg:hello-efk&size=1&sort=@timestamp:desc' | jq '.hits.hits[0]._source | {level, msg, i, pod: .kubernetes.pod_name, ns: .kubernetes.namespace_name}'
```

```json
{
  "level": "info",
  "msg": "hello-efk",
  "i": 50,
  "pod": "loggen",
  "ns": "default"
}
```

`level`、`msg`、`i` 成了独立字段，说明 `Merge_Log` 生效；`kubernetes.*` 字段来自 kubernetes 过滤器。只能查到一整行字符串时，检查过滤器的 `Merge_Log` 和输入的 `cri` 解析器。

**步骤 5 · Kibana**

```bash
kubectl -n logging port-forward svc/kibana-kb-http 5601
```

浏览器打开 `https://localhost:5601`（自签名证书），用 `elastic` 和上面的密码登录。在 Stack Management → Data Views 创建 `k8s-cluster-*`，时间字段选 `@timestamp`，然后在 Discover 中按 `kubernetes.pod_name : loggen` 过滤。

**步骤 6 · 清理**

```bash
kill %1 2>/dev/null; kubectl delete pod loggen --ignore-not-found
```

```bash
helm uninstall fluent-bit -n logging && kubectl delete -f es-kibana.yaml && kubectl delete namespace logging
```

```bash
helm uninstall elastic-operator -n elastic-system && kubectl delete namespace elastic-system
```

### 验证清单

- [ ] `es-elasticsearch-coordinating-only` 可访问，`_cluster/health` 返回 `green` 或预期的 `yellow`。
- [ ] Kibana 能打开，`k8s-cluster-*` index pattern 有文档数。
- [ ] Fluent Bit DaemonSet 的 DESIRED 等于节点数，Pod 全部 Ready。

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| Fluent Bit 报 `connection refused` | ES Service 名或端口写错，release 名不是 `es` | 用 `kubectl -n logging get svc` 对照 outputs 的 `Host` |
| 索引里没有日志 | `Parser docker` 用在 containerd 上，行解析失败 | 改 `Parser cri` 后 `helm upgrade` 重启 DaemonSet |
| 字段是一整行字符串 | 没开 `Merge_Log`，或 JSON 不是单行 | 开 `Merge_Log On`，多行日志用 multiline 解析 |
| 索引变成只读 | 磁盘使用率超过 85%/95% 水位 | 扩容 PVC，或用 `_cluster/settings` 清 `read_only_allow_delete` |
| Pod Pending，PVC 不绑定 | `storageClass` 不存在 | `kubectl get sc` 对照 values，改完 `helm upgrade` |

## 进阶挑战

1. 给 Fluent Bit 加 `[FILTER] Name grep` 丢弃 `kube-system` 的噪声，并加一个 `[OUTPUT] Name loki` 双写，比较两套后端的结果。
2. 用 ILM 把 `k8s-cluster-*` 的保留期设为 7 天，热节点 2 天、温节点 5 天，验证 rollover 与删除。
3. 把 ES 堆调到 2GiB 并配 limit 4GiB，压测 5000 行/秒，观察 GC 与写入延迟的变化。

## 小结

- 容器日志落在节点文件里，`kubectl logs` 只是 kubelet 的读取接口，生产必须用 DaemonSet 采集。
- EFK 的分工是「Fluent Bit 采集、ES 存储检索、Kibana 查询」，coordinating 是入口，data 存分片。
- values 里最关键的四个点：master 用奇数、heap 与 limit 配套、`Parser cri`、索引前缀与 index pattern 对齐。
- EFK 强在全文检索与聚合，Loki 强在成本与运维简单；按查询模式选，不按流行度选。

## 延伸阅读

- [Kubernetes：日志架构](https://kubernetes.io/docs/concepts/cluster-administration/logging/)
- [Fluent Bit 官方文档](https://docs.fluentbit.io/manual/)
- [原书第 16 章代码](https://github.com/iKubernetes/Kubernetes_Advanced_Practical_2rd/tree/main/chapter16)
- 相关章节：[日志与 ELK / Loki](logging)、[Prometheus 监控](prometheus)
