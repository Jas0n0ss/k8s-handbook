---
level: "L4 · 实战"
difficulty: "进阶"
duration: "60 分钟"
prereq: "Deployment、Service、Ingress、PVC"
---

# Jenkins 流水线

> Jenkins 的老问题不是「不会写 Pipeline」，而是「构建环境不可复现」：一台机器上装三个 JDK、Maven 版本互冲突、并发一高就互相踩。把它搬到 Kubernetes 上，controller 只负责调度，每个构建都用一个全新的 agent Pod，环境由镜像定义。

## 你将学到

- Jenkins on Kubernetes 的 controller / agent 架构，JNLP 协议与 Kubernetes plugin 的作用
- 仓库 `jenkins/deploy/` 里每个资源对象的职责，以及 RBAC 的过时写法怎么改
- 初始密码获取、插件安装、Kubernetes Cloud 与 Pod Template 的配置
- 用 `kubernetes` agent 跑 maven 构建，挂载 `pvc-maven-cache` 做依赖缓存
- 用 CoreDNS `rewrite` 让 `jenkins.home.arpa` 在集群内直接解析到 Service

## 为什么需要它

传统 Jenkins 是「宠物」：一台虚拟机、手工装插件、构建产物和缓存都堆在本地。它有三个绕不开的问题——**环境漂移**（构建机升级 JDK 之后老项目挂掉）、**并发瓶颈**（固定几个 executor，忙时排队闲时浪费）、**污染**（上一次构建的残留文件影响下一次）。Kubernetes 上的 Jenkins 把「构建环境」变成声明式的 Pod 模板：每次构建由插件创建一个 agent Pod，跑完就删；JDK、Maven、Docker 版本都写在镜像里；并发上限由集群资源而不是物理机决定。controller 自己仍然是有状态的（`jenkins_home` 要持久化），但它不再执行构建。

代价是复杂度转移到了「怎么让 controller 与 agent 互相找到对方」：agent 要能连上 controller 的 50000 端口，controller 要能通过 API Server 创建 Pod，而集群内的访问路径又和浏览器访问的域名不同。这三件事就是本章的实验重点。

## 核心概念

### controller 与 agent

```mermaid
%% title: Jenkins 在 Kubernetes 上动态创建 agent
flowchart LR
  subgraph L_entry["入口"]
    u("<b>浏览器</b>"):::external
    s("<b>Ingress</b><br/>jenkins.home.arpa"):::frontend
  end
  subgraph L_ctrl["Jenkins"]
    c("<b>controller Pod</b><br/>jenkins:lts-jdk21"):::backend
  end
  subgraph L_k8s["Kubernetes"]
    api("<b>kube-apiserver</b>"):::security
    a("<b>agent Pod</b><br/>jnlp + maven"):::cloud
  end
  u --> s
  s -- ":8080" --> c
  c -- "创建 Pod" --> api
  api --> a
  a -. "WebSocket / 50000 回连" .-> c
```

> 图：controller 不跑构建，它通过 API Server 创建 agent Pod，agent 用 JNLP 反向连回 controller。

agent 的方向很容易搞反：**是 agent 主动连 controller 的 50000 端口**，不是 controller 连 agent。所以 `jenkins-jnlp` 这个 Service 必须存在且端口对得上，agent Pod 里的 `jenkins/inbound-agent` 容器才知道往哪注册。JNLP 端口用固定值（50000）比用随机端口省事得多，仓库的 Deployment 里显式声明了它。

Kubernetes plugin 负责三件事：把 Pod Template 渲染成 Pod、等待 agent 注册上线、构建结束后清理 Pod。它用 controller 的 ServiceAccount 调 API Server，所以 RBAC 必须允许 `pods`、`pods/exec`、`pods/log` 等资源。

### deploy/ 里的资源

| 文件 | 对象 | 作用 |
| --- | --- | --- |
| `02-pvc-jenkins.yaml` | PVC 10Gi / `nfs-csi` / RWX | 持久化 `jenkins_home` |
| `03-rbac-jenkins.yaml` | SA + ClusterRole + Binding | 允许 controller 管理 Pod |
| `04-deploy-jenkins.yaml` | Deployment | controller，含 `fix-permissions` initContainer |
| `05-service-jenkins.yaml` | Service ×2 | `jenkins:8080`（Web）与 `jenkins-jnlp:50000` |
| `06-pvc-maven-cache.yaml` | PVC 10Gi / RWX | 多个 agent 共享的 `~/.m2` 缓存 |
| `07-ingress-jenkins.yaml` | Ingress | `cicd.home.arpa` 与 `jenkins.home.arpa` |

