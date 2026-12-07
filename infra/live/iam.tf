# The TASK role: what the API's own code may do in AWS (the ECS task wears this role and
# gets short-lived credentials; no access keys exist). Not to be confused with the
# EXECUTION role (ECS step): what ECS itself needs to start the container.

# Trust policy: WHO may wear the role. Only ECS tasks, and only ones in this account
# (stops another account's task from using it, the "confused deputy" problem).
data "aws_iam_policy_document" "api_task_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "api_task" {
  name               = "clouddrive-${var.environment}-api-task"
  description        = "CloudDrive API task: user files in the files bucket, email from the verified sender"
  assume_role_policy = data.aws_iam_policy_document.api_task_trust.json
}

# Permission policy: WHAT the role may do. Least privilege.
data "aws_iam_policy_document" "api_task_files" {
  # Objects: only under users/ in the files bucket.
  # (PutObject also covers the multipart create/upload-part/complete calls.)
  statement {
    sid    = "UserFiles"
    effect = "Allow"
    actions = [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:AbortMultipartUpload",
    ]
    resources = ["${aws_s3_bucket.files.arn}/users/*"]
  }

  # The bucket itself: HeadBucket (readiness check) needs it, and without it S3 answers
  # 403 instead of 404 for a missing key.
  statement {
    sid       = "FilesBucket"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.files.arn]
  }

  # Email: send only through our verified identity, and only with it as the From
  # address. The app can't send as anyone else.
  statement {
    sid       = "SendEmail"
    effect    = "Allow"
    actions   = ["ses:SendEmail"]
    resources = [aws_sesv2_email_identity.sender.arn]

    condition {
      test     = "StringEquals"
      variable = "ses:FromAddress"
      values   = [var.ses_sender_email]
    }
  }
}

resource "aws_iam_role_policy" "api_task_files" {
  name   = "files-bucket"
  role   = aws_iam_role.api_task.id
  policy = data.aws_iam_policy_document.api_task_files.json
}

# ─── ECS execution role ──────────────────────────────────────────────────────
# What ECS ITSELF needs to start our containers: pull the images, write the logs, and
# read the secrets it injects as environment variables. The app's code never gets these
# credentials. (AWS's managed AmazonECSTaskExecutionRolePolicy allows ECR pulls and log
# writes on EVERY repository and log group; this one is limited to ours.)
data "aws_iam_policy_document" "ecs_execution_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:ecs:${var.region}:${local.account_id}:*"]
    }
  }
}

resource "aws_iam_role" "ecs_execution" {
  name               = "clouddrive-${var.environment}-ecs-execution"
  description        = "ECS starts CloudDrive tasks: pull our images, write our logs, read our secrets"
  assume_role_policy = data.aws_iam_policy_document.ecs_execution_trust.json
}

# Written with jsonencode rather than a policy-document data source: a data source that
# depends on resources not created yet is only read during apply, so the plan (and
# tests/ecs.tftest.hcl) couldn't see this policy.
resource "aws_iam_role_policy" "ecs_execution" {
  name = "start-clouddrive-tasks"
  role = aws_iam_role.ecs_execution.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # The login token for the registry. AWS offers no way to scope this one to a repository.
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "PullOurImages"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:GetDownloadUrlForLayer",
          "ecr:BatchGetImage",
        ]
        Resource = [for repo in aws_ecr_repository.this : repo.arn]
      },
      {
        Sid      = "WriteOurLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.ecs.arn}:*"
      },
      # Only the three parameters the task definitions reference. They are encrypted with
      # the AWS-managed aws/ssm key, which needs no extra kms:Decrypt permission.
      {
        Sid    = "ReadOurSecrets"
        Effect = "Allow"
        Action = "ssm:GetParameters"
        Resource = [
          aws_ssm_parameter.database_url.arn,
          aws_ssm_parameter.migrate_database_url.arn,
          aws_ssm_parameter.jwt_access_secret.arn,
        ]
      },
    ]
  })
}
