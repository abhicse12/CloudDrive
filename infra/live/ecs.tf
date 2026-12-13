# ECS on Fargate: AWS runs our containers without any server for us to manage.
#
#   cluster ── service "api" (keeps 1 API task running, replaces it if it dies)
#          ├── task definition "jobs" (started every hour by a schedule: jobs.tf)
#          └── task definition "migrate" (run by hand once per deploy, BEFORE the new API)
#
# Costs (ap-south-1, ARM64, 0.25 vCPU / 0.5 GB): ~$0.0073/hour per task (~$5.30/month),
# plus ~$0.005/hour (~$3.65/month) for the task's public IPv4 address. A migration run
# lasts about a minute (fractions of a cent). The cluster itself is free.
# To stop paying for the API: api_desired_count = 0 (see infra/README.md for teardown).

locals {
  # The version the deploy workflow put live (github.tf), unless given by hand.
  image_tag = coalesce(var.image_tag, aws_ssm_parameter.image_tag.insecure_value)

  ecs_name      = "clouddrive-${var.environment}"
  api_image     = "${aws_ecr_repository.this["clouddrive-api"].repository_url}:${local.image_tag}"
  migrate_image = "${aws_ecr_repository.this["clouddrive-migrate"].repository_url}:${local.image_tag}"

  # The JWT signing secret, like the database password, only goes through write-only
  # arguments. Bump to rotate (everyone gets logged out within the access-token lifetime).
  jwt_secret_version = 1

  # Plain settings for the API. Secrets are NOT here: they come from SSM (`secrets` below),
  # so they never appear in the task definition, the console or the plan.
  api_environment = {
    NODE_ENV  = "production"
    PORT      = "4000"
    LOG_LEVEL = "info"
    # Two proxies in front of the API: CloudFront, then the ALB. Each appends the address
    # it received the request from to X-Forwarded-For, so the client's real IP (which the
    # rate limits use) is the 2nd entry from the right. Anything further left was sent by
    # the client itself and is ignored.
    TRUST_PROXY   = "2"
    COOKIE_SECURE = "true"
    # The only origin of the app (no localhost in production): links in emails, CORS and
    # the CSRF origin check all use it.
    APP_URL        = local.app_url
    CORS_ORIGINS   = local.app_url
    STORAGE_DRIVER = "s3"
    S3_BUCKET      = aws_s3_bucket.files.bucket
    AWS_REGION     = var.region
    EMAIL_PROVIDER = "ses"
    EMAIL_FROM     = var.ses_sender_email
    # The shared cleanup jobs run as their own scheduled task (jobs.tf).
    JOBS_ENABLED = "false"
  }

  # Same as the Dockerfile HEALTHCHECK (ECS ignores that one and needs its own).
  health_check_command = "fetch('http://127.0.0.1:4000/api/health').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))"

  # Hardening shared by both containers: no Linux capabilities at all (the app needs none:
  # port 4000 is not a privileged port), and the image's non-root user, written out so a
  # changed Dockerfile can't silently make it root.
  container_hardening = {
    user                   = "node"
    readonlyRootFilesystem = true
    privileged             = false
    linuxParameters = {
      capabilities = { add = [], drop = ["ALL"] }
    }
  }
}

resource "aws_ecs_cluster" "main" {
  name = local.ecs_name

  # Container Insights sends extra metrics to CloudWatch, billed per metric. The basic
  # CPU/memory metrics of the service are free and enough for now.
  setting {
    name  = "containerInsights"
    value = "disabled"
  }
}

# Both tasks write their stdout/stderr (pino's JSON logs) here.
# Ingestion $0.67/GB, storage $0.03/GB-month; 7 days keeps that close to nothing.
resource "aws_cloudwatch_log_group" "ecs" {
  name              = "/ecs/${local.ecs_name}"
  retention_in_days = 7
}

ephemeral "random_password" "jwt_access_secret" {
  length  = 64
  special = false
}

resource "aws_ssm_parameter" "jwt_access_secret" {
  name        = "/clouddrive/${var.environment}/jwt-access-secret"
  description = "JWT_ACCESS_SECRET for the API (signs access tokens)"
  type        = "SecureString"

  value_wo         = ephemeral.random_password.jwt_access_secret.result
  value_wo_version = local.jwt_secret_version
}

