# GitHub Actions → AWS without access keys.
#
# GitHub gives each workflow job a short-lived signed token that says which repository,
# branch or environment it belongs to. AWS checks the signature and that text (the
# "subject"), and hands out credentials that expire after an hour. Nothing is stored in
# GitHub.
#
#   gha-build   jobs on the main branch            → push images
#   gha-deploy  jobs in the "production" environment → deploy (after the owner's Approve)
#
# Pull requests and forks get a different subject (":pull_request"), so neither role works
# for them. Terraform itself never runs in CI: an apply needs close to admin rights, and the
# logs of a public repository are public. All of this is free.

locals {
  # Account and repository names WITH their permanent IDs: if the account were ever renamed
  # and someone else took the name, their tokens would not match. Check with:
  #   curl https://api.github.com/repos/abhicse12/CloudDrive/actions/oidc/customization/sub
  github_subject = "repo:abhicse12@160418290/CloudDrive@1448315376"

  github_roles = {
    build = {
      subject     = "${local.github_subject}:ref:refs/heads/main"
      description = "GitHub Actions on main: push CloudDrive images to ECR"
    }
    # This subject doesn't contain the branch. "Only main" comes from the environment's
    # deployment-branch rule in the GitHub settings: never remove it.
    deploy = {
      subject     = "${local.github_subject}:environment:production"
      description = "GitHub Actions, environment production: deploy CloudDrive (API, migrations, web app)"
    }
  }

  task_definition_arns = { for name in ["api", "migrate", "jobs"] :
    name => "arn:aws:ecs:${var.region}:${local.account_id}:task-definition/${local.ecs_name}-${name}:*"
  }
}

# One per AWS account. No thumbprint: AWS checks GitHub's certificate with its own trusted CAs.
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "github" {
  for_each = local.github_roles

  name        = "clouddrive-${var.environment}-gha-${each.key}"
  description = each.value.description
  # Seconds; the shortest AWS allows.
  max_session_duration = 3600

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRoleWithWebIdentity"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      # StringEquals, never StringLike: an exact match, no wildcards.
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = each.value.subject
        }
      }
    }]
  })
}

# ─── build: push images ──────────────────────────────────────────────────────
# It can't change what runs: tags are immutable, and starting an image needs the other role.
resource "aws_iam_role_policy" "github_build" {
  name = "push-images"
  role = aws_iam_role.github["build"].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # AWS offers no way to limit this one to a repository.
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*"
      },
      {
        Sid    = "PushOurImages"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:BatchGetImage",
          "ecr:CompleteLayerUpload",
          "ecr:DescribeImages",
          "ecr:DescribeImageScanFindings",
          "ecr:GetDownloadUrlForLayer",
          "ecr:InitiateLayerUpload",
          "ecr:PutImage",
          "ecr:UploadLayerPart",
        ]
        Resource = [for repo in aws_ecr_repository.this : repo.arn]
      },
      # To find out what changed since the last deploy.
      {
        Sid      = "ReadDeployedVersions"
        Effect   = "Allow"
        Action   = "ssm:GetParameters"
        Resource = [aws_ssm_parameter.image_tag.arn, aws_ssm_parameter.web_version.arn]
      },
    ]
  })
}

# ─── deploy ──────────────────────────────────────────────────────────────────
# Whoever can deploy code can make the app run anything, with the app's own access to the
# database and the files. No policy can prevent that; the Approve click and the main-only
# rule do.
resource "aws_iam_role_policy" "github_deploy" {
  name = "deploy"
  role = aws_iam_role.github["deploy"].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "CheckImageExists"
        Effect   = "Allow"
        Action   = "ecr:DescribeImages"
        Resource = [for repo in aws_ecr_repository.this : repo.arn]
      },
      # Read-only; AWS offers no way to limit it.
      {
        Sid      = "ReadTaskDefinitions"
        Effect   = "Allow"
        Action   = "ecs:DescribeTaskDefinition"
        Resource = "*"
      },
      {
        Sid      = "NewTaskDefinitionVersions"
        Effect   = "Allow"
        Action   = "ecs:RegisterTaskDefinition"
        Resource = values(local.task_definition_arns)
      },
      {
        Sid       = "TagNewTaskDefinitionVersions"
        Effect    = "Allow"
        Action    = "ecs:TagResource"
        Resource  = values(local.task_definition_arns)
        Condition = { StringEquals = { "ecs:CreateAction" = "RegisterTaskDefinition" } }
      },
      # A task definition names the roles its task gets: only these three, only for ECS.
      {
        Sid       = "PassTaskRoles"
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = [aws_iam_role.ecs_execution.arn, aws_iam_role.api_task.arn, aws_iam_role.jobs_task.arn]
        Condition = { StringEquals = { "iam:PassedToService" = "ecs-tasks.amazonaws.com" } }
      },
      {
        Sid      = "DeployApi"
        Effect   = "Allow"
        Action   = ["ecs:DescribeServices", "ecs:UpdateService"]
        Resource = "arn:aws:ecs:${var.region}:${local.account_id}:service/${local.ecs_name}/${local.ecs_name}-api"
      },
      {
        Sid       = "RunMigrations"
        Effect    = "Allow"
        Action    = "ecs:RunTask"
        Resource  = local.task_definition_arns["migrate"]
        Condition = { ArnEquals = { "ecs:cluster" = aws_ecs_cluster.main.arn } }
      },
      {
        Sid      = "WatchMigrations"
        Effect   = "Allow"
        Action   = "ecs:DescribeTasks"
        Resource = "arn:aws:ecs:${var.region}:${local.account_id}:task/${local.ecs_name}/*"
      },
      {
        Sid      = "ListWebApp"
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = aws_s3_bucket.spa.arn
      },
      {
        Sid      = "UploadWebApp"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.spa.arn}/*"
      },
      {
        Sid      = "RefreshWebAppCache"
        Effect   = "Allow"
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
        Resource = aws_cloudfront_distribution.main.arn
      },
      {
        Sid      = "DeployedVersions"
        Effect   = "Allow"
        Action   = ["ssm:GetParameters", "ssm:PutParameter"]
        Resource = [aws_ssm_parameter.image_tag.arn, aws_ssm_parameter.web_version.arn]
      },
    ]
  })
}

# ─── what is deployed right now ──────────────────────────────────────────────
# Written by the deploy workflow after a successful deploy, so Terraform only sets the first
# value (ignore_changes). The workflow compares them with the new commit to decide what to
# deploy; Terraform reads the image tag, so an apply never brings back an older version.
resource "aws_ssm_parameter" "image_tag" {
  name           = "/clouddrive/${var.environment}/deployed/image-tag"
  description    = "Git commit of the running API, jobs and migration images"
  type           = "String"
  insecure_value = coalesce(var.image_tag, "none") # "insecure" = not a secret, readable in plans

  lifecycle {
    ignore_changes = [insecure_value]
  }
}

resource "aws_ssm_parameter" "web_version" {
  name           = "/clouddrive/${var.environment}/deployed/web-version"
  description    = "Git commit of the web app in the SPA bucket"
  type           = "String"
  insecure_value = "3fea687" # uploaded by hand on 2026-12-11

  lifecycle {
    ignore_changes = [insecure_value]
  }
}
