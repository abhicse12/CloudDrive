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