# ─── API ─────────────────────────────────────────────────────────────────────
resource "aws_ecs_task_definition" "api" {
  family                   = "${local.ecs_name}-api"
  requires_compatibilities = ["FARGATE"]
  # The deploy workflow adds versions of its own: compare with the newest one, not with the
  # last one Terraform made.
  track_latest = true

  network_mode = "awsvpc" # each task gets its own network interface + security group
  cpu          = "256"    # 0.25 vCPU
  memory       = "512"    # MiB

  # Graviton (ARM64): ~20% cheaper than x86. The images must be built for linux/arm64.
  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  execution_role_arn = aws_iam_role.ecs_execution.arn # ECS: pull, logs, secrets
  task_role_arn      = aws_iam_role.api_task.arn      # the app: files bucket, SES

  # The root filesystem is read-only; these are the only writable places. They live on
  # the task's ephemeral storage (20 GiB, included in the price) and vanish with the task.
  volume {
    name = "tmp-uploads"
  }
  volume {
    name = "tmp"
  }

  container_definitions = jsonencode([merge(local.container_hardening, {
    name      = "api"
    image     = local.api_image
    essential = true

    portMappings = [{ containerPort = 4000, protocol = "tcp" }]

    environment = [for name, value in local.api_environment : { name = name, value = value }]
    secrets = [
      { name = "DATABASE_URL", valueFrom = aws_ssm_parameter.database_url.arn },
      { name = "JWT_ACCESS_SECRET", valueFrom = aws_ssm_parameter.jwt_access_secret.arn },
    ]

    mountPoints = [
      { sourceVolume = "tmp-uploads", containerPath = "/app/server/tmp-uploads", readOnly = false },
      { sourceVolume = "tmp", containerPath = "/tmp", readOnly = false },
    ]

    healthCheck = {
      command     = ["CMD", "node", "-e", local.health_check_command]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 30
    }

    # Time between SIGTERM and SIGKILL: the server finishes open requests and closes the
    # database pool (graceful shutdown in server.js) well within this.
    stopTimeout = 30

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "api"
        # If CloudWatch is slow, drop log lines instead of blocking the app.
        "mode"            = "non-blocking"
        "max-buffer-size" = "4m"
      }
    }
  })])
}

resource "aws_ecs_service" "api" {
  name            = "${local.ecs_name}-api"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.api.arn
  desired_count   = var.api_desired_count

  launch_type      = "FARGATE"
  platform_version = "LATEST"

  # Public subnet + public IP instead of a NAT Gateway (see network.tf). The public IP is
  # only for OUTBOUND calls (ECR, S3, SES, SSM, Logs): the app security group admits
  # inbound traffic only from the ALB (which itself admits only CloudFront).
  network_configuration {
    subnets          = [for s in aws_subnet.public : s.id]
    security_groups  = [aws_security_group.app.id]
    assign_public_ip = true
  }

  # Tasks register with the ALB's target group; the ALB sends them traffic once its own
  # health check passes.
  load_balancer {
    target_group_arn = aws_lb_target_group.api.arn
    container_name   = "api"
    container_port   = 4000
  }

  # Time a new task gets to start before failed ALB health checks count against it.
  health_check_grace_period_seconds = 60

  # Rolling deploy: start the new task, wait until it's healthy, then stop the old one.
  deployment_minimum_healthy_percent = 100
  deployment_maximum_percent         = 200

  # A new version whose tasks keep failing is rolled back to the last working one
  # automatically, instead of retrying forever.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # No shell into running containers (ECS Exec): nothing to log in to.
  enable_execute_command = false
  propagate_tags         = "SERVICE"

  # `terraform apply` waits until the tasks are actually running and healthy, so a
  # broken deploy shows up as a failed apply.
  wait_for_steady_state = true

  # The permissions must exist before ECS tries to pull the image, and the target group
  # must belong to a load balancer (through the listener) before a service can use it.
  depends_on = [aws_iam_role_policy.ecs_execution, aws_lb_listener.http]
}

# ─── migrations ──────────────────────────────────────────────────────────────
# Not a service: started by hand (`aws ecs run-task`, see infra/README.md) once per deploy,
# runs `prisma migrate deploy`, exits.
resource "aws_ecs_task_definition" "migrate" {
  family                   = "${local.ecs_name}-migrate"
  requires_compatibilities = ["FARGATE"]
  track_latest             = true # see the API's
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  # No task role: migrations only talk to the database, never to AWS APIs.
  execution_role_arn = aws_iam_role.ecs_execution.arn

  volume {
    name = "tmp"
  }

  container_definitions = jsonencode([merge(local.container_hardening, {
    name      = "migrate"
    image     = local.migrate_image
    essential = true

    environment = [
      # The Prisma CLI would otherwise phone home to check for updates.
      { name = "CHECKPOINT_DISABLE", value = "1" },
    ]
    secrets = [
      { name = "DATABASE_URL", valueFrom = aws_ssm_parameter.migrate_database_url.arn },
    ]

    mountPoints = [
      { sourceVolume = "tmp", containerPath = "/tmp", readOnly = false },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "migrate"
      }
    }
  })])
}