`deploy/` 里没有 ConfigMap——Jenkins 的配置全在 `jenkins_home` 里，这也是为什么 PVC 是唯一的数据落点。`04-deploy-jenkins.yaml` 里的 initContainer 值得单独说：NFS 卷的属主通常是 root，而官方镜像是 UID 1000，直接挂载会因权限不足启动失败。仓库用 `alpine` + `chown -R 1000:1000 /var/jenkins_home/` 解决，代价是 initContainer 需要 `privileged: true`；如果 NFS 服务端配了 `no_root_squash`，也可以改用 `securityContext.fsGroup: 1000` 省掉特权。

RBAC 有一处**过时写法**：`apiGroups: ["extensions", "apps"]`。`extensions/v1beta1` 的 Deployment 早在 Kubernetes 1.16 就被移除，v1.31 上这个组名毫无意义，应只保留 `apps`。更进一步，controller 只需要在 `jenkins` 命名空间里创建 Pod，把 `ClusterRole` 换成命名空间级 `Role` 更符合最小权限。

### 初始密码与插件

首次启动会走 setup wizard，初始密码写在 `jenkins_home/secrets/initialAdminPassword`：

```bash
kubectl -n jenkins exec deploy/jenkins -- cat /var/jenkins_home/secrets/initialAdminPassword
```

必装的插件是 **Kubernetes**（agent 调度）、**Pipeline**（声明式语法）、**Git**（拉代码）、**Configuration as Code**（把配置写成 YAML）。Maven 不需要装插件——构建在 `maven` 容器里跑，用的是镜像自带的 `mvn`，而不是 Jenkins 全局工具。

### Kubernetes Cloud 与 Pod Template

在「Manage Jenkins → Clouds → New cloud → Kubernetes」里填四项关键配置：Kubernetes URL 用 `https://kubernetes.default.svc`（controller 在集群内，走 Service 名）；Namespace 填 `jenkins`；Credentials 用 `jenkins-master` 这个 SA 的 token（Secret text 类型）；Jenkins URL 填 `http://jenkins.jenkins.svc.cluster.local:8080`——**这个是给 agent 回连用的，不能写 Ingress 域名**。

Pod Template 定义「一个构建环境长什么样」：一个 `jnlp` 容器负责注册，一个 `maven` 容器负责构建，需要 Docker 时再加一个 `dind` 容器。模板存成 `jenkins-slave`、`maven-3.8` 这样的名字，Pipeline 里用 `inheritFrom` 引用，就能在多个流水线间复用。

### 声明式 Pipeline 的 kubernetes agent

`agent { kubernetes { ... } }` 有三种写法：`inheritFrom 'maven-3.8'` 引用 UI 里配好的模板、内联 `yaml` 直接给 Pod 定义、或 `containerTemplate` 逐个声明容器。仓库 README 的三个示例都用 `inheritFrom`，适合模板已沉淀在 Jenkins 里的团队；模板还没定型时，内联 `yaml` 更直观。真正执行构建的是 `steps { container('maven') { sh '...' } }`——**只有 `container()` 里声明的步骤才会跑在那个容器里**，写在 `container` 之外的 `sh` 跑在默认的 `jnlp` 容器里，那里没有 mvn。

### 缓存与并发

`pvc-maven-cache` 挂到 `/root/.m2` 后，第一次构建下载的依赖会被后续所有 agent 复用，构建时间能从几分钟降到几十秒。注意 RWX 是必须的——多个 agent 可能同时挂载同一个 PVC。

Deployment 的 `JAVA_OPTS` 里那串 `NodeProvisioner` 参数是在调「扩容灵敏度」：`initialDelay=0` 让 Jenkins 立刻开始扩容，`MARGIN=50`、`MARGIN0=0.85` 决定队列里堆积多少任务时提前拉新 agent。默认值偏保守，突发并发时任务会在队列里干等。上限则靠 Pod Template 的 `instanceCap` 和集群资源共同约束。

### 安全与备份

