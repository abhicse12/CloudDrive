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

output "ecs_cluster" {
  description = "ECS cluster name."
  value       = aws_ecs_cluster.main.name
}

output "api_service" {
  description = "ECS service that keeps the API running."
  value       = aws_ecs_service.api.name
}

output "migrate_task" {
  description = "What `aws ecs run-task` needs to run the migrations (see infra/README.md)."
  value = {
    task_definition = aws_ecs_task_definition.migrate.family
    subnets         = [for s in aws_subnet.public : s.id]
    security_group  = aws_security_group.app.id
  }
}

output "jobs_task" {
  description = "For running the background jobs by hand with `aws ecs run-task` (network: same as migrate_task)."
  value       = aws_ecs_task_definition.jobs.family
}

output "github_role_arns" {
  description = "Roles for .github/workflows/deploy.yml (role-to-assume)."
  value       = { for name, role in aws_iam_role.github : name => role.arn }
}

output "app_url" {
  description = "The app's public URL (CloudFront)."
  value       = local.app_url
}

output "spa_bucket" {
  description = "Bucket for the React build (aws s3 sync client/dist ...)."
  value       = aws_s3_bucket.spa.bucket
}

output "cloudfront_distribution_id" {
  description = "For cache invalidations after a new React build."
  value       = aws_cloudfront_distribution.main.id
}
