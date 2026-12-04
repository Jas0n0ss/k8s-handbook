# SonarQube（可选）

CI 的 `sonarqube-scan` Task 只依赖一个可达的 `SONAR_HOST_URL` 和一个有分析权限的 token。可以用已有实例，也可以在本集群起一个：

```bash
helm repo add sonarqube https://SonarSource.github.io/helm-chart-sonarqube
helm upgrade --install sonarqube sonarqube/sonarqube -n sonar --create-namespace -f values.yaml
```

首次登录 `admin/admin`，改密码后在 **My Account → Security** 生成 token，写入 `ci-secrets` 的 `sonar-token`。

社区版自带 PostgreSQL 子 chart，存储放 Longhorn；生产建议用托管 PostgreSQL，并给分析节点单独的资源池。