三件事必须做：给 Jenkins 建管理员账号并关掉匿名读；RBAC 收到最小权限（`Role` 而非 `ClusterRole`，只给 `pods`、`pods/exec`、`pods/log`）；凭据走 Jenkins Credentials 或外部 Secret，不在 Pipeline 里明文写，配置用 JCasC 固化到 Git。`jenkins_home` 是 PVC，里面装着任务定义、插件和凭据加密密钥，备份它等价于备份整个 Jenkins——用 PVC 快照或用 [Velero](../platform/backup) 做命名空间级备份。

## 动手实验

### 实验：用 Helm 部署 Jenkins，跑一次 Kubernetes agent 上的 Maven 构建

**目标**：用官方 chart 部署 Jenkins，取得管理员密码，运行一个在临时 Pod 中构建、测试、归档的 Pipeline，最后解决集群内访问 Jenkins 域名的问题。

**环境**：1.30+ 集群，有默认 StorageClass 和 [Traefik](../platform/loadbalancer)（入口 IP `192.168.2.210`）；节点能访问 GitHub 和 Maven 中央仓库。清单位于 [`labs/delivery/jenkins/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/jenkins)。

```bash
cd k8s-handbook/labs/delivery/jenkins
```

```bash
echo "192.168.2.210 jenkins.home.arpa" | sudo tee -a /etc/hosts
```

**步骤 1 · 用 Helm 部署 Jenkins**

```yaml [jenkins-values.yaml]
# Jenkins 官方 Helm chart（jenkins/jenkins 5.x）
# helm upgrade --install jenkins jenkins/jenkins -n jenkins --create-namespace -f jenkins-values.yaml
controller:
  # 管理员密码由 chart 随机生成，存放在 Secret jenkins 的 jenkins-admin-password 键中
  ingress:
    enabled: true
    ingressClassName: traefik
    hostName: jenkins.home.arpa
  # Jenkins 的 URL，agent 回连与邮件链接都依赖它
  jenkinsUrl: http://jenkins.home.arpa
  resources:
    requests: {cpu: 500m, memory: 1Gi}
    limits: {memory: 3Gi}
persistence:
  enabled: true
  size: 8Gi          # 使用默认 StorageClass
# chart 默认已通过 JCasC 配置好名为 kubernetes 的 Cloud 与默认 agent 模板
agent:
  enabled: true
```

```bash
helm repo add jenkins https://charts.jenkins.io && helm repo update
```

```bash
helm upgrade --install jenkins jenkins/jenkins -n jenkins --create-namespace -f jenkins-values.yaml
```

首次启动要下载插件，约 3～5 分钟：

```bash
kubectl -n jenkins rollout status sts/jenkins --timeout=600s
```

```bash
kubectl -n jenkins get pod,pvc,svc,ingress
```

```text
NAME            READY   STATUS    RESTARTS   AGE
pod/jenkins-0   2/2     Running   0          4m

NAME                                    STATUS   VOLUME          CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/jenkins           Bound    pvc-1a2b3c4d-   8Gi        RWO            local-path

NAME                    TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)     AGE
service/jenkins         ClusterIP   10.96.150.11   <none>        8080/TCP    4m
service/jenkins-agent   ClusterIP   10.96.150.12   <none>        50000/TCP   4m

NAME                                CLASS     HOSTS               ADDRESS         PORTS   AGE
ingress.networking.k8s.io/jenkins   traefik   jenkins.home.arpa   192.168.2.210   80      4m
```

几个关键点：Jenkins 以 StatefulSet 运行，数据目录 `/var/jenkins_home` 在 PVC 上；`jenkins-agent` 的 50000 端口供 agent 回连；Pod 里的第二个容器 `config-reload` 监听 JCasC 配置变化并热加载。

**步骤 2 · 取管理员密码并登录**

```bash
kubectl -n jenkins get secret jenkins -o jsonpath='{.data.jenkins-admin-password}' | base64 -d; echo
```

浏览器打开 `http://jenkins.home.arpa`，用 `admin` 和上面的密码登录。chart 已经装好 `kubernetes`、`workflow-aggregator`、`git`、`configuration-as-code` 等插件，跳过了安装向导。

在「Manage Jenkins → Clouds」中可以看到一个名为 `kubernetes` 的 Cloud，它是 chart 通过 JCasC 自动配置的：

