# Guard rails for the ECS tasks and their permissions, checked on a PLAN: nothing is
# created in AWS.
#   terraform -chdir=infra/live test
#
# A plan from empty state doesn't know ARNs and repository URLs yet, so the container
# definitions and the execution policy would be "unknown" and couldn't be checked. The
# overrides below give those resources fake, DISTINCT values: the asserts can then prove,
# for example, that the API reads the API's DATABASE_URL and the migration the migration's.

mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  ses_sender_email = "test@example.com"
  image_tag        = "0123abc"
}

override_resource {
  override_during = plan
  target          = aws_ecr_repository.this
  values = {
    arn            = "arn:aws:ecr:ap-south-1:111111111111:repository/test"
    repository_url = "111111111111.dkr.ecr.ap-south-1.amazonaws.com/test"
  }
}

override_resource {
  override_during = plan
  target          = aws_iam_role.api_task
  values          = { arn = "arn:aws:iam::111111111111:role/test-api-task" }
}

override_resource {
  override_during = plan
  target          = aws_iam_role.ecs_execution
  values          = { arn = "arn:aws:iam::111111111111:role/test-ecs-execution" }
}

override_resource {
  override_during = plan
  target          = aws_cloudwatch_log_group.ecs
  values          = { arn = "arn:aws:logs:ap-south-1:111111111111:log-group:/ecs/test" }
}

override_resource {
  override_during = plan
  target          = aws_ssm_parameter.database_url
  values          = { arn = "arn:aws:ssm:ap-south-1:111111111111:parameter/test/database-url" }
}

override_resource {
  override_during = plan
  target          = aws_ssm_parameter.migrate_database_url
  values          = { arn = "arn:aws:ssm:ap-south-1:111111111111:parameter/test/migrate-database-url" }
}

override_resource {
  override_during = plan
  target          = aws_ssm_parameter.jwt_access_secret
  values          = { arn = "arn:aws:ssm:ap-south-1:111111111111:parameter/test/jwt-access-secret" }
}

# The app URL comes from the distribution's domain, unknown in a plan from empty state.
override_resource {
  override_during = plan
  target          = aws_cloudfront_distribution.main
  values = {
    arn         = "arn:aws:cloudfront::111111111111:distribution/ETEST"
    domain_name = "dtest.cloudfront.net"
  }
}

