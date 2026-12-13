# Guard rails for the scheduled jobs and the alarms, checked on a PLAN: nothing is created
# in AWS.
#   terraform -chdir=infra/live test
# (Why the overrides: see ecs.tftest.hcl.)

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
  target          = aws_iam_role.ecs_execution
  values          = { arn = "arn:aws:iam::111111111111:role/test-ecs-execution" }
}

override_resource {
  override_during = plan
  target          = aws_iam_role.jobs_task
  values          = { arn = "arn:aws:iam::111111111111:role/test-jobs-task" }
}

override_resource {
  override_during = plan
  target          = aws_iam_role.jobs_scheduler
  values          = { arn = "arn:aws:iam::111111111111:role/test-jobs-scheduler" }
}

override_resource {
  override_during = plan
  target          = aws_ecs_cluster.main
  values          = { arn = "arn:aws:ecs:ap-south-1:111111111111:cluster/test" }
}

override_resource {
  override_during = plan
  target          = aws_s3_bucket.files
  values          = { arn = "arn:aws:s3:::test-files" }
}

override_resource {
  override_during = plan
  target          = aws_ssm_parameter.database_url
  values          = { arn = "arn:aws:ssm:ap-south-1:111111111111:parameter/test/database-url" }
}

override_resource {
  override_during = plan
  target          = aws_ssm_parameter.jwt_access_secret
  values          = { arn = "arn:aws:ssm:ap-south-1:111111111111:parameter/test/jwt-access-secret" }
}

override_resource {
  override_during = plan
  target          = aws_cloudfront_distribution.main
  values = {
    arn         = "arn:aws:cloudfront::111111111111:distribution/ETEST"
    domain_name = "dtest.cloudfront.net"
  }
}

override_resource {
  override_during = plan
  target          = aws_sns_topic.alerts
  values          = { arn = "arn:aws:sns:ap-south-1:111111111111:test-alerts" }
}

run "jobs_guard_rails" {
  command = plan

  # ─── the code and Terraform agree ───
  assert {
    condition = (
      one(jsondecode(aws_ecs_task_definition.jobs.container_definitions)).command == ["node", "src/run-jobs.js"] &&
      fileexists("${path.module}/../../server/src/run-jobs.js")
    )
    error_message = "The jobs task runs server/src/run-jobs.js, which must exist."
  }

  assert {
    condition = (
      aws_cloudwatch_log_metric_filter.jobs_succeeded.pattern == "{ $.event = \"jobs_run_succeeded\" }" &&
      strcontains(file("${path.module}/../../server/src/jobs/runOnce.js"), "event: 'jobs_run_succeeded'")
    )
    error_message = "The metric filter must look for the exact event name that runOnce.js logs, or the alarm fires forever."
  }

  # ─── permissions ───
  assert {
    condition = (
      aws_ecs_task_definition.jobs.task_role_arn == aws_iam_role.jobs_task.arn &&
      [for s in jsondecode(aws_iam_role_policy.jobs_task.policy).Statement : [s.Action, s.Resource]] ==
      [["s3:DeleteObject", "${aws_s3_bucket.files.arn}/users/*"]]
    )
    error_message = "The jobs task may only delete objects under users/ (no reading, uploading or email)."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_iam_role_policy.jobs_scheduler.policy).Statement :
      !contains(flatten([s.Resource]), "*") && can(s.Condition)
    ])
    error_message = "Every permission of the scheduler role is limited to our resources and has a condition."
  }

  assert {
    condition = one([for s in jsondecode(aws_iam_role_policy.jobs_scheduler.policy).Statement : toset(s.Resource) if s.Action == "iam:PassRole"]) == toset([
      aws_iam_role.ecs_execution.arn, aws_iam_role.jobs_task.arn,
    ])
    error_message = "The scheduler may pass exactly the jobs task's two roles."
  }

  # ─── schedule ───
  assert {
    condition = (
      aws_scheduler_schedule.jobs.schedule_expression == "cron(10 * * * ? *)" && aws_scheduler_schedule.jobs.state == "ENABLED" &&
      one(one(aws_scheduler_schedule.jobs.target).ecs_parameters).task_count == 1
    )
    error_message = "Cost guard: one jobs task per hour (or change this test on purpose)."
  }
}

run "alarm_guard_rails" {
  command = plan

  assert {
    condition = toset(keys(aws_cloudwatch_metric_alarm.this)) == toset([
      "api-5xx", "alb-5xx", "api-down", "api-memory", "db-cpu", "db-storage", "jobs-not-running",
    ])
    error_message = "All seven alarms exist (the free tier covers ten)."
  }

  assert {
    condition = alltrue([for a in aws_cloudwatch_metric_alarm.this :
      a.actions_enabled && a.alarm_actions == toset([aws_sns_topic.alerts.arn]) && a.ok_actions == toset([aws_sns_topic.alerts.arn])
    ])
    error_message = "Every alarm emails both when it fires and when it recovers."
  }

  assert {
    condition = alltrue([for name in ["api-down", "jobs-not-running"] :
      aws_cloudwatch_metric_alarm.this[name].treat_missing_data == "breaching"
    ])
    error_message = "For \"is it alive?\" alarms, no data must count as a problem."
  }

  assert {
    condition = (
      aws_cloudwatch_metric_alarm.this["jobs-not-running"].metric_name == one(aws_cloudwatch_log_metric_filter.jobs_succeeded.metric_transformation).name &&
      aws_cloudwatch_metric_alarm.this["jobs-not-running"].namespace == one(aws_cloudwatch_log_metric_filter.jobs_succeeded.metric_transformation).namespace
    )
    error_message = "The jobs alarm must watch the metric that the log filter writes."
  }

  assert {
    condition = (
      one(aws_budgets_budget.monthly_usage.cost_types).include_credit == false && one(aws_budgets_budget.monthly_usage.cost_types).include_refund == false &&
      aws_budgets_budget.monthly_usage.limit_amount == "60"
    )
    error_message = "The budget ignores credits (they would hide the real usage)."
  }
}

# Stopping the API on purpose must not send "API down" or "jobs not running" emails.
run "paused_with_the_api" {
  command = plan
  variables { api_desired_count = 0 }

  assert {
    condition     = aws_scheduler_schedule.jobs.state == "DISABLED"
    error_message = "With the API stopped, the jobs schedule is paused."
  }

  assert {
    condition = toset([for name, a in aws_cloudwatch_metric_alarm.this : name if !a.actions_enabled]) == toset([
      "alb-5xx", "api-down", "jobs-not-running",
    ])
    error_message = "With the API stopped, exactly the alarms about the API being away are muted."
  }
}
