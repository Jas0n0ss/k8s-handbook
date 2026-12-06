---
level: "L4 · 实战"
difficulty: "实战"
duration: "70 分钟"
prereq: "Tekton 基础、Dockerfile、Harbor、GitLab"
verified: false
---

# CI 流水线：测试、扫描、构建与制品晋级

> 一条可信的流水线只做一件事：把某个 commit 变成一个**可复现、可扫描、可追溯**的镜像，并把这个事实写回 Git。本章用 Tekton 把四个异构服务串成同一条流水线，Java 跑 Maven、Go 跑测试、Rust 跑 cargo，构建统一交给 Buildah，扫描交给 Trivy，最后只改部署仓库里的一个 tag。

## 你将学到

- Tekton 的 Task / Pipeline / Trigger 分别负责什么，什么时候该拆 Task
- 一个多语言流水线如何用 `when` 复用同一份定义
- Buildah 在 Kubernetes 里构建镜像需要哪些特权，为什么这是整条链路唯一的高危点
- Trivy 的失败阈值怎么定，`--ignore-unfixed` 会漏掉什么
- 流水线如何安全地写部署仓库（token、路径、幂等）
- GitLab CI 与 Tekton 的等价映射

## 流水线形状

```mermaid
%% title: 一条 PipelineRun 的八个阶段
flowchart TD
  clone["clone<br/>浅克隆"]:::backend
  test["test<br/>maven/go/cargo"]:::security
  sonar["sonar<br/>质量门禁"]:::security
  build["buildah<br/>构建 + 推送"]:::cloud
  scan["trivy<br/>漏洞门禁"]:::security
  sbom["trivy<br/>SBOM"]:::cloud
  update["gitops<br/>更新 tag"]:::backend
  argo["Argo CD<br/>同步"]:::cloud

  clone --> test
  test --> sonar
  sonar --> build
  build --> scan
  scan --> sbom
  scan --> update
  update --> argo
```

> 图：测试失败不会进入构建；扫描失败不会更新部署仓库。SBOM 与更新并行，但都依赖扫描通过。

| 阶段 | 产出 | 失败时 |
| --- | --- | --- |
| clone | 工作区 + commit SHA | 立即失败 |
| test | 测试报告、可执行产物 | 阻断合并 |
| sonar | 质量门禁结果 | 阻断合并（`qualitygate.wait`） |
| build | 镜像 + digest | 不写部署仓库 |
| scan | 漏洞表 + CycloneDX SBOM | HIGH/CRITICAL 可修复项阻断 |
| update | 部署仓库的一个 commit | Argo CD 不会拿到新版本 |

## Tekton 对象怎么拆

| 对象 | 本文的划分 | 理由 |
| --- | --- | --- |
| Task | 按「动作」拆：clone、maven、go、cargo、sonar、buildah、trivy、gitops | 可单独重跑、可被其他 Pipeline 复用 |
| Pipeline | 一条 `shop-ci`，用 `language` 参数切换测试 Task | 四个仓库共用同一套阶段 |
| TriggerBinding | 只取 `revision` | 其余是静态参数 |
| TriggerTemplate | 生成 PipelineRun | 一个模板服务四个仓库 |
| EventListener | 四个 Trigger，按仓库名过滤 | 静态映射显式可读 |

