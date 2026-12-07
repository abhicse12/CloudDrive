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
