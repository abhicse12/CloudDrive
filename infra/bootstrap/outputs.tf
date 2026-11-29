output "state_bucket" {
  description = "Name of the S3 bucket that holds infra/live's state."
  value       = aws_s3_bucket.state.bucket
}

# Written to infra/live/backend.hcl (gitignored, it contains the account ID):
#   terraform -chdir=infra/bootstrap output -raw backend_hcl > infra/live/backend.hcl
output "backend_hcl" {
  description = "Backend settings for infra/live (terraform init -backend-config=backend.hcl)."
  value       = <<-EOT
    bucket = "${aws_s3_bucket.state.bucket}"
  EOT
}
