output "files_bucket" {
  description = "S3 bucket for user files (S3_BUCKET)."
  value       = aws_s3_bucket.files.bucket
}

output "ecr_repository_urls" {
  description = "Where to push the images (docker push <url>:<git-sha>)."
  value       = { for name, repo in aws_ecr_repository.this : name => repo.repository_url }
}

output "api_task_role_arn" {
  description = "IAM role the API task runs as."
  value       = aws_iam_role.api_task.arn
}
