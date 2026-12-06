---
level: "L4 · 实战"
difficulty: "实战"
duration: "60 分钟"
prereq: "Tekton、Harbor、Kyverno、Cosign 基础"
---

# 供应链：Cosign 签名、SBOM 与 Kyverno 验签

> Trivy 扫描只能告诉你「这个镜像有没有已知漏洞」，不能告诉你「这个镜像是不是我们构建的」。当前流水线已经生成 SBOM、扫描漏洞，但镜像没有签名，准入也不校验。任何人只要拿到 Harbor 推送权限，就能推一个同名镜像进去。这一章把「构建 → 签名 → 验签准入」接成闭环。

## 你将学到

- 为什么 SBOM/扫描不等于供应链安全
- Cosign 密钥签名与 keyless 的取舍
- Tekton 在构建后对镜像 **digest** 签名，而不是对 tag
- Kyverno `verifyImages` 如何拒绝未签名镜像
- 签名轮换、离线环境与失败演练

## 为什么需要它

供应链攻击的常见路径，多半绕开了你的代码：

1. 拿到 CI 的仓库推送权限，推一个带后门的镜像；
2. 覆盖一个 tag，让部署仓库继续引用它；
3. 在集群里运行一个来源不明的镜像。

扫描和 SBOM 解决的是「已知问题可见」，签名解决的是「来源可验证」。两者缺一不可：

| 能力 | 回答的问题 | 工具 |
| --- | --- | --- |
| 漏洞扫描 | 已知 CVE 有没有 | Trivy |
| SBOM | 镜像里有什么 | Trivy / Syft |
| 签名 | 谁构建的、有没有被改 | Cosign |
| 准入 | 只允许可信镜像运行 | Kyverno `verifyImages` |
| provenance | 用什么源码、什么构建参数 | Tekton Chains / SLSA |

## 核心概念

Cosign 签名的是 **digest**，不是 tag。tag 可变，digest 不可变：

```text
harbor.home.arpa/shop/order-service:9f2c1d0e    ← 会变
harbor.home.arpa/shop/order-service@sha256:...  ← 不会变
```

两种模式：

| 模式 | 私钥在哪 | 优点 | 代价 |
| --- | --- | --- | --- |
| key-based | K8s Secret / KMS | 离线可用、实现简单 | 私钥要保管、轮换 |
| keyless | OIDC + Fulcio + Rekor | 无长期私钥、可公开验证 | 依赖 Fulcio/Rekor，离线环境难 |

本文用 key-based 做实验，生产建议 KMS 托管或 keyless。

## 动手实验

