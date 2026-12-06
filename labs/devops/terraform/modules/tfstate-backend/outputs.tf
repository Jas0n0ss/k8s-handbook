output "bucket_name" {
  value = aws_s3_bucket.this.bucket
}

output "bucket_arn" {
  value = aws_s3_bucket.this.arn
}

output "backend_config" {
  description = "可直接写进 backend.hcl 的参数"
  value = {
    bucket       = aws_s3_bucket.this.bucket
    region       = aws_s3_bucket.this.region
    encrypt      = true
    use_lockfile = true
  }
}
