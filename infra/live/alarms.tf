# Alarms: CloudWatch watches the metrics, SNS emails the owner when something breaks AND
# when it recovers. A monthly budget watches the bill.
#
# Cost: $0 within the always-free tier (10 alarms, 10 custom metrics, 1000 emails/month),
# otherwise ~$1/month.

# ─── where alerts go ─────────────────────────────────────────────────────────
# Not encrypted with a KMS key: CloudWatch can't publish through the free AWS-managed one
# (alarms would fail silently), and a key of our own costs $1/month. Messages hold metric
# names and numbers, no user data.
resource "aws_sns_topic" "alerts" {
  name = "clouddrive-${var.environment}-alerts"
}

resource "aws_sns_topic_policy" "alerts" {
  arn = aws_sns_topic.alerts.arn

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "OurAlarmsOnly"
      Effect    = "Allow"
      Action    = "sns:Publish"
      Principal = { Service = "cloudwatch.amazonaws.com" }
      Resource  = aws_sns_topic.alerts.arn
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:cloudwatch:${var.region}:${local.account_id}:alarm:*" }
      }
    }]
  })
}

# AWS emails a confirmation link first; nothing is delivered until it's clicked.
resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.ses_sender_email
}

# ─── "the jobs ran" as a metric ──────────────────────────────────────────────
# Counts the log line server/src/jobs/runOnce.js writes after a fully successful run.
resource "aws_cloudwatch_log_metric_filter" "jobs_succeeded" {
  name           = "clouddrive-${var.environment}-jobs-succeeded"
  log_group_name = aws_cloudwatch_log_group.ecs.name
  pattern        = "{ $.event = \"jobs_run_succeeded\" }"

  metric_transformation {
    namespace = local.metrics_namespace
    name      = "JobsRunSucceeded"
    value     = "1"
  }
}

# ─── alarms ──────────────────────────────────────────────────────────────────
locals {
  metrics_namespace = "CloudDrive/${var.environment}"
  api_running       = var.api_desired_count > 0

  alb_dimension = { LoadBalancer = aws_lb.api.arn_suffix }
  api_dimensions = {
    LoadBalancer = aws_lb.api.arn_suffix
    TargetGroup  = aws_lb_target_group.api.arn_suffix
  }
  rds_dimension = { DBInstanceIdentifier = aws_db_instance.main.identifier }

  # periods × period (seconds) = how long the problem must last before an email.
  # missing: what no data means. "breaching" = silence is itself the problem.
  # enabled: false pauses the emails while the API is stopped on purpose.
  alarms = {
    "api-5xx" = {
      description = "The API answered 5 or more requests with a 5xx error in 5 minutes. Look in the API logs."
      namespace   = "AWS/ApplicationELB", metric = "HTTPCode_Target_5XX_Count", dimensions = local.api_dimensions
      statistic   = "Sum", comparison = "GreaterThanOrEqualToThreshold", threshold = 5
      period      = 300, periods = 1, missing = "notBreaching", enabled = true
    }
    "alb-5xx" = {
      description = "The load balancer itself answered 5xx (502/503/504) 5 or more times in 5 minutes: the API is down or too slow."
      namespace   = "AWS/ApplicationELB", metric = "HTTPCode_ELB_5XX_Count", dimensions = local.alb_dimension
      statistic   = "Sum", comparison = "GreaterThanOrEqualToThreshold", threshold = 5
      period      = 300, periods = 1, missing = "notBreaching", enabled = local.api_running
    }
    # Maximum, not Minimum: the metric combines both zones, and the single task is in one.
    "api-down" = {
      description = "No healthy API task for 3 minutes. Look at the ECS service events and the API logs."
      namespace   = "AWS/ApplicationELB", metric = "HealthyHostCount", dimensions = local.api_dimensions
      statistic   = "Maximum", comparison = "LessThanThreshold", threshold = 1
      period      = 60, periods = 3, missing = "breaching", enabled = local.api_running
    }
    "api-memory" = {
      description = "The API uses over 85% of its memory for 15 minutes; at 100% the task is killed and restarted."
      namespace   = "AWS/ECS", metric = "MemoryUtilization"
      dimensions  = { ClusterName = aws_ecs_cluster.main.name, ServiceName = aws_ecs_service.api.name }
      statistic   = "Average", comparison = "GreaterThanThreshold", threshold = 85
      period      = 300, periods = 3, missing = "notBreaching", enabled = true
    }
    "db-cpu" = {
      description = "Database CPU over 80% for 15 minutes. t4g instances also bill extra for sustained CPU."
      namespace   = "AWS/RDS", metric = "CPUUtilization", dimensions = local.rds_dimension
      statistic   = "Average", comparison = "GreaterThanThreshold", threshold = 80
      period      = 300, periods = 3, missing = "notBreaching", enabled = true
    }
    "db-storage" = {
      description = "Under 4 GB of the database's 20 GB disk is left. A full disk stops the database (auto-scaling is off)."
      namespace   = "AWS/RDS", metric = "FreeStorageSpace", dimensions = local.rds_dimension
      statistic   = "Average", comparison = "LessThanThreshold", threshold = 4 * 1024 * 1024 * 1024
      period      = 300, periods = 3, missing = "notBreaching", enabled = true
    }
    # A "dead man's switch": alarms on missing SUCCESS, so it also catches a task that
    # never started, crashed, or has no schedule any more.
    "jobs-not-running" = {
      description = "No successful background jobs run for 3 hours. Look in the log streams that start with jobs/, then at the schedule."
      namespace   = local.metrics_namespace, metric = "JobsRunSucceeded", dimensions = {}
      statistic   = "Sum", comparison = "LessThanThreshold", threshold = 1
      period      = 3600, periods = 3, missing = "breaching", enabled = local.api_running
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "this" {
  for_each = local.alarms

  alarm_name        = "clouddrive-${var.environment}-${each.key}"
  alarm_description = each.value.description

  namespace           = each.value.namespace
  metric_name         = each.value.metric
  dimensions          = each.value.dimensions
  statistic           = each.value.statistic
  comparison_operator = each.value.comparison
  threshold           = each.value.threshold
  period              = each.value.period
  evaluation_periods  = each.value.periods
  datapoints_to_alarm = each.value.periods
  treat_missing_data  = each.value.missing

  actions_enabled = each.value.enabled
  alarm_actions   = [aws_sns_topic.alerts.arn]
  ok_actions      = [aws_sns_topic.alerts.arn] # "recovered" emails
}

# ─── the bill ────────────────────────────────────────────────────────────────
# Normal usage is ~$45/month. Credits and refunds are left out on purpose: with them the
# cost shows as ~$0 until the credits are gone, and the budget would never alert.
# Account-wide, not only this stack: a forgotten resource elsewhere costs money too.
# Emails go out directly (no SNS); budgets have no "recovered" message.
resource "aws_budgets_budget" "monthly_usage" {
  name         = "clouddrive-${var.environment}-monthly-usage"
  budget_type  = "COST"
  time_unit    = "MONTHLY"
  limit_amount = "60"
  limit_unit   = "USD"

  cost_types {
    include_credit = false
    include_refund = false
  }

  notification {
    notification_type          = "ACTUAL"
    comparison_operator        = "GREATER_THAN"
    threshold                  = 85 # $51
    threshold_type             = "PERCENTAGE"
    subscriber_email_addresses = [var.ses_sender_email]
  }

  notification {
    notification_type          = "FORECASTED"
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    subscriber_email_addresses = [var.ses_sender_email]
  }
}