清单在 [`labs/delivery/fullstack/hardening/supply-chain/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/delivery/fullstack/hardening/supply-chain)。

### 步骤 1 · 安装 Kyverno

```bash
helm repo add kyverno https://kyverno.github.io/kyverno/
helm repo update
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 -n kyverno --create-namespace \
  --wait --timeout 10m
kubectl -n kyverno get pods
```

### 步骤 2 · 生成签名密钥并写入 Tekton

```bash
cd labs/delivery/fullstack/hardening/supply-chain
./generate-keys.sh
```

脚本用 Cosign 容器生成 `cosign.key` / `cosign.pub`，并创建：

```text
tekton-pipelines/cosign-key
  cosign.key
  cosign.pub
  password
```

不要把 `cosign.key` 提交到 Git；`.gitignore` 里已经忽略。

### 步骤 3 · 签名已有镜像

```bash
DIGEST=$(kubectl -n shop get deploy order-service -o jsonpath='{.spec.template.spec.containers[0].image}' | cut -d@ -f2)
echo "$DIGEST"
```

如果部署用的是 tag，先从 Harbor 取 digest：

```bash
curl -k -u 'robot$ci:<secret>' \
  "https://harbor.home.arpa/v2/shop/order-service/manifests/<tag>" \
  -H 'Accept: application/vnd.oci.image.manifest.v1+json' | jq -r '.config.digest'
```

签名：

```bash
COSIGN_PASSWORD=$(kubectl -n tekton-pipelines get secret cosign-key -o jsonpath='{.data.password}' | base64 -d) \
cosign sign --yes --tlog-upload=false --key cosign.key \
  harbor.home.arpa/shop/order-service@sha256:<digest>
```

验证：

```bash
cosign verify --key cosign.pub \
  harbor.home.arpa/shop/order-service@sha256:<digest> | jq
```

预期出现 `critical.identity.docker-reference` 和签名时间。

### 步骤 4 · 让流水线自动签名

[`ci/tekton/03-task-cosign.yaml`](https://github.com/Jas0n0ss/k8s-handbook/blob/main/labs/delivery/fullstack/ci/tekton/03-task-cosign.yaml) 定义 `cosign-sign` Task，Pipeline 在 Buildah 之后调用：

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

`buildah` Task 的 `digest` result 来自 `--digestfile`，Pipeline 把它传给签名步骤。签名失败会阻断后续 `scan` 和 `update-gitops`，不会出现「镜像推上去了但没签名，部署仓库已经更新」的窗口。

### 步骤 5 · 准入验签

```bash
./install.sh
```

默认是 `Audit`：只记录不阻断。确认存量镜像都已签名后，再切到 `Deny`：

```bash
ENFORCE=true ./install.sh
```

它会从 `cosign-key` 取公钥，渲染并应用：

```yaml
apiVersion: policies.kyverno.io/v1
kind: ImageValidatingPolicy
metadata:
  name: verify-shop-images
spec:
  validationActions: [Deny]
  failurePolicy: Fail
  webhookConfiguration:
    timeoutSeconds: 15
  evaluation:
    background:
      enabled: false
  matchConstraints:
    resourceRules:
      - apiGroups: [""]
        apiVersions: [v1]
        operations: [CREATE, UPDATE]
        resources: [pods]
  matchImageReferences:
    - glob: "harbor.home.arpa/shop/*"
  attestors:
    - name: cosign
      cosign:
        key:
          data: |-
            -----BEGIN PUBLIC KEY-----
            ...
  validations:
    - expression: >-
        images.containers.map(image, verifyImageSignatures(image, [attestors.cosign])).all(e, e > 0)
      message: "镜像没有通过 cosign 公钥签名校验。"
```

先看策略状态：

```bash
kubectl get imagevalidatingpolicy verify-shop-images -o jsonpath='{.spec.validationActions}{"\n"}'
```

```text
["Audit"]
```

执行 `ENFORCE=true ./install.sh` 后会变成 `["Deny"]`。

### 步骤 6 · 失败演练

先切到 Deny：`ENFORCE=true ./install.sh`。构造一个未签名镜像：

```bash
kubectl -n shop run unsigned --image=harbor.home.arpa/shop/busybox:unsigned --restart=Never
```

预期被拒绝：

```text
Error from server: admission webhook "....kyverno.svc..." denied the request: ...
镜像没有通过 cosign 公钥签名校验。
```

::: warning 预期输出的来源
这段报错没有在真实集群上截取：webhook 名称会随 Kyverno 版本变化，以你的实际输出为准，关键是能看到策略里的 message。
:::

再跑一个已签名镜像，应该正常创建。这一步是本章的验收标准：**准入真的能挡住未签名镜像**。

## 生产边界

- 私钥放 KMS（AWS KMS / Azure Key Vault / GCP KMS）或 keyless，不放 CI 变量。
- `cosign sign` 使用 `--tlog-upload=true` 记录透明日志；离线环境用 `--tlog-upload=false`，并在文档里说明。
- 签名后立刻把 digest 写进部署仓库；部署用 digest，不用 tag。
- Kyverno 先 `Audit` 观察存量镜像覆盖率，再 `Deny`；否则会把所有旧 Pod 重建挡掉。
- 轮换密钥时保留旧公钥一段时间，避免历史镜像突然不可验证。
- SBOM 与签名一起归档，保留策略至少覆盖可回滚窗口。

## Tekton Chains 与 SLSA

如果要证明「这个镜像是这条流水线、这个 commit、这个构建参数产出的」，需要 provenance：

```bash
kubectl apply -f https://storage.googleapis.com/tekton-releases/chains/latest/release.yaml
```

配置 `chains-config`：

```yaml
artifacts.taskrun.format: slsa/v2alpha3
artifacts.oci.format: simplesigning
artifacts.oci.storage: oci
```

Chains 会自动为 TaskRun 生成 provenance 并签名，签名结果推到 OCI registry。它比手写 `cosign sign` 多一层「构建过程可验证」，但配置和存储成本更高；先做 key-based 签名，再考虑 Chains。

## 常见问题与排错

**`cosign sign` 报 `no such host` / TLS**

Harbor 自签证书需要 `--allow-insecure-registry` 或在宿主机信任 CA；CI 里给 Buildah/Trivy/Cosign 统一加 `--insecure` 仅限实验。

**Kyverno 报 `failed to fetch image`**

Kyverno 需要能拉到镜像，并且 Harbor 凭证放在 Kyverno 可用的 imagePullSecret 里；否则验签在拉 manifest 阶段就失败。

**签名成功但准入仍拒绝**

检查签名的是不是同一个 digest；`cosign verify` 用 tag 会解析到最新 digest，可能和 Pod 实际 digest 不一致。

**策略把系统组件也拦了**

`imageReferences` 只匹配 `harbor.home.arpa/shop/*`；如果用了 `*`，Kyverno 会连 kube-system 的镜像一起校验。先收窄范围。

## 进阶挑战

1. 用 Tekton Chains 生成 SLSA provenance，并在 Kyverno 里同时校验 `attestations`。
2. 用 keyless + Fulcio/Rekor 重做一遍，比较离线环境的差异。
3. 把签名公钥放进 Vault，由 ESO 同步给 Kyverno，避免公钥硬编码。
4. 给「签名失败」加一条 Prometheus 告警，而不是等部署时才发现。

## 小结

供应链闭环的验收看下面几项，签名步骤只是其中一环：

- 镜像推送后一定有签名；
- 部署仓库只引用 digest；
- 准入能拒绝未签名镜像；
- 密钥可轮换、可追溯。

下一章换一个角度：不验证「镜像可信」，而是验证「系统在故障和压力下还能不能活」。
