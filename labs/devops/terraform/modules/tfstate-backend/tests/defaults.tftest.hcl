# terraform test：用 mock provider 离线运行，不需要 AWS 凭据，也不会创建资源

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

run "public_access_blocked" {
  command = plan

  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.this.block_public_acls,
      aws_s3_bucket_public_access_block.this.block_public_policy,
      aws_s3_bucket_public_access_block.this.ignore_public_acls,
      aws_s3_bucket_public_access_block.this.restrict_public_buckets,
    ])
    error_message = "四项公共访问阻止必须全部开启"
  }
}

run "sse_s3_by_default" {
  command = plan

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.this.rule).apply_server_side_encryption_by_default).sse_algorithm == "AES256"
    error_message = "未指定 KMS 密钥时应使用 SSE-S3"
  }
}

run "kms_when_key_given" {
  command = plan

  variables {
    kms_key_arn = "arn:aws:kms:us-west-2:111122223333:key/00000000-0000-0000-0000-000000000000"
  }

  assert {
    condition     = one(one(aws_s3_bucket_server_side_encryption_configuration.this.rule).apply_server_side_encryption_by_default).sse_algorithm == "aws:kms"
    error_message = "指定 KMS 密钥后应使用 aws:kms"
  }
}

run "backend_config_output" {
  # apply 在 mock provider 下也只是内存模拟
  command = apply

  assert {
    condition     = output.backend_config.use_lockfile && output.backend_config.bucket == var.bucket_name
    error_message = "backend_config 必须开启 use_lockfile 并指向本桶"
  }
}

run "rejects_bad_bucket_name" {
  command = plan

  variables {
    bucket_name = "Shop_TFState"
  }

  expect_failures = [var.bucket_name]
}

run "rejects_short_retention" {
  command = plan

  variables {
    noncurrent_version_retention_days = 1
  }

  expect_failures = [var.noncurrent_version_retention_days]
}