| 配置项 | 值 | 含义 |
| --- | --- | --- |
| Kubernetes URL | （空） | 使用 Pod 内的 ServiceAccount 访问本集群 |
| Namespace | `jenkins` | agent Pod 创建在这个命名空间 |
| Jenkins URL | `http://jenkins.jenkins.svc.cluster.local:8080` | agent 回连 controller 的地址，必须是集群内可达的 |
| Jenkins tunnel | `jenkins-agent.jenkins.svc.cluster.local:50000` | agent 的 JNLP 通道 |

ServiceAccount `jenkins` 已绑定可以创建、删除 Pod 的 Role：

```bash
kubectl auth can-i create pods -n jenkins --as=system:serviceaccount:jenkins:jenkins
```

```text
yes
```

**步骤 3 · 运行 Pipeline**

```groovy [Jenkinsfile]
// 在 Kubernetes 上为每次构建临时创建一个 Pod：jnlp 容器负责与 Jenkins 通信，maven 容器负责构建
pipeline {
  agent {
    kubernetes {
      yaml '''
apiVersion: v1
kind: Pod
spec:
  containers:
    - name: maven
      image: maven:3.9-eclipse-temurin-17
      command: ["sleep"]
      args: ["infinity"]
      resources:
        requests: {cpu: 500m, memory: 1Gi}
'''
      defaultContainer 'maven'
    }
  }
  stages {
    stage('Checkout') {
      steps {
        git url: 'https://github.com/jenkins-docs/simple-java-maven-app.git', branch: 'master'
      }
    }
    stage('Build') {
      steps {
        sh 'mvn -B -DskipTests clean package'
      }
    }
    stage('Test') {
      steps {
        sh 'mvn -B test'
      }
      post {
        always {
          junit 'target/surefire-reports/*.xml'
        }
      }
    }
    stage('Archive') {
      steps {
        archiveArtifacts artifacts: 'target/*.jar', fingerprint: true
      }
    }
  }
}
```

新建任务 → 选择「Pipeline」→ 名称 `maven-demo` → 在 Pipeline 脚本框中粘贴上面的内容 → 保存 → 「Build Now」。

构建期间观察 agent Pod：

```bash
kubectl -n jenkins get pods -w
```

```text
NAME                        READY   STATUS              RESTARTS   AGE
jenkins-0                   2/2     Running             0          10m
maven-demo-1-x2k8p-7d9c8    0/2     Pending             0          0s
maven-demo-1-x2k8p-7d9c8    0/2     ContainerCreating   0          1s
maven-demo-1-x2k8p-7d9c8    2/2     Running             0          20s
maven-demo-1-x2k8p-7d9c8    2/2     Terminating         0          95s
```

Pod 里有两个容器：Jenkinsfile 中声明的 `maven`，以及插件自动加入的 `jnlp`（负责与 controller 通信）。构建完成后 Pod 被删除，下次构建又是一个全新的环境。

控制台输出的结尾：

```text
[Pipeline] sh
+ mvn -B test
[INFO] Tests run: 1, Failures: 0, Errors: 0, Skipped: 0
[INFO] BUILD SUCCESS
[Pipeline] junit
Recording test results
[Pipeline] archiveArtifacts
Archiving artifacts
Finished: SUCCESS
```

任务页面上会出现测试结果趋势图和可下载的 `my-app-1.0-SNAPSHOT.jar`。

::: tip Maven 依赖缓存
每次构建都是新 Pod，Maven 会重新下载全部依赖。生产中给 maven 容器挂一个 PVC 到 `/root/.m2`（多个并发构建时用 RWX 存储），或者在集群内部署 Nexus 作为代理仓库。
:::

**步骤 4 · 集群内访问 Jenkins 域名**

浏览器能访问 `jenkins.home.arpa`，不代表集群内能访问：这个名字只写在你笔记本的 hosts 里。Webhook 回调、其他 Pod 调用 Jenkins API 时会解析失败：

```bash
kubectl -n jenkins run t --rm -it --image=curlimages/curl:8.10.1 --restart=Never -- curl -s -o /dev/null -w '%{http_code}\n' --max-time 5 http://jenkins.home.arpa/login
```

```text
000
```

用 CoreDNS 的 `rewrite` 插件把这个域名在集群内改写成 Service 名：

