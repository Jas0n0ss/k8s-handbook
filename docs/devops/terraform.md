---
level: "L4 · 实战"
difficulty: "进阶"
duration: "70 分钟"
prereq: "基础设施即代码、Git、CI/CD 流水线"
verified: "2026-12 · Terraform 1.17.3 · terraform test（mock provider）"
---

# Terraform 工程实践

> 会写 `resource` 只是 Terraform 的起点。团队用上半年之后，真正的问题会变成：state 放哪、谁能改；模块怎么发版本、怎么测；PR 上的 plan 谁来看；有人在控制台改了配置怎么发现。这一章从 DevOps 的角度讲 Terraform 的工程化：仓库结构、模块契约、`terraform test`、静态检查、流水线和漂移检测，并用一个带测试的 state 桶模块把它们串起来。

::: info 本文清单
代码位于 [`labs/devops/terraform/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/devops/terraform)。`modules/tfstate-backend` 已用 Terraform 1.17.3、AWS provider 6.75.0 通过 `validate`、`terraform test`（7 个用例）与 Trivy 0.77.0 配置扫描；测试用 mock provider，不需要云凭据。
:::

## 你将学到

- 按「模块仓库 + 环境仓库」组织代码，知道什么该放进模块、什么留在根配置。
- 设计模块的输入输出契约：变量校验、合理默认值、`prevent_destroy`、语义化版本。
- 用 `terraform test` 与 `mock_provider` 给模块写离线单元测试，包括「应当失败」的用例。
- 在提交前和 CI 中跑 fmt、validate、tflint、Trivy，把安全问题挡在 plan 之前。
- 设计 plan → 审批 → apply 的流水线，以及每天一次的漂移检测。
- 判断什么时候该用 OpenTofu、Terragrunt，什么时候不用。

## 为什么需要它

Terraform 的失败模式很少是语法错误，几乎都是工程问题：

- 两个人同时 apply，state 被写坏；或者 state 放在某人的笔记本上，离职后没人能改。
- 复制粘贴出来的五份「VPC 代码」各自演化，修一个安全问题要改五处。
- 模块的作者改了一个默认值，所有引用 `ref=main` 的环境在下次 apply 时一起变了。
- 安全组开了 `0.0.0.0/0`，直到审计才发现，因为没人逐行看 plan。
- 有人在控制台临时改了参数，下一次 apply 悄悄覆盖回去，故障复现。

这些问题都能用应用开发早就成熟的做法解决：版本化依赖、单元测试、静态检查、代码评审、持续集成。这一章把这些做法对应到 Terraform 上。

## 核心概念

### 仓库结构：模块与环境分开

```text
terraform-modules/              # 模块仓库：可复用、带测试、打 tag 发版
├── tfstate-backend/
│   ├── main.tf  variables.tf  outputs.tf  versions.tf
│   └── tests/defaults.tftest.hcl
├── vpc/
└── eks-cluster/

infra-live/                     # 环境仓库：只有组合与参数，每个目录一个 state
├── bootstrap/                  # state 桶、CI 角色，手工或单独流水线 apply
├── prod/
│   ├── network/
│   └── eks/
└── staging/
```

两类仓库的规则不同：

| 维度 | 模块仓库 | 环境仓库 |
| --- | --- | --- |
| 内容 | `resource`、变量校验、测试 | `module` 调用、backend、tfvars |
| 版本 | 语义化版本 tag（`v1.4.0`） | main 分支即现状 |
| 测试 | `terraform test`，不碰云 | 每个 PR 跑真实 plan |
| 发布 | 合并后打 tag | 合并后审批 apply |

环境仓库引用模块时固定 tag：`source = "git::https://github.com/your-org/terraform-modules.git//vpc?ref=v1.4.0"`。升级模块版本就是一个改 `ref` 的 PR，plan 会显示这次升级对这个环境的全部影响。

一个 state 管多大是另一个关键决定。按「变更频率」和「爆炸半径」切：网络一年改几次，集群一个月改几次，放在同一个 state 里，每次改集群都要锁住网络、刷新几百个资源，plan 也更难读。

### 模块契约

模块是给别人用的 API，契约体现在三处：

**变量校验**把错误挡在 plan 之前：

```hcl [variables.tf]
variable "bucket_name" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.bucket_name))
    error_message = "bucket_name 必须是 3–63 位小写字母、数字、点或连字符，且以字母或数字开头结尾。"
  }
}
```

**安全的默认值**：版本控制、加密、阻止公共访问在模块里写死，不给调用方关掉的开关；需要差异化的（KMS 密钥、保留天数）才做成变量。默认值决定了 90% 调用方的实际配置。

**生命周期保护**：

```hcl [main.tf]
resource "aws_s3_bucket" "this" {
  bucket = var.bucket_name

  lifecycle {
    prevent_destroy = true
  }
}
```

`prevent_destroy` 让任何会删除这个桶的 plan 直接报错。代价是真要删的时候得先改代码，这正是 state 桶需要的摩擦。

**版本号**遵循语义化版本：删除或重命名变量、改变默认行为是大版本；新增可选变量是小版本；修 bug 是补丁版本。CHANGELOG 里写清楚升级要做什么。

### terraform test

Terraform 1.6 引入了原生测试框架，1.7 加入了 mock provider。测试文件以 `.tftest.hcl` 结尾，放在模块的 `tests/` 目录，每个 `run` 块执行一次 plan 或 apply，再用 `assert` 检查结果：

```hcl [tests/defaults.tftest.hcl]
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