run "ecs_guard_rails" {
  command = plan

  # ─── cost ───
  assert {
    condition = alltrue([for td in [aws_ecs_task_definition.api, aws_ecs_task_definition.migrate, aws_ecs_task_definition.jobs] :
      td.cpu == "256" && td.memory == "512" && one(td.runtime_platform).cpu_architecture == "ARM64"
    ])
    error_message = "Cost guard: all tasks are ARM64 with 0.25 vCPU / 0.5 GB (or change this test on purpose)."
  }

  assert {
    condition     = one([for s in aws_ecs_cluster.main.setting : s.value if s.name == "containerInsights"]) == "disabled" && aws_cloudwatch_log_group.ecs.retention_in_days == 7
    error_message = "Cost guard: Container Insights off, logs kept 7 days."
  }

  # ─── containers ───
  assert {
    condition = alltrue([for td in [aws_ecs_task_definition.api, aws_ecs_task_definition.migrate, aws_ecs_task_definition.jobs] :
      alltrue([for c in jsondecode(td.container_definitions) :
        c.readonlyRootFilesystem == true && c.privileged == false && c.user == "node" &&
        c.linuxParameters.capabilities.drop == ["ALL"] && length(c.linuxParameters.capabilities.add) == 0
      ])
    ])
    error_message = "Every container: read-only root filesystem, non-root user, not privileged, all Linux capabilities dropped."
  }

  assert {
    condition = alltrue([for td in [aws_ecs_task_definition.api, aws_ecs_task_definition.migrate, aws_ecs_task_definition.jobs] :
      alltrue([for c in jsondecode(td.container_definitions) :
        endswith(c.image, ":${var.image_tag}") && length(regexall(":latest$", c.image)) == 0
      ])
    ])
    error_message = "Images are referenced by commit SHA, never by :latest."
  }

  # ─── secrets ───
  assert {
    condition = alltrue([for td in [aws_ecs_task_definition.api, aws_ecs_task_definition.migrate, aws_ecs_task_definition.jobs] :
      alltrue([for c in jsondecode(td.container_definitions) :
        length(setintersection(
          toset([for e in c.environment : e.name]),
          toset(["DATABASE_URL", "JWT_ACCESS_SECRET", "STORAGE_SIGNING_SECRET", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"])
        )) == 0
      ])
    ])
    error_message = "Secrets must come from SSM (`secrets`), never as plain `environment` values."
  }

  assert {
    condition = (
      { for s in one(jsondecode(aws_ecs_task_definition.api.container_definitions)).secrets : s.name => s.valueFrom } ==
      { DATABASE_URL = aws_ssm_parameter.database_url.arn, JWT_ACCESS_SECRET = aws_ssm_parameter.jwt_access_secret.arn }
    )
    error_message = "The API gets exactly DATABASE_URL (the API's verify-full URL) and JWT_ACCESS_SECRET from SSM."
  }

  assert {
    condition = (
      { for s in one(jsondecode(aws_ecs_task_definition.migrate.container_definitions)).secrets : s.name => s.valueFrom } ==
      { DATABASE_URL = aws_ssm_parameter.migrate_database_url.arn }
    )
    error_message = "The migration gets only its own DATABASE_URL (sslaccept=strict format); the verify-full one is silently unverified there."
  }

  assert {
    condition     = aws_ssm_parameter.jwt_access_secret.type == "SecureString" && aws_ssm_parameter.jwt_access_secret.value_wo_version == 1
    error_message = "JWT_ACCESS_SECRET must be a SecureString written through value_wo (nothing in state)."
  }

  # ─── production settings ───
  assert {
    condition = (
      { for e in one(jsondecode(aws_ecs_task_definition.api.container_definitions)).environment : e.name => e.value
      if contains(["NODE_ENV", "COOKIE_SECURE", "STORAGE_DRIVER", "EMAIL_PROVIDER", "TRUST_PROXY", "JOBS_ENABLED"], e.name) } ==
      { NODE_ENV = "production", COOKIE_SECURE = "true", STORAGE_DRIVER = "s3", EMAIL_PROVIDER = "ses", TRUST_PROXY = "2", JOBS_ENABLED = "false" }
    )
    error_message = "The API runs with production settings: S3, SES, secure cookies, two trusted proxies (CloudFront + ALB), shared jobs left to the scheduled task."
  }

  # ─── permissions ───
  assert {
    condition     = aws_ecs_task_definition.migrate.task_role_arn == null && aws_ecs_task_definition.api.task_role_arn == aws_iam_role.api_task.arn
    error_message = "Only the API has a task role; the migration task has none (it never calls AWS APIs)."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_role_policy.ecs_execution.policy).Statement :
      s.Action == "ecr:GetAuthorizationToken" if s.Resource == "*"
    ])
    error_message = "The execution role may use Resource \"*\" only for ecr:GetAuthorizationToken."
  }

  assert {
    condition = toset(flatten([for s in jsondecode(aws_iam_role_policy.ecs_execution.policy).Statement : s.Resource if s.Sid == "ReadOurSecrets"])) == toset([
      aws_ssm_parameter.database_url.arn, aws_ssm_parameter.migrate_database_url.arn, aws_ssm_parameter.jwt_access_secret.arn,
    ])
    error_message = "The execution role may read exactly our three SSM parameters, nothing else."
  }

  # ─── service ───
  assert {
    condition = (
      aws_ecs_service.api.launch_type == "FARGATE" && aws_ecs_service.api.enable_execute_command == false &&
      one(aws_ecs_service.api.deployment_circuit_breaker).enable && one(aws_ecs_service.api.deployment_circuit_breaker).rollback
    )
    error_message = "The service: Fargate, no ECS Exec, failed deploys roll back automatically."
  }
}

# The cost guard on the task count, checked through the variable's validation.
run "desired_count_cost_guard" {
  command = plan
  variables { api_desired_count = 5 }
  expect_failures = [var.api_desired_count]
}

run "image_tag_must_be_a_sha" {
  command = plan
  variables { image_tag = "latest" }
  expect_failures = [var.image_tag]
}