```text [coredns-rewrite.txt]
# 放进 CoreDNS ConfigMap 的 Corefile「.:53 { }」块内（kubectl -n kube-system edit cm coredns）
# 让集群内访问 *.home.arpa 的 Jenkins 域名时直接解析到 Service，而不是绕到外部入口
rewrite stop {
    name regex (jenkins.*)\.home\.arpa {1}.jenkins.svc.cluster.local
    answer name (jenkins.*)\.jenkins\.svc\.cluster\.local {1}.home.arpa
}
```

```bash
kubectl -n kube-system edit configmap coredns
```

把上面的 `rewrite stop { ... }` 块加到 `.:53 {` 之后的第一行，保存。CoreDNS 的 `reload` 插件会在 30 秒内自动加载，再测试：

```bash
kubectl -n jenkins run t --rm -it --image=curlimages/curl:8.10.1 --restart=Never -- curl -s -o /dev/null -w '%{http_code}\n' http://jenkins.home.arpa:8080/login
```

```text
200
```

注意端口是 8080：改写后连接的是 Service 本身，而不是 80 端口的 Traefik。`name regex` 改写查询名，`answer name` 把响应中的名字改回原域名，否则部分客户端会因为「问的和答的不是同一个名字」而丢弃响应。

**步骤 5 · 清理**

```bash
helm uninstall jenkins -n jenkins && kubectl delete namespace jenkins
```

PVC 会随命名空间删除，Jenkins 的任务和构建历史一起清除。CoreDNS 中的 rewrite 块也记得删掉。

### 验证清单

- [ ] `kubectl -n jenkins get pod` 中 `jenkins-0` 是 `2/2 Running`，PVC 是 `Bound`
- [ ] 跑 Pipeline 时能看到临时 agent Pod，结束后自动消失
- [ ] 集群内 `curl http://jenkins.home.arpa:8080/login` 返回 200

## 常见问题与排错

| 现象 | 可能原因 | 处理方式 |
| --- | --- | --- |
| controller `CrashLoopBackOff`，日志 `Permission denied` | NFS 卷属主是 root，镜像 UID 1000 写不了 | 确认 initContainer 生效；NFS 配 `no_root_squash`，或用 `securityContext.fsGroup: 1000` |
| `insufficient permissions` 创建 Pod 失败 | ServiceAccount 或 RBAC 缺失 | `kubectl auth can-i create pods -n jenkins --as=system:serviceaccount:jenkins:jenkins-master` |
| Pipeline 卡在 `Waiting for next available executor` | Cloud 未配置、Pod Template 名字不匹配 | 检查 `inheritFrom` 的名字与 UI 里模板名是否一致 |
| agent 注册超时，controller 日志 `Connection refused` | Jenkins URL 填了 Ingress 域名，或 50000 未暴露 | 改成 `http://jenkins.jenkins.svc.cluster.local:8080`；确认 `jenkins-jnlp` Service |
| Ingress 502 | `targetPort` 与容器端口不符，或 Jenkins 未就绪 | `kubectl -n jenkins get endpointslice` 看后端是否为空 |
| 集群内解析 `jenkins.home.arpa` 超时 | CoreDNS rewrite 未生效或没重启 | `kubectl -n kube-system rollout restart deploy/coredns`，用 `nslookup` 验证 |

## 进阶挑战

1. 把 Cloud、Pod Template、管理员账号写成 JCasC 的 `jenkins.yaml`，用 ConfigMap 挂进容器，实现「删了 controller 也能重建出一模一样的 Jenkins」。
2. 给 Pod Template 加一个 `dind` 容器（`docker:27-dind`），在 Pipeline 里 `container('docker')` 构建镜像并推到 Harbor。

## 小结

- controller 有状态、agent 无状态：`jenkins_home` 上 PVC，构建环境由 Pod 模板定义。
- agent 是**主动**连 controller 的 50000 端口，所以 Jenkins URL 必须写 Service 的集群内地址。
- `deploy/` 里 `extensions` 那个 apiGroup 是 1.16 之前的历史遗留，v1.31 上应删掉；RBAC 建议从 `ClusterRole` 收到 `Role`。

## 延伸阅读

- [Jenkins 官方文档](https://www.jenkins.io/doc/)
- [原仓库示例：jenkins](https://github.com/iKubernetes/learning-k8s/tree/master/jenkins)
- 相关章节：[Helm 与包管理](helm)、[备份与恢复：Velero](../platform/backup)