清单在 [`ci/tekton/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/ci/tekton)：

```bash
kubectl apply -k labs/delivery/fullstack/ci/tekton/
kubectl -n shop-pipelines get tasks,pipelines,eventlisteners
```

流水线单独放在 `shop-pipelines` 命名空间，而不是 Tekton 自己的 `tekton-pipelines`。Tekton 安装时给 `tekton-pipelines` 打了 `restricted` 的 Pod 安全标签，Buildah 的特权容器和以 root 运行的 gitops 步骤在那里会被准入直接拒绝。`shop-pipelines` 用 `enforce: privileged` 放行，再用 `warn`/`audit: restricted` 标出不满足 restricted 的步骤。

## 前置：凭证与工作区

`bootstrap.sh platform` 会执行 Harbor 与 GitLab 的 bootstrap，自动完成：

- `shop-pipelines/ci-secrets`：`harbor-username`、`harbor-password`、`git-token`
- `shop-pipelines/harbor-push`：Buildah 的 `--authfile`
- `shop-pipelines/sonar-auth`：`bootstrap.sh sonar` 生成的分析 token

手工创建等价命令：

```bash
kubectl -n shop-pipelines create secret generic ci-secrets \
  --from-literal=harbor-username='robot$ci' \
  --from-literal=harbor-password='<harbor secret>' \
  --from-literal=git-token='<shop-deploy 的 GitLab 项目访问令牌>'
```

```bash
kubectl -n shop-pipelines create secret docker-registry harbor-push \
  --docker-server=harbor.home.arpa \
  --docker-username='robot$ci' \
  --docker-password='<harbor secret>'
```

```bash
kubectl -n shop-pipelines create secret generic sonar-auth \
  --from-literal=token='<sonar token>'
```

三个 Secret 的分工：`ci-secrets` 给步骤读环境变量，`harbor-push` 给 Buildah 当 `--authfile`，`sonar-auth` 单独放质量门禁 token，避免和另外两个互相覆盖。

## 前置：初始镜像

流水线自己构建 `:<sha>` 镜像，但 Argo CD 首次同步用的是 `:bootstrap`（服务镜像）和 `:1.0.0`（飞书桥接）。这两个 tag 必须先存在：

```bash
./scripts/bootstrap.sh images
```

脚本会构建四个服务与 `feishu-bridge`，`docker login` 后推送到 Harbor。已有镜像时可以用 `SKIP_IMAGES=true ./scripts/bootstrap.sh all` 跳过。

## 步骤 1 · 浅克隆

```yaml [ci/tekton/01-task-git.yaml（节选）]
script: |
  git init -q .
  git remote add origin "$(params.url)"
  git fetch -q --depth 1 origin "$(params.revision)"
  git checkout -q FETCH_HEAD
  git rev-parse HEAD | tee "$(results.commit.path)"
```

只拉一个 revision：流水线不需要历史，`--depth 1` 能显著减少大仓库的克隆时间。`commit` result 后续可以写进镜像 label。

## 步骤 2 · 多语言测试

三个 Task 都遵循「测试 + 一次静态编译」：

```yaml [ci/tekton/02-tasks-build.yaml（节选）]
# Go
go vet ./...
go test ./...
CGO_ENABLED=0 go build -trimpath -o /tmp/app .

# Rust
cargo test --locked

# Java
mvn -B verify
```

Pipeline 用 `when` 选择：

```yaml [ci/tekton/05-pipeline.yaml（节选）]
- name: test-go
  runAfter: ["clone"]
  when:
    - input: $(params.language)
      operator: in
      values: ["go"]
```

> `--locked` 很重要：Cargo.lock 存在时，流水线不应该悄悄升级依赖。Java 的 `mvn verify` 会跑测试和打包，`-DskipTests` 只用于本地快速迭代。

本地先验证一遍，避免把编译错误推到集群：

```bash
cd labs/delivery/fullstack/services/payment-service && go test ./...
cd ../inventory-service && cargo test --locked
cd ../order-service && mvn -B verify
```

## 步骤 3 · SonarQube 质量门禁

```yaml [ci/tekton/02-task-sonar.yaml（节选）]
sonar-scanner \
  -Dsonar.projectKey="$(params.project-key)" \
  -Dsonar.sources=. \
  -Dsonar.qualitygate.wait=true \
  -Dsonar.qualitygate.timeout=300
```

`qualitygate.wait=true` 会让 Task 等到质量门禁结果，不通过就失败。代价是流水线变慢；好处是「质量门禁」真的能拦住合并，而不是只生成一份报告。

SonarQube 由 `bootstrap.sh sonar` 安装，token 由 `platform/sonar/bootstrap.sh` 写进 `sonar-auth`。没有资源时用 `INSTALL_SONAR=false`，并把 EventListener 里的 `sonar-project` 设为空字符串，Pipeline 会跳过该 Task。

Rust 暂不接 Sonar（社区 Rust 分析器覆盖有限），所以 `sonar-project` 同样传空字符串。

## 步骤 4 · Buildah 构建与推送

```yaml [ci/tekton/03-tasks-image.yaml（节选）]
securityContext:
  privileged: true
  runAsUser: 0
script: |
  AUTHFILE="$(workspaces.dockerconfig.path)/.dockerconfigjson"
  buildah bud --storage-driver vfs --isolation chroot \
    --authfile "${AUTHFILE}" \
    -f "$(params.dockerfile)" -t "$(params.image):$(params.tag)" "$(params.context)"
  buildah push --storage-driver vfs --authfile "${AUTHFILE}" \
    --tls-verify="$(params.tls-verify)" \
    --digestfile /tmp/digest \
    "$(params.image):$(params.tag)" "docker://$(params.image):$(params.tag)"
```

几个细节：

- `vfs` 存储驱动最慢但最兼容，不需要 overlayfs 的内核支持。
- `--isolation chroot` 避免嵌套容器，仍需特权。
- `--digestfile` 拿到 digest，后续可以写进部署仓库做审计。
- `--tls-verify=true` 要求节点信任 Harbor 证书；实验环境可以先设 `false`，生产必须 `true`。

**这是整条链路唯一需要 `privileged` 的步骤。** 更安全的替代方案：

| 方案 | 优点 | 代价 |
| --- | --- | --- |
| 专用构建节点池 + taint | 特权只影响构建节点 | 多一组节点 |
| 集群外 runner（GitLab Runner / GitHub Actions） | 集群零特权 | 需要出网和凭证管理 |
| BuildKit rootless + `--oci-worker-no-process-sandbox` | 少一层特权 | 仍需 seccomp 调整，兼容性差 |
| 镜像构建服务（如 Ko、Jib、Buildpacks） | 不需要 Docker daemon | 只适合特定语言/框架 |

## 步骤 4.5 · Cosign 签名

Buildah 的 `--digestfile` 已经产出 digest，接着在**同一个 PipelineRun** 里签名，避免「镜像推上去了，部署仓库已经更新，但签名还没完成」的窗口。

```yaml
- name: sign-image
  runAfter: ["build-image"]
  when:
    - input: $(params.sign-image)
      operator: in
      values: ["true"]
  taskRef:
    name: cosign-sign
  params:
    - name: image
      value: $(params.image)
    - name: digest
      value: $(tasks.build-image.results.digest)
  workspaces:
    - name: cosign
      workspace: cosign
```

签名 Task 用 `cosign-key` Secret（`cosign.key` / `cosign.pub` / `password`）：

```bash
bash labs/delivery/fullstack/hardening/supply-chain/generate-keys.sh
```

验证签名：

```bash
cosign verify --key cosign.pub \
  harbor.home.arpa/shop/order-service@sha256:<digest>
```

`sign-image` 默认是 `true`；没有密钥时流水线会失败，这是有意的 fail-closed。先跑签名实验，再让 Kyverno 进入 `Enforce`。完整的密钥轮换、keyless、Tekton Chains 与准入拒绝演练见[供应链签名与准入](supply-chain)。

## 步骤 5 · Trivy 扫描与 SBOM

```yaml [ci/tekton/03-tasks-image.yaml（节选）]
trivy image --insecure --scanners vuln \
  --exit-code 1 --ignore-unfixed \
  --severity "$(params.severity)" \
  --format table "$(params.image):$(params.tag)"
```

阈值策略建议分环境：

| 环境 | 严重度 | 可修复 | 行为 |
| --- | --- | --- | --- |
| dev | HIGH,CRITICAL | 全部 | 失败 |
| staging | HIGH,CRITICAL | 全部 | 失败 |
| prod | CRITICAL | 仅可修复 | 失败；HIGH 进工单 |

`--ignore-unfixed` 会放过「上游还没发补丁」的漏洞，否则基础镜像的旧 CVE 会让流水线永远红。代价是这类漏洞不会被阻断，需要 Trivy Operator 在运行态持续报告。

SBOM 用 CycloneDX：

```bash
trivy image --format cyclonedx -o sbom.cdx.json <image>
```

产物默认放在共享 workspace，生命周期和 PipelineRun 一致。生产应推到制品库或对象存储，并与 digest 关联。

## 步骤 6 · 更新部署仓库

```yaml [ci/tekton/04-task-gitops.yaml（节选）]
AUTH_URL=$(printf '%s' "$(params.deploy-repo)" | sed "s#://#://oauth2:${GIT_TOKEN}@#")
git clone --depth 1 --branch "$(params.branch)" "$AUTH_URL" /tmp/deploy
FILE="apps/shop/overlays/$(params.overlay)/kustomization.yaml"
yq -i '(.images[] | select(.name == "$(params.image)")).newTag = "$(params.tag)"' "$FILE"
git commit -m "chore($(params.overlay)): bump ..."
git push origin "HEAD:$(params.branch)"
```

这段脚本有四个容易错的点：

1. **只改一个文件**。改整个仓库会覆盖别人的提交。
2. **先判断有没有变化**。`git diff --quiet` 时直接退出，避免空提交风暴。
3. **token 不要出现在 `ps` 或日志里**。这里用环境变量拼 URL，Tekton 日志会打码，但仍建议用 `git credential` 或 SSH deploy key。
4. **并发**。两个仓库同时构建会竞争同一个部署仓库。生产用 `concurrencyKey` 或给每个服务独立 overlay 文件。

本地也能跑同一个脚本：

```bash
./ci/scripts/update-deploy-repo.sh \
  --repo http://gitlab.home.arpa/shop/shop-deploy.git \
  --overlay dev \
  --image harbor.home.arpa/shop/order-service \
  --tag 9f2c1d0e
```

## 手工触发一次

```bash
tkn pipeline start shop-ci -n shop-pipelines \
  --param repo-url=http://gitlab.gitlab.svc.cluster.local/shop/order-service.git \
  --param revision=main \
  --param service=order-service \
  --param language=java \
  --param image=harbor.home.arpa/shop/order-service \
  --param tag=manual-$(date +%s) \
  --param deploy-repo=http://gitlab.gitlab.svc.cluster.local/shop/shop-deploy.git \
  --workspace name=source,volumeClaimTemplateFile=ci/tekton/workspace-template.yaml \
  --workspace name=dockerconfig,secret=harbor-push \
  --showlog
```

`workspace-template.yaml` 只有三行：

```yaml
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 5Gi
```

成功时末尾类似：

```text
[update-gitops : commit] updated harbor.home.arpa/shop/order-service -> manual-1733...
[update-gitops : commit] + git push origin HEAD:main
TaskRun ... Succeeded
PipelineRun ... Succeeded
```

## 触发链路的预期时序

```bash
kubectl -n shop-pipelines get pipelinerun -w
kubectl -n shop-pipelines get taskrun -l tekton.dev/pipelineRun=<name>
```

一次完整运行在实验集群约 3–8 分钟，取决于是否命中 Maven/Cargo 缓存。流水线之间互不共享缓存（每个 PipelineRun 一个 PVC），这是有意的：缓存共享会带来「A 的依赖污染 B」的问题，生产用独立的缓存 PVC + 版本化 key。

## GitLab CI 对照

[`ci/gitlab/.gitlab-ci.yml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/ci/gitlab/.gitlab-ci.yml) 是等价实现：

