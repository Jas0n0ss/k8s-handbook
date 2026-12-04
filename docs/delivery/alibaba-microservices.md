---
level: "L4 · 实战"
difficulty: "实战"
duration: "120 分钟"
prereq: "Docker、Deployment、Service、Nacos 基础概念"
---

# Spring Cloud Alibaba 微服务实战：Nacos + Dubbo

> 这一章照着 [alibabacloud-microservice-demo](https://github.com/aliyun/alibabacloud-microservice-demo) 的思路，做一套能在本地反复跑通的微服务：frontend、product、cart、checkout 四个服务，Nacos 做注册与配置，Dubbo 做 RPC，Kubernetes 做部署。所有业务镜像都从本仓库源码构建，Nacos 也从官方发行包本地构建，不依赖任何可能访问不到的业务镜像或 MySQL/Redis 镜像。

## 你将学到

- Nacos 服务注册、健康检查、配置热更新的原理，以及它在 Kubernetes 里怎么部署
- Dubbo 的 provider / consumer、接口代理、注册中心与序列化，为什么缺一个模块就报 `No provider`
- Spring Cloud LoadBalancer 的客户端负载均衡与 Kubernetes Service 的区别
- 从 Dockerfile 到镜像、再到 kind / Kubernetes 的完整交付步骤
- 扩容、故障演练、配置热更新和一套真实会遇到的排错清单

## 这套 demo 与原版有什么不同

原版 demo 用 `docker-compose.yml` 拉起 Nacos、MySQL、Redis 和几个 Spring Boot 服务，镜像大多直接来自 Docker Hub。对国内网络或离线环境，这些镜像不一定拉得到；MySQL/Redis 还会让实验多出一层依赖。

本章做了三处重写，保证「克隆下来就能构建」：

| 维度 | 原版 demo | 本章 |
| --- | --- | --- |
| Nacos | `nacos/nacos-server:latest` 官方镜像 | 下载官方 Release 包，用 `nacos/Dockerfile` 本地构建 |
| 数据存储 | MySQL 5.6 + Redis | 服务内存实现，去掉外部镜像；接口不变，生产可替换 |
| 服务 | frontend、cart、product | 增加 checkout，展示一次完整的下单编排 |
| 云服务 | EDAS / SAE / ARMS | 换成 Kubernetes + Actuator/Prometheus，本站已有对应章节 |

::: tip 为什么要自己写 Dockerfile
「官方镜像不可用」时，最稳的做法不是找替代镜像，而是把构建过程放进仓库：基础镜像只保留 `maven` 和 `eclipse-temurin`，业务代码、依赖、启动参数全部可见、可复现。后面换 JDK 版本或加启动参数，只改一个 Dockerfile。
:::

## 架构与调用链

```mermaid
%% title: Spring Cloud Alibaba 微服务调用关系
flowchart TB
  browser("浏览器"):::external --> fe("frontend<br/>:8080"):::frontend
  fe -->|"HTTP · 负载均衡"| product("product-service<br/>2 副本"):::backend
  fe -->|"Dubbo RPC"| cart("cart-service<br/>:20880"):::messagebus
  fe -->|"HTTP"| co("checkout-service<br/>:8083"):::security
  co -->|"HTTP"| product
  co -->|"Dubbo"| cart
  nacos[("Nacos 2.4.3<br/>注册 + 配置")]:::database
  fe -.注册 / 订阅.-> nacos
  product -.注册.-> nacos
  cart -.注册.-> nacos
  co -.注册.-> nacos
```

> 图：HTTP 调用走 Nacos 实例列表 + Spring Cloud LoadBalancer；Dubbo 调用走 Nacos 注册中心 + Dubbo 协议。两条路径都不经过 Kubernetes Service 的 ClusterIP。

```mermaid
%% title: 一次结算的调用链
sequenceDiagram
  autonumber
  participant B as 浏览器
  participant F as frontend
  participant N as Nacos
  participant C as cart-service
  participant K as checkout-service
  participant P as product-service
  B->>F: POST /checkout
  F->>N: 订阅 checkout-service
  F->>K: POST /api/checkout?user=demo
  K->>N: 订阅 cart-service / product-service
  K->>C: Dubbo items("demo")
  C-->>K: [{productId, quantity}]
  K->>P: GET /api/products/{id}
  P-->>K: 商品与价格
  K->>C: Dubbo clear("demo")
  K-->>F: 订单号 + 总价
  F-->>B: order.html
```

## 组件原理

### Nacos：注册中心与配置中心

**注册中心**解决「服务在哪里」。每个实例启动时把自己的 IP、端口、元数据写到 Nacos，并每 5 秒发一次心跳；Nacos 默认 15 秒收不到心跳就标记不健康，30 秒后删除临时实例。消费者订阅服务名，拿到实例列表后自己做负载均衡。这套模型是 AP 的：网络分区时优先保证「还能找到服务」，不追求强一致。

**配置中心**解决「配置在哪里」。Nacos 用 `dataId + group` 定位一份配置，客户端通过长轮询感知变更；Spring Cloud Alibaba 把变更推给 `@RefreshScope` 的 Bean，不需要重启。

本章里：

- `product-service`、`frontend`、`checkout-service` 用 `spring-cloud-starter-alibaba-nacos-discovery` 注册为 Spring Cloud 服务；
- `cart-service` 通过 `dubbo-registry-nacos` 注册为 Dubbo provider；
- `product-service` 从 `product-service.yaml` 读取 `demo.banner`，改配置后页面横幅立即变化。

生产环境 Nacos 至少 3 节点，并用外部 MySQL 替代内嵌 Derby；本章用单节点 standalone，数据放在容器临时目录，重启会丢配置，正好用来练习「配置在 Nacos 里，而不是在镜像里」。

### Dubbo：接口级 RPC

Dubbo 的核心是「像调用本地方法一样调用远程接口」：

1. consumer 拿到接口的代理对象；
2. 代理把方法名、参数序列化（默认 hessian2），通过 Netty 发到 provider；
3. provider 反序列化、调用实现、把结果原路返回；
4. 注册中心只负责提供地址，调用不经过注册中心。

本章的 `cart-service` 用 `@DubboService` 暴露 `CartService`，`frontend` 和 `checkout-service` 用 `@DubboReference` 注入。注意 Dubbo 3 默认是「应用级服务发现」，本章显式改成接口级，并关闭远程元数据中心：

```yaml
dubbo:
  application:
    register-mode: interface
    metadata-type: local
```

这样不需要额外部署 metadata center，Nacos 里直接能看到 `providers:com.example.demo.api.CartService::`，排错路径更短。

### Spring Cloud LoadBalancer：客户端负载均衡

`frontend` 调 `product-service` 时没有写死 Pod IP，而是用：

```java
@Bean
@LoadBalanced
RestClient.Builder loadBalancedRestClientBuilder() {
    return RestClient.builder();
}
```

请求 `http://product-service/api/products` 时，LoadBalancer 从 Nacos 拿到实例列表，按轮询选一个 Pod。它和 Kubernetes Service 的负载均衡是两套东西：Service 的 ClusterIP 由 kube-proxy 转发，而这里客户端直接拿到 Pod IP，不经过 Service。好处是少一跳、可以做灰度；代价是客户端要自己处理实例变化，Nacos 挂掉时只能靠本地缓存撑一段时间。

### Kubernetes 层

每个服务一个 Deployment + 一个 Service，统一带 `livenessProbe` / `readinessProbe` 指向 Actuator：

| 资源 | 作用 |
| --- | --- |
| Deployment | 保持副本数，滚动更新 |
| Service | 给调试、Ingress 和集群内 DNS 一个稳定入口 |
| readinessProbe | 没注册好 Nacos 之前不接流量 |
| Ingress | 用 Traefik 把 `shop.home.arpa` 指到 frontend |

Dubbo provider 注册的是 Pod IP:20880，不是 Service 的 ClusterIP；所以 `cart-service` 的 Service 主要给 HTTP 调试入口用。

把「原理 → 部署 → 实战」对应起来：

| 组件 | 原理 | 部署位置 | 对应实战 |
| --- | --- | --- | --- |
| Nacos | 注册、心跳、配置长轮询 | `k8s/01-nacos.yaml` | 实战二 |
| Dubbo | 接口代理、Netty、hessian2 | `k8s/03-cart.yaml` + frontend/checkout 环境变量 | 实战一、实战四 |
| Spring Cloud LoadBalancer | 客户端从 Nacos 选实例 | `k8s/02-product.yaml`（2 副本） | 实战三 |
| Kubernetes | Deployment、Service、探针、Ingress | `k8s/` 全量清单 | 部署 + 实战三 |

## 代码与镜像：全部本地构建

### 目录

```text
labs/delivery/alibaba-microservices/
├── build.sh                 # 构建 5 个镜像
├── docker-compose.yml       # 不装集群时先在本机验证
├── nacos/Dockerfile         # 从官方 Release 包构建 Nacos
├── services/
│   ├── Dockerfile           # 一个 Dockerfile 构建四个服务
│   ├── pom.xml              # 父 POM：Boot 3.2.9 + Spring Cloud 2023.0.3
│   ├── demo-api/            # 共享接口：Product、CartItem、CartService
│   ├── product-service/     # 8081，Nacos 注册 + 配置
│   ├── cart-service/        # 8082 + 20880，Dubbo provider
│   ├── checkout-service/    # 8083，下单编排
│   └── frontend/            # 8080，Thymeleaf 页面
└── k8s/                     # Namespace、Nacos、四个服务、Ingress、配置 Job
```

### 版本矩阵

| 组件 | 版本 | 说明 |
| --- | --- | --- |
| JDK | 17 | 业务服务；Nacos 用 JDK 8 镜像 |
| Spring Boot | 3.2.9 | `spring-boot-starter-parent` |
| Spring Cloud | 2023.0.3 | BOM |
| Spring Cloud Alibaba | 2023.0.3.2 | Nacos discovery / config |
| Dubbo | 3.3.0 | Boot 3 自动配置 + `dubbo-config-spring6` |
| Nacos | 2.4.3 | standalone；生产换集群 + MySQL |

::: warning 不要引入 Dubbo BOM
`dubbo-bom:3.3.0` 会把 Spring 管理到 5.3.39，和 Spring Boot 3.2.9 的 Spring 6.1 冲突，典型报错是 `RestClient` 找不到、启动时 `NoSuchMethodError`。本章不用 Dubbo BOM，而是在每个 Dubbo 依赖上显式写 `${dubbo.version}`。
:::

### Dockerfile 设计

`services/Dockerfile` 用多阶段构建，一个文件构建四个服务：

```dockerfile
ARG SERVICE
FROM maven:3.9-eclipse-temurin-17 AS build
ARG SERVICE
WORKDIR /workspace
COPY pom.xml .
COPY demo-api/pom.xml demo-api/
# ... 其余模块的 pom
COPY . .
RUN --mount=type=cache,target=/root/.m2 \
    mvn -q -B -DskipTests -pl "${SERVICE}" -am package \
 && cp "${SERVICE}"/target/*.jar /tmp/app.jar

FROM eclipse-temurin:17-jre
WORKDIR /app
COPY --from=build /tmp/app.jar /app/app.jar
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "-jar", "/app/app.jar"]
```

先复制 POM 再复制源码，依赖层可以复用；`--mount=type=cache` 让同一台机器上的多次构建共享 Maven 仓库。

Nacos 不在 Docker Hub 拉，而是：

```dockerfile
FROM eclipse-temurin:8-jre-jammy
ARG NACOS_VERSION=2.4.3
RUN apt-get update && apt-get install -y --no-install-recommends curl tar \
 && curl -fsSL -o /tmp/nacos.tar.gz \
      "https://github.com/alibaba/nacos/releases/download/${NACOS_VERSION}/nacos-server-${NACOS_VERSION}.tar.gz" \
 && tar -xzf /tmp/nacos.tar.gz -C /opt
ENTRYPOINT ["java", "-Xms512m", "-Xmx512m", "-Dnacos.standalone=true", \
            "-Dnacos.home=/opt/nacos", "-jar", "/opt/nacos/target/nacos-server.jar", \
            "--spring.config.additional-location=file:/opt/nacos/conf/"]
```

如果 GitHub 下载 Nacos 发行包不稳定，可以手动下载 `nacos-server-2.4.3.tar.gz` 放到 `nacos/`，把 Dockerfile 里的 `curl` 换成 `COPY` + `tar`，构建过程完全不依赖外网。

### 构建

```bash
cd labs/delivery/alibaba-microservices
./build.sh
```

首次构建要下载 Maven 依赖，通常 5–10 分钟；之后有缓存会快很多。预期最后看到：

```text
k8s-handbook/nacos            2.4.3    ...
k8s-handbook/product-service  1.0.0    ...
k8s-handbook/cart-service     1.0.0    ...
k8s-handbook/checkout-service 1.0.0    ...
k8s-handbook/frontend         1.0.0    ...
```

不想先装集群，也可以在本机验证：

```bash
docker-compose up -d --build
```

打开 `http://localhost:8080/`，后面的实战步骤同样适用；本文以 Kubernetes 部署为准。

### 为什么没有 MySQL 和 Redis

原版用 MySQL 存订单/商品、Redis 存购物车。本章把它们换成进程内 `ConcurrentHashMap`，目的有两个：减少必须拉取的镜像，聚焦 Nacos + Dubbo；让「服务重启数据就丢」这件事显式暴露出来，提醒你生产环境要换持久化。接口层没变，把 `CartServiceImpl` 换成 Redis 实现即可。

## 部署到 Kubernetes

### 准备集群

用 kind 最省事（已有集群可跳过）：

```bash
kind create cluster --name shop
```

至少 4C/8G。kind 节点和你的机器同架构，本地构建的 arm64 镜像可以直接加载。

### 导入镜像

```bash
kind load docker-image \
  k8s-handbook/nacos:2.4.3 \
  k8s-handbook/product-service:1.0.0 \
  k8s-handbook/cart-service:1.0.0 \
  k8s-handbook/checkout-service:1.0.0 \
  k8s-handbook/frontend:1.0.0 \
  --name shop
```

不是 kind 的集群，把镜像推到自己的仓库，并把 `k8s/*.yaml` 里的 `image` 改成仓库地址。

### 应用清单

```bash
kubectl apply -k k8s/
```

会创建：

| 文件 | 内容 |
| --- | --- |
| `00-namespace.yaml` | `shop` 命名空间 |
| `01-nacos.yaml` | Nacos Deployment + Service（8848 / 9848 / 9849） |
| `02-product.yaml` | 2 副本 product-service + Service |
| `03-cart.yaml` | cart-service + Dubbo 端口 20880 |
| `04-checkout.yaml` | checkout-service |
| `05-frontend.yaml` | frontend |
| `06-ingress.yaml` | Traefik Ingress `shop.home.arpa` |
| `07-nacos-config.yaml` | 发布 `product-service.yaml` 的 Job |

### 等待就绪

```bash
kubectl -n shop rollout status deploy/nacos --timeout=240s
kubectl -n shop rollout status deploy/product-service --timeout=180s
kubectl -n shop rollout status deploy/cart-service --timeout=180s
kubectl -n shop rollout status deploy/checkout-service --timeout=180s
kubectl -n shop rollout status deploy/frontend --timeout=180s
```

```bash
kubectl -n shop get pod,svc
```

预期 6 个 Pod（Nacos 1 个、product 2 个、其余各 1 个）全部 `Running`，`publish-product-config` Job 为 `Completed`。

### 访问

没有 Ingress Controller 时用端口转发：

```bash
kubectl -n shop port-forward svc/frontend 18080:8080
```

浏览器打开 `http://localhost:18080/`，或用 curl：

```bash
curl -s http://127.0.0.1:18080/ | grep -o '云原生帆布包\|Kubernetes 马克杯'
```

如果集群已经有 Traefik，把 `shop.home.arpa` 加进 `/etc/hosts` 指向入口 IP，直接访问 `http://shop.home.arpa/`。

## 实战一：浏览、加购、下单

**目标**：完整走一遍「商品 → 购物车 → 结算」，确认 HTTP 与 Dubbo 两条调用链都通。

```bash
curl -s -X POST -d 'productId=p-100&quantity=2' http://127.0.0.1:18080/cart/add -o /dev/null -w '%{http_code}\n'
```

预期 `302`（表单提交后重定向回首页）。再打开首页，购物车会出现：

```text
云原生帆布包   x2   ¥258.00
合计                ¥258.00
```

点「结算」或执行：

```bash
curl -s -X POST http://127.0.0.1:18080/checkout | grep -o '下单成功\|ORD-[a-z0-9]*\|¥[0-9.]*'
```

预期：

```text
下单成功
ORD-xxxxxxxx
¥258.00
```

这一步发生了什么：frontend 先通过 Nacos 找到 checkout-service（HTTP），checkout 通过 Dubbo 调 cart-service 取购物车，再通过 Nacos 找到 product-service 取价格，最后再通过 Dubbo 清空购物车。

## 实战二：看 Nacos 注册与配置

### 看实例列表

```bash
kubectl -n shop exec deploy/nacos -- \
  curl -s 'http://localhost:8848/nacos/v1/ns/instance/list?serviceName=product-service'
```

预期 `hosts` 里有 2 个 `10.244.x.x:8081`，`healthy: true`。再看 Dubbo：

```bash
kubectl -n shop exec deploy/nacos -- \
  curl -s 'http://localhost:8848/nacos/v1/ns/instance/list?serviceName=providers:com.example.demo.api.CartService::'
```

预期一个 `:20880` 的 provider。Nacos 控制台也可以看：

```bash
kubectl -n shop port-forward svc/nacos 18848:8848
```

打开 `http://localhost:18848/nacos`。实验环境默认没有开启鉴权；如果开启了，默认账号密码都是 `nacos/nacos`，生产环境第一件事就是改掉它。

### 配置热更新

Job 已经发布了 `product-service.yaml`。手动改一次：

```bash
kubectl -n shop exec deploy/nacos -- \
  curl -fsS -X POST 'http://localhost:8848/nacos/v1/cs/configs' \
    --data-urlencode 'dataId=product-service.yaml' \
    --data-urlencode 'group=DEFAULT_GROUP' \
    --data-urlencode 'content=demo:
  banner: K8s 热更新：Nacos 配置已推送'
```

几秒后刷新页面，标题会变成新横幅。原因：`BannerService` 标了 `@RefreshScope`，Nacos 配置变更后 Spring 重新创建这个 Bean，`@Value` 重新注入。

::: warning 不要把 @RefreshScope 加在 Controller 上
Spring 会为 `@RefreshScope` 生成代理，Controller 上的 `@RequestMapping` 可能因此失效，表现为所有路由 404。把需要刷新的字段放进独立的 Service/配置 Bean，Controller 只依赖它。
:::

## 实战三：扩容与负载均衡

```bash
kubectl -n shop scale deploy/product-service --replicas=4
kubectl -n shop rollout status deploy/product-service --timeout=120s
```

再看 Nacos：

```bash
kubectl -n shop exec deploy/nacos -- \
  curl -s 'http://localhost:8848/nacos/v1/ns/instance/list?serviceName=product-service' \
  | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["hosts"]))'
```

预期 `4`。再看 Kubernetes 的 EndpointSlice：

```bash
kubectl -n shop get endpointslice -l kubernetes.io/service-name=product-service
```

也是 4 个地址。此时 frontend 的每次商品请求会按轮询打到不同 Pod；把副本改回 2：

```bash
kubectl -n shop scale deploy/product-service --replicas=2
```

## 实战四：故障演练

把 cart-service 停掉：

```bash
kubectl -n shop scale deploy/cart-service --replicas=0
```

刷新首页，会看到：

```text
服务暂时不可用：No provider available from registry ... for service com.example.demo.api.CartService
```

这个错误来自 Dubbo：注册中心里已经没有 `:20880` 的 provider。恢复：

```bash
kubectl -n shop scale deploy/cart-service --replicas=1
kubectl -n shop rollout status deploy/cart-service --timeout=120s
```

等 10 秒左右再提交一次加购，应该恢复 `302`。Dubbo 会自动重连，不需要重启 frontend。

再做一个进阶演练：把 Nacos 停掉，观察已启动的服务还能用多久（提示：客户端有本地缓存，Dubbo 已有长连接，短时间仍可用；新实例注册会失败）。完成后恢复：

```bash
kubectl -n shop scale deploy/nacos --replicas=1
kubectl -n shop rollout status deploy/nacos --timeout=240s
```

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `No such extension ... Protocol by name dubbo` | 只引了 Dubbo 核心，没引协议模块 | 加 `dubbo-rpc-dubbo` |
| `No such extension ... Serialization by name hessian2` | 缺序列化模块 | 加 `dubbo-serialization-hessian2` |
| `Unsupported server type: netty` | 缺 Netty 传输模块 | 加 `dubbo-remoting-netty4` |
| `No provider available` | provider 没起、没注册，或 consumer 用了应用级发现但没有 metadata center | 先看 Nacos 实例；本章用 `register-mode: interface` + `metadata-type: local` |
| `RestClient` 编译失败 / 启动 `NoSuchMethodError` | Dubbo BOM 把 Spring 降到 5.3 | 去掉 `dubbo-bom`，用 Boot 3 自动配置 + `dubbo-config-spring6` |
| 所有路由 404 | `@RefreshScope` 加在 Controller 上 | 把可刷新字段移到 Service |
| Nacos 客户端连不上 / gRPC 报错 | 只暴露了 8848 | Service 和防火墙放行 9848、9849 |
| `ImagePullBackOff` | 镜像没加载进 kind | `kind load docker-image ...` |
| 页面 `Connection refused` | 用了普通 `RestClient`，没加 `@LoadBalanced` | 提供 `@LoadBalanced RestClient.Builder` |
| Nacos Pod 一直不 Ready | 启动慢或 9848 未通 | 看 `kubectl -n shop logs deploy/nacos`，readiness 探针给足 2 分钟 |
| 重复 apply 报 Job 不可变 | Job 的 `spec.template` 不能原地修改 | `kubectl -n shop delete job publish-product-config` 后重新 apply |

## 清理

```bash
kubectl delete -k k8s/
kind delete cluster --name shop
```

如果用本地 Docker Compose 验证过：

```bash
docker-compose down
```

## 小结

这套 demo 的重点不是「四个服务」，而是两条发现路径：

- HTTP 调用：Nacos 实例列表 + Spring Cloud LoadBalancer，客户端直接选 Pod；
- Dubbo 调用：Nacos 注册中心 + 接口代理 + Netty，调用不经过注册中心。

把 Nacos、Dubbo、Kubernetes 三层拆开看，任何一层出问题都有明确的证据：Nacos 看实例，Dubbo 看 provider，Kubernetes 看 Pod 和 EndpointSlice。排错时先确定是哪一层，再去看对应日志。

## 延伸阅读

- [Nacos 官方文档](https://nacos.io/docs/latest/)
- [Apache Dubbo 官方文档](https://dubbo.apache.org/)
- [Spring Cloud Alibaba](https://github.com/alibaba/spring-cloud-alibaba)
- [alibabacloud-microservice-demo](https://github.com/aliyun/alibabacloud-microservice-demo)
- 本站：[微服务商城实战](microservices)、[Helm 与包管理](helm)、[Kustomize](kustomize)

## 本文清单文件

所有文件位于 [`labs/delivery/alibaba-microservices/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/alibaba-microservices)：

| 文件 | 用途 |
| --- | --- |
| `build.sh` | 构建 5 个镜像 |
| `docker-compose.yml` | 本机验证 |
| `nacos/Dockerfile` | 本地构建 Nacos |
| `services/Dockerfile` | 多阶段构建四个服务 |
| `services/demo-api/` | 共享接口与 DTO |
| `services/product-service/` | 商品服务 |
| `services/cart-service/` | 购物车 Dubbo provider |
| `services/checkout-service/` | 下单编排 |
| `services/frontend/` | Thymeleaf 页面 |
| `k8s/` | Kubernetes 清单与配置 Job |

::: details 关键配置：product-service 的 Nacos 接入
```yaml
spring:
  application:
    name: product-service
  config:
    import: optional:nacos:product-service.yaml?group=DEFAULT_GROUP&refreshEnabled=true
  cloud:
    nacos:
      discovery:
        server-addr: ${NACOS_ADDR:127.0.0.1:8848}
      config:
        server-addr: ${NACOS_ADDR:127.0.0.1:8848}
```
:::

::: details 关键配置：frontend 的 Dubbo consumer
```yaml
dubbo:
  application:
    name: frontend
    register-mode: interface
    metadata-type: local
  registry:
    address: nacos://${NACOS_ADDR:127.0.0.1:8848}
  consumer:
    check: false
    timeout: 3000
    retries: 1
```
:::
