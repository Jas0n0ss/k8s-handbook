# SonarQube：代码质量门禁

CI 的 `sonarqube-scan` Task 依赖一个可达的 `SONAR_HOST_URL` 和一个分析 token。`bootstrap.sh sonar` 会安装社区版、改掉默认密码并生成 token。

## 安装

```bash
cd labs/delivery/fullstack
./scripts/bootstrap.sh sonar
```

等价的 Helm 命令：

```bash
helm repo add sonarqube https://SonarSource.github.io/helm-chart-sonarqube
helm upgrade --install sonarqube sonarqube/sonarqube --version 2026.5.1008 -n sonar --create-namespace \
  -f platform/sonar/values.yaml --wait --timeout 20m
bash platform/sonar/bootstrap.sh
```

`bootstrap.sh` 做三件事：

1. 等 `http://sonarqube.sonar.svc:9000` 就绪；
2. 把 `admin/admin` 改成 `SONAR_ADMIN_PASSWORD`（默认 `ChangeMe-Sonar-Admin`）；
3. 生成 `tekton-ci` token，写入 `tekton-pipelines/sonar-auth`。

CI Task 从 `sonar-auth` 读取 token，和 `ci-secrets` 分开，避免两处互相覆盖。

## 访问

```bash
echo "192.168.2.220 sonar.home.arpa" | sudo tee -a /etc/hosts
open http://sonar.home.arpa
```

## 关闭

没有资源跑 Sonar 时：

```bash
INSTALL_SONAR=false ./scripts/bootstrap.sh all
```

同时把 `ci/tekton/07-eventlistener.yaml` 里的 `sonar-project` 改成空字符串，Pipeline 会跳过 `sonar` Task。

## 说明

- 社区版内置 Java/Go/JS 分析器，不再额外装插件。
- 自带 PostgreSQL 子 chart，存储放 Longhorn；生产建议用托管 PostgreSQL。
- 质量门禁是 `sonar.qualitygate.wait=true`，门禁不通过会阻断流水线。
