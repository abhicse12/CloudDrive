# Guard rails for GitHub's access to AWS, checked on a PLAN: nothing is created in AWS.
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
  target          = aws_iam_openid_connect_provider.github
  values          = { arn = "arn:aws:iam::111111111111:oidc-provider/test" }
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
  target          = aws_iam_role.api_task
  values          = { arn = "arn:aws:iam::111111111111:role/test-api-task" }
}

override_resource {
  override_during = plan
  target          = aws_iam_role.jobs_task
  values          = { arn = "arn:aws:iam::111111111111:role/test-jobs-task" }
}

override_resource {
  override_during = plan
  target          = aws_ecs_cluster.main
  values          = { arn = "arn:aws:ecs:ap-south-1:111111111111:cluster/test" }
}

override_resource {
  override_during = plan
  target          = aws_s3_bucket.spa
  values          = { arn = "arn:aws:s3:::test-spa" }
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
  target          = aws_ssm_parameter.image_tag
  values          = { arn = "arn:aws:ssm:ap-south-1:111111111111:parameter/test/image-tag" }
}

override_resource {
  override_during = plan
  target          = aws_ssm_parameter.web_version
  values          = { arn = "arn:aws:ssm:ap-south-1:111111111111:parameter/test/web-version" }
}

run "github_guard_rails" {
  command = plan

  # ─── who ───
  assert {
    condition = { for name, role in aws_iam_role.github : name => one(jsondecode(role.assume_role_policy).Statement).Condition } == {
      build = { StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = "repo:abhicse12@160418290/CloudDrive@1448315376:ref:refs/heads/main"
      } }
      deploy = { StringEquals = {
        "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        "token.actions.githubusercontent.com:sub" = "repo:abhicse12@160418290/CloudDrive@1448315376:environment:production"
      } }
    }
    error_message = "Exactly two subjects may use the roles: our main branch (build) and our production environment (deploy). No wildcards."
  }

  # ─── what ───
  assert {
    condition = alltrue([for policy in [aws_iam_role_policy.github_build.policy, aws_iam_role_policy.github_deploy.policy] :
      alltrue([for s in jsondecode(policy).Statement :
        contains(["ecr:GetAuthorizationToken", "ecs:DescribeTaskDefinition"], try(tostring(s.Action), "")) if contains(flatten([s.Resource]), "*")
      ])
    ])
    error_message = "Resource \"*\" only for the two read-only actions AWS can't limit."
  }

  assert {
    condition = alltrue([for policy in [aws_iam_role_policy.github_build.policy, aws_iam_role_policy.github_deploy.policy] :
      alltrue([for action in flatten([for s in jsondecode(policy).Statement : s.Action]) : !strcontains(action, "*")])
    ])
    error_message = "No wildcard actions."
  }

  assert {
    condition = toset([for action in flatten([for s in jsondecode(aws_iam_role_policy.github_build.policy).Statement : s.Action]) :
      split(":", action)[0]
    ]) == toset(["ecr", "ssm"])
    error_message = "The build role can push images and read the deployed versions, nothing else."
  }

  assert {
    condition = (
      [for s in jsondecode(aws_iam_role_policy.github_deploy.policy).Statement : toset(s.Resource) if s.Action == "iam:PassRole"] ==
      [toset([aws_iam_role.ecs_execution.arn, aws_iam_role.api_task.arn, aws_iam_role.jobs_task.arn])]
    )
    error_message = "The deploy role may pass only the three task roles."
  }

  assert {
    condition = (
      [for s in jsondecode(aws_iam_role_policy.github_deploy.policy).Statement : s.Resource if s.Action == "ecs:RunTask"] ==
      ["arn:aws:ecs:ap-south-1:111111111111:task-definition/clouddrive-dev-migrate:*"]
    )
    error_message = "The deploy role may start only the migration task by hand."
  }

  assert {
    condition = length([for s in jsondecode(aws_iam_role_policy.github_deploy.policy).Statement : s
      if anytrue([for action in flatten([s.Action]) : startswith(action, "iam:") && action != "iam:PassRole"])
    ]) == 0
    error_message = "GitHub must never be able to change permissions."
  }

  # ─── Terraform and the deploy workflow don't fight ───
  assert {
    condition = alltrue([for td in [aws_ecs_task_definition.api, aws_ecs_task_definition.migrate, aws_ecs_task_definition.jobs] :
      td.track_latest
    ])
    error_message = "track_latest: otherwise a Terraform apply would bring back an older version."
  }
}