variables {
  bucket_name = "shop-tfstate-111122223333-us-west-2"
}

run "versioning_enabled" {
  command = plan

  assert {
    condition     = aws_s3_bucket_versioning.this.versioning_configuration[0].status == "Enabled"
    error_message = "state 桶必须开启版本控制"
  }
}

run "rejects_bad_bucket_name" {
  command = plan

  variables {
    bucket_name = "Shop_TFState"
  }

  expect_failures = [var.bucket_name]
}
```

几个要点：

- `mock_provider "aws"` 让所有 AWS 资源和数据源返回假值，测试不需要凭据，几秒跑完，可以在每个 PR 上运行。
- 数据源的假值是随机字符串。`aws_iam_policy_document.json` 会被 `aws_s3_bucket_policy` 当成 JSON 校验，所以用 `mock_data` 给它一个合法的默认值。
- `expect_failures` 断言某个变量校验或前置条件**应当**失败，用来测试契约本身。
- `command = plan` 只能断言计划阶段已知的值；`command = apply` 在 mock provider 下也只在内存里模拟，可以断言输出和计算值。

mock 测试验证的是「模块逻辑」：条件分支、动态块、默认值、校验规则。它验证不了「AWS 是否接受这个配置」。后者需要在独立账号里跑不带 mock 的 `terraform test`（会真实创建并销毁资源），通常放在夜间任务里，而不是每个 PR。

### 静态检查

| 工具 | 查什么 | 例子 |
| --- | --- | --- |
| `terraform fmt` | 格式 | 缩进、对齐 |
| `terraform validate` | 语法与 provider schema | 参数名拼错、类型不匹配 |
| tflint | 最佳实践与云厂商规则 | 未使用的变量、不存在的实例类型 |
| Trivy / Checkov | 安全配置 | 公开的 S3 桶、`0.0.0.0/0` 安全组、未加密的卷 |

四个工具都不需要云凭据，可以放进 pre-commit 钩子在本地跑，再在 CI 里跑一遍兜底。安全扫描的告警不一定都要修，但每一条忽略都应当在代码里用注释写明理由，比如 Trivy 的 `#trivy:ignore:AVD-AWS-0107` 加一句为什么。

### 流水线与审批

基础设施流水线和应用流水线最大的区别是：apply 不可回滚。所以要保证三件事：

1. **PR 上展示 plan**：评审人看的是 plan 输出，不只是代码 diff。一行变量改动可能导致几十个资源替换。
2. **apply 用保存的 plan 文件**：plan job 上传 `tfplan`，审批后 apply job 下载同一份执行，审批对象和执行对象一致。
3. **plan 与 apply 用不同角色**：plan 角色只读，PR 来源的代码只能拿到它；apply 角色只在 main 分支、审批通过后才能扮演。

GitHub Actions 的完整写法见 [GitHub Actions 交付到 EKS](../tech/eks-github-actions)，Azure DevOps 的写法见 [Azure DevOps 实战](../tech/azure-devops)。

### 漂移检测

漂移是 state 与真实资源不一致。定时跑一次只读的 plan 就能发现：

```bash
terraform plan -refresh-only -detailed-exitcode -no-color
```

