# Background jobs: EventBridge Scheduler (AWS's alarm clock) starts a short ECS task every
# hour, from the same image as the API. It runs src/run-jobs.js once (failed uploads, old
# trash, dead sessions) and exits. The API keeps only the cleanup of its own temp folder.
#
# Cost: ~730 runs/month × ~1.5 min of Fargate + public IPv4 ≈ $0.22/month. The scheduler
# is free (14M calls/month). Nothing here alarms by itself: see "jobs-not-running" in alarms.tf.

locals {
  jobs_name = "${local.ecs_name}-jobs"
  # Built by hand, not taken from the group resource: known at plan time (tests).
  jobs_schedule_group_arn = "arn:aws:scheduler:${var.region}:${local.account_id}:schedule-group/${local.jobs_name}"
}

# ─── the task ────────────────────────────────────────────────────────────────
# What the jobs' code may do in AWS: delete user files. No reading, uploading, email.
resource "aws_iam_role" "jobs_task" {
  name               = "clouddrive-${var.environment}-jobs-task"
  description        = "CloudDrive jobs task: delete expired user files"
  assume_role_policy = data.aws_iam_policy_document.api_task_trust.json
}

resource "aws_iam_role_policy" "jobs_task" {
  name = "delete-user-files"
  role = aws_iam_role.jobs_task.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "DeleteUserFiles"
      Effect   = "Allow"
      Action   = "s3:DeleteObject"
      Resource = "${aws_s3_bucket.files.arn}/users/*"
    }]
  })
}

resource "aws_ecs_task_definition" "jobs" {
  family                   = local.jobs_name
  requires_compatibilities = ["FARGATE"]
  track_latest             = true # see the API's (ecs.tf)
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "ARM64"
  }

  execution_role_arn = aws_iam_role.ecs_execution.arn
  task_role_arn      = aws_iam_role.jobs_task.arn

  volume {
    name = "tmp"
  }

  container_definitions = jsonencode([merge(local.container_hardening, {
    name      = "jobs"
    image     = local.api_image
    essential = true
    command   = ["node", "src/run-jobs.js"]

    # The API's settings, because the code validates the same configuration at start
    # (that's also why it needs JWT_ACCESS_SECRET, which the jobs don't use).
    environment = [for name, value in local.api_environment : { name = name, value = value }]
    secrets = [
      { name = "DATABASE_URL", valueFrom = aws_ssm_parameter.database_url.arn },
      { name = "JWT_ACCESS_SECRET", valueFrom = aws_ssm_parameter.jwt_access_secret.arn },
    ]

    mountPoints = [
      { sourceVolume = "tmp", containerPath = "/tmp", readOnly = false },
    ]

    stopTimeout = 30

    # Blocking mode (the default), unlike the API: the alarm counts the success log line,
    # so that line must never be dropped.
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.ecs.name
        "awslogs-region"        = var.region
        "awslogs-stream-prefix" = "jobs"
      }
    }
  })])
}

# ─── the schedule ────────────────────────────────────────────────────────────
# The role EventBridge Scheduler wears to start the task. Only schedules in our own group
# may use it.
resource "aws_iam_role" "jobs_scheduler" {
  name        = "clouddrive-${var.environment}-jobs-scheduler"
  description = "EventBridge Scheduler: start the CloudDrive jobs task, nothing else"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "scheduler.amazonaws.com" }
      Condition = {
        StringEquals = {
          "aws:SourceAccount" = local.account_id
          "aws:SourceArn"     = local.jobs_schedule_group_arn
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "jobs_scheduler" {
  name = "run-jobs-task"
  role = aws_iam_role.jobs_scheduler.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "RunJobsTask"
        Effect = "Allow"
        Action = "ecs:RunTask"
        # With and without a version number: the schedule asks for the newest one.
        Resource = [
          "arn:aws:ecs:${var.region}:${local.account_id}:task-definition/${local.jobs_name}",
          "arn:aws:ecs:${var.region}:${local.account_id}:task-definition/${local.jobs_name}:*",
        ]
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn } }
      },
      # propagate_tags below tags the new task, which ECS checks as a separate permission.
      {
        Sid       = "TagNewTask"
        Effect    = "Allow"
        Action    = "ecs:TagResource"
        Resource  = "arn:aws:ecs:${var.region}:${local.account_id}:task/${local.ecs_name}/*"
        Condition = { StringEquals = { "ecs:CreateAction" = "RunTask" } }
      },
      # Starting a task hands it its two roles. Without this limit, whoever controls the
      # schedule could give a task any role of the account.
      {
        Sid       = "PassTaskRoles"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = [aws_iam_role.ecs_execution.arn, aws_iam_role.jobs_task.arn]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
    ]
  })
}

resource "aws_scheduler_schedule_group" "jobs" {
  name = local.jobs_name
}

resource "aws_scheduler_schedule" "jobs" {
  name        = local.jobs_name
  description = "Run the cleanup jobs once an hour"
  group_name  = aws_scheduler_schedule_group.jobs.name

  # Ten past every hour. The jobs only touch uploads older than an hour, so running more
  # often would find nothing new.
  schedule_expression = "cron(10 * * * ? *)"
  # Stopping the API (api_desired_count = 0) also pauses the jobs: the database is
  # usually stopped then too.
  state = var.api_desired_count > 0 ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.jobs_scheduler.arn

    ecs_parameters {
      # Without a version number: always the newest, so the deploy workflow doesn't have to
      # touch the schedule.
      task_definition_arn = aws_ecs_task_definition.jobs.arn_without_revision
      launch_type         = "FARGATE"
      task_count          = 1
      propagate_tags      = "TASK_DEFINITION"

      # Same placement as the API: public IP for outbound calls only (network.tf).
      network_configuration {
        subnets          = [for s in aws_subnet.public : s.id]
        security_groups  = [aws_security_group.app.id]
        assign_public_ip = true
      }
    }

    # If ECS can't START the task (a job that fails is not retried: next hour will do).
    retry_policy {
      maximum_retry_attempts       = 2
      maximum_event_age_in_seconds = 900
    }
  }

  depends_on = [aws_iam_role_policy.jobs_scheduler]
}
