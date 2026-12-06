# Terraform 工程实践：实验代码

本目录是 [Terraform 工程实践](https://k8s.404x.io/devops/terraform) 的配套代码。

| 路径 | 作用 |
| --- | --- |
| `modules/tfstate-backend/` | 创建 S3 state 桶：版本控制、加密、阻止公共访问、强制 TLS、旧版本过期、可选写入白名单 |
| `modules/tfstate-backend/tests/` | `terraform test` 用例，mock provider 离线运行 |
| `live/prod/` | 调用模块的根配置，演示「先本地 state 建桶，再迁进去」 |
| `.tflint.hcl` | tflint 配置，启用 terraform 推荐规则与 AWS 规则集 |
| `.pre-commit-config.yaml` | 提交前跑 fmt、validate、tflint、trivy |
| `ci/terraform-ci.yml` | 模块仓库的 CI：按模块矩阵运行全部检查与测试 |

## 验证状态

```text
Terraform v1.17.3
+ provider registry.terraform.io/hashicorp/aws v6.75.0

cd modules/tfstate-backend
terraform init -backend=false   # 成功
terraform validate              # Success! The configuration is valid.
terraform test                  # Success! 7 passed, 0 failed.
```

`terraform test` 使用 `mock_provider`，不需要 AWS 凭据，也不会创建资源。`live/prod/` 只通过了 `validate`，没有在真实账号 apply。