`-detailed-exitcode` 让退出码有三种含义：0 无变化，1 出错，2 有差异。流水线在退出码为 2 时开 issue 或发告警。发现漂移后有两种处理：确认是合理的热修，就把改动写回代码；确认是误操作，就 apply 把资源改回代码描述的样子。不处理是最差的选择，下一次无关的 apply 会把它覆盖掉，而且没人知道。

### OpenTofu 与 Terragrunt

| 工具 | 解决什么 | 什么时候用 |
| --- | --- | --- |
| OpenTofu | Terraform 1.6 开源分支，MPL 许可，Linux 基金会治理 | 许可合规要求开源，或需要 state 客户端加密 |
| Terragrunt | 多环境的 backend、provider、变量去重 | 环境目录超过十几个，backend 配置复制泛滥 |
| Terraform Stacks / HCP | 托管的多 state 编排与运行 | 已经在用 HCP Terraform |

OpenTofu 与 Terraform 1.5 之前的代码完全兼容，之后两边各自加特性，本文用到的 `terraform test`、`mock_provider`、S3 `use_lockfile` 在 OpenTofu 里都有对应实现。迁移前先在 CI 里并行跑两个二进制的 plan，对比输出。

## 动手实验

### 实验一：运行模块测试

**目标**：不连 AWS，7 个测试用例全部通过。

**环境**：Terraform 1.10+；代码位于 `labs/devops/terraform/`。

```bash
cd labs/devops/terraform/modules/tfstate-backend
terraform init -backend=false
```

```bash
terraform test
```

预期输出：

```text
tests/defaults.tftest.hcl... in progress
  run "versioning_enabled"... pass
  run "public_access_blocked"... pass
  run "sse_s3_by_default"... pass
  run "kms_when_key_given"... pass
  run "backend_config_output"... pass
  run "rejects_bad_bucket_name"... pass
  run "rejects_short_retention"... pass
tests/defaults.tftest.hcl... tearing down
tests/defaults.tftest.hcl... pass

Success! 7 passed, 0 failed.
```

`init` 只下载了 aws provider，测试过程中没有任何对 AWS 的网络请求。

### 实验二：让测试失败

**目标**：确认测试真的在守护契约。

把 `main.tf` 里版本控制的状态改成 `Suspended`：

```bash
sed -i '0,/status = "Enabled"/s//status = "Suspended"/' main.tf
terraform test
```

预期输出：

```text
  run "versioning_enabled"... fail

Error: Test assertion failed

  on tests/defaults.tftest.hcl line 19, in run "versioning_enabled":
  19:     condition     = aws_s3_bucket_versioning.this.versioning_configuration[0].status == "Enabled"
    ├────────────────
    │ Diff:
    │ --- actual
    │ +++ expected
    │ - "Suspended"
    │ + "Enabled"

state 桶必须开启版本控制
```

Terraform 1.17 会把实际值与期望值以 diff 的形式打印出来。恢复文件：

```bash
git checkout main.tf
```

### 实验三：安全扫描

**目标**：用 Trivy 扫描模块，确认没有高危配置。

```bash
docker run --rm -v "$PWD:/src" aquasec/trivy:0.77.0 \
  config --severity HIGH,CRITICAL --exit-code 1 /src
```

预期输出：

```text
Report Summary

┌─────────┬───────────┬───────────────────┐
│ Target  │   Type    │ Misconfigurations │
├─────────┼───────────┼───────────────────┤
│ .       │ terraform │         0         │
├─────────┼───────────┼───────────────────┤
│ main.tf │ terraform │         0         │
└─────────┴───────────┴───────────────────┘
```

把 `aws_s3_bucket_public_access_block` 整个删掉再扫一次，会看到多条 HIGH 级别的 S3 公共访问告警，退出码变为 1。

### 实验四：pre-commit 与 CI

**目标**：提交前自动检查，CI 按模块矩阵运行。

```bash
cd labs/devops/terraform
pip install pre-commit
pre-commit install
pre-commit run --all-files
```

`.pre-commit-config.yaml` 依次运行 `terraform_fmt`、`terraform_validate`、`terraform_tflint`、`terraform_trivy`。需要本机装有 tflint 与 trivy。

CI 的写法在 `ci/terraform-ci.yml`：`discover` job 列出 `modules/` 下的所有目录，`test` job 用矩阵为每个模块并行跑 fmt、validate、tflint、Trivy 与 `terraform test`。整个 workflow 不需要任何云凭据，`permissions` 只有 `contents: read`，fork 来的 PR 也能安全运行。