| Tekton | GitLab CI |
| --- | --- |
| `git-clone-shallow` | GitLab 自动 checkout |
| `maven-verify` | `test` job |
| `sonarqube-scan` | `sonar` job |
| `buildah-build-push` | `build` job（privileged runner） |
| `trivy-image-scan` | `scan` job |
| `gitops-update-image` | `gitops` job |

GitLab 的优势是内置 UI、MR 门禁和 runner 池；代价是 Runner 需要 privileged 或 Kaniko 之类的替代方案，而 Kaniko 已停止维护。Tekton 的优势是全部对象都在 Kubernetes 里，审计和权限模型与集群一致；代价是 UI 弱，需要 `tkn` 或 Dashboard。

## 排错

**`build-image` 报 `operation not permitted`**

Buildah 没有特权，或节点禁用了 user namespace。确认 Task 的 `securityContext.privileged: true`，并检查 PodSecurity 是否允许。

**Trivy 报 `UNAUTHORIZED`**

`TRIVY_USERNAME/PASSWORD` 没注入，或 Harbor 项目不是 `shop`。手工验证：

```bash
kubectl -n shop-pipelines run trivy --rm -it --image=aquasec/trivy:0.77.0 -- \
  image --insecure --username 'robot$ci' --password '<secret>' harbor.home.arpa/shop/order-service:<tag>
```

