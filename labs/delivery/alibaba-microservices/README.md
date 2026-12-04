# Spring Cloud Alibaba 微服务 Demo

配套文章：https://k8s-handbook.pages.dev/delivery/alibaba-microservices

- `services/`：frontend、product、cart、checkout 四个 Spring Boot 服务与共享 `demo-api`
- `nacos/`：从官方 Release 包本地构建 Nacos 镜像
- `k8s/`：Kubernetes 清单，按编号顺序 apply
- `docker-compose.yml`：不装集群时先在本机验证

```bash
./build.sh
docker compose up -d
curl -s localhost:8080/ | head
```