### 实验五：用模块引导 state 桶

**目标**：解决「state 桶本身的 state 放哪」这个先有鸡还是先有蛋的问题。

```bash
cd labs/devops/terraform/live/prod
terraform init
terraform apply
```

第一次 apply 用本地 state 创建桶。然后取消 `main.tf` 里 `backend "s3"` 块的注释，把桶名换成输出里的名字：

```bash
terraform output backend_config
terraform init -migrate-state
```

回答 `yes` 后，本地 state 被复制到桶里，这个根配置从此用自己创建的桶管理自己。删掉本地的 `terraform.tfstate*` 文件。之后所有环境的 backend 都指向这个桶，用不同的 `key` 区分。

### 实验六：漂移检测

**目标**：在控制台改一个配置，让定时 plan 发现它。

在 S3 控制台把桶的 `noncurrent_version_expiration` 改成 30 天，然后：

```bash
terraform plan -refresh-only -detailed-exitcode
echo "exit=$?"
```

预期 plan 显示 `aws_s3_bucket_lifecycle_configuration.this` 有变化，最后输出 `exit=2`。把这条命令放进每天运行的 workflow，退出码为 2 时开 issue，就有了最简单的漂移检测。

### 清理

state 桶开了 `prevent_destroy`，直接 `terraform destroy` 会报错，这是预期行为。实验账号里要删除时，先把 backend 迁回本地（`terraform init -migrate-state` 并注释掉 backend 块），删掉 `prevent_destroy` 这一行，清空桶里所有对象版本，再 destroy。

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| 测试报 `contains an invalid JSON policy` | mock 数据源返回了随机字符串 | 用 `mock_data` 给 `json` 一个合法默认值 |
| `expect_failures` 用例失败 | 校验没有生效，或断言的对象不对 | 确认 `validation` 写在对应变量上 |
| plan 显示大量 `tags_all` 变化 | provider 的 `default_tags` 改了 | 正常，单独 PR 合并 |
| 升级模块后 plan 出现替换 | 模块大版本改了资源地址 | 在调用方加 `moved` 块，或读模块的升级说明 |
| CI 中 `Error acquiring the state lock` | 上一次运行被取消，锁残留 | 流水线的 `concurrency` 设为不取消；确认后 `force-unlock` |
| 漂移检测每天都报同一个差异 | 属性由外部系统管理（如自动扩缩的 desired 值） | 在资源上加 `lifecycle { ignore_changes = [...] }` |

## 进阶挑战

1. 给 [用 Terraform 管理 EKS](../tech/terraform-eks) 的根配置写一个 `tests/plan.tftest.hcl`，用 `override_data` 固定可用区列表，断言三个私有子网都是 /19。
2. 用 `moved` 块把 `aws_s3_bucket.this` 重命名为 `aws_s3_bucket.state`，写测试确认 plan 里没有删除与创建。
3. 在独立账号里去掉 mock，跑一次真实的 `terraform test`，记录耗时与产生的费用，评估是否值得放进夜间任务。
4. 用 OpenTofu 跑同一套测试，对比 `tofu test` 与 `terraform test` 的输出差异。

## 小结

Terraform 工程化的核心是把基础设施代码当成真正的软件来对待：模块有契约和版本，契约有测试，提交前有静态检查，合并前有人看 plan，执行时用的是审批过的那份 plan，运行后定期检查漂移。每一环都不复杂，缺了任何一环，问题就会在最不方便的时候出现。

`terraform test` 配合 mock provider 让模块测试变得廉价，几秒钟就能跑完，没有理由不放进每一个 PR。

## 延伸阅读

- [基础设施即代码：Terraform、Cluster API 与 Crossplane](iac)：Terraform 在三层 IaC 中的位置。
- [Ansible 配置管理](ansible)：Terraform 建好机器之后，系统配置交给谁。
- [用 Terraform 管理 EKS](../tech/terraform-eks)：这些实践在一套真实 EKS 代码上的应用。
- [用 Terraform 管理 AKS](../tech/terraform-aks)：同样的实践在 Azure 上。
- [Terraform Tests 文档](https://developer.hashicorp.com/terraform/language/tests)：`run`、`mock_provider`、`override_*` 的完整语法。