**`update-gitops` 报 `dst refspec main matches more than one`**

部署仓库同时存在 `refs/heads/main` 和 `refs/tags/main`。删掉同名 tag，或用完整 refspec。

**流水线成功但 Argo CD 没变化**

看部署仓库是否真的多了 commit，再看 Argo CD 的 `targetRevision` 是否指向 `main`。Argo CD 默认 3 分钟轮询一次，着急可以点 Refresh。

**Sonar 一直等到超时**

`SONAR_HOST_URL` 不可达，或 token 没有 `Execute Analysis` 权限。先在 Task 里 `curl -s $SONAR_HOST_URL/api/system/status` 验证。

## 进阶挑战

1. 把测试缓存做成独立 PVC，用 `PipelineRun` 的 workspace 复用，并对比构建时间。
2. 给镜像加 `org.opencontainers.image.revision` label，让 `docker inspect` 能直接看到 commit。
3. 用 Cosign 对镜像签名，并在 Argo CD 同步前用 Kyverno 校验签名。
4. 把 SBOM 推到 Harbor 的 artifact accessory，或推到 Dependency-Track。

## 小结

流水线跑通后，每次提交都会在 Harbor 留下一个 SHA tag，并在部署仓库留下一个只改 tag 的 commit。下一章接管这个 commit：Argo CD 如何把它变成集群里的副本数和镜像，以及如何让 Argo Rollouts 在 Istio 的配合下按指标逐步放量。
