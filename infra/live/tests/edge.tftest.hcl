# Guard rails for the public edge (CloudFront → internal ALB → API, and the React app's
# bucket), checked on a PLAN: nothing is created in AWS.
#   terraform -chdir=infra/live test
#
# Values only known after apply (ARNs, the distribution's domain, the security group
# CloudFront creates for its VPC origin) get fake, distinct values below.

mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  ses_sender_email = "test@example.com"
  image_tag        = "0123abc"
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
  target          = aws_cloudfront_function.spa_routing
  values          = { arn = "arn:aws:cloudfront::111111111111:function/test-spa-routing" }
}

override_resource {
  override_during = plan
  target          = aws_s3_bucket.spa
  values          = { arn = "arn:aws:s3:::test-spa", id = "test-spa" }
}

override_resource {
  override_during = plan
  target          = aws_cloudfront_response_headers_policy.pages["app"]
  values          = { id = "test-headers-app" }
}

override_resource {
  override_during = plan
  target          = aws_cloudfront_response_headers_policy.pages["share"]
  values          = { id = "test-headers-share" }
}

# The task definition (for APP_URL / CORS_ORIGINS) needs the same known values as in
# ecs.tftest.hcl.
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

override_resource {
  override_during = plan
  target          = aws_lb_target_group.api
  values          = { arn = "arn:aws:elasticloadbalancing:ap-south-1:111111111111:targetgroup/test/1" }
}

run "edge_guard_rails" {
  command = plan

  # ─── load balancer ───
  assert {
    condition     = aws_lb.api.internal == true && aws_lb.api.drop_invalid_header_fields == true
    error_message = "The ALB must be internal (reached only through CloudFront) and drop malformed headers."
  }

  assert {
    condition     = alltrue([for l in aws_lb.api.access_logs : !l.enabled])
    error_message = "ALB access logs stay off: they would record share tokens (/s/<token>)."
  }

  # (The referenced group's ID is only read during apply; checked after apply instead.)
  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.alb_from_cloudfront.cidr_ipv4 == null &&
      aws_vpc_security_group_ingress_rule.alb_from_cloudfront.cidr_ipv6 == null &&
      aws_vpc_security_group_ingress_rule.alb_from_cloudfront.prefix_list_id == null &&
      aws_vpc_security_group_ingress_rule.alb_from_cloudfront.from_port == 80 && aws_vpc_security_group_ingress_rule.alb_from_cloudfront.to_port == 80
    )
    error_message = "The ALB accepts port 80 from a security group (CloudFront's VPC origin) only, never from an IP range."
  }

  assert {
    condition = (
      aws_lb_target_group.api.target_type == "ip" && aws_lb_target_group.api.port == 4000 &&
      one(aws_lb_target_group.api.health_check).path == "/api/health"
    )
    error_message = "Target group: Fargate task IPs on port 4000, health-checked on /api/health (liveness, not /ready)."
  }

  assert {
    condition = (
      one(aws_ecs_service.api.load_balancer).target_group_arn == aws_lb_target_group.api.arn &&
      one(aws_ecs_service.api.load_balancer).container_name == "api" &&
      one(aws_ecs_service.api.load_balancer).container_port == 4000
    )
    error_message = "The API service registers its container's port 4000 with the ALB's target group."
  }

  # ─── CloudFront ───
  assert {
    condition = alltrue(concat(
      [aws_cloudfront_distribution.main.default_cache_behavior[0].viewer_protocol_policy != "allow-all"],
      [for b in aws_cloudfront_distribution.main.ordered_cache_behavior : b.viewer_protocol_policy != "allow-all"],
    ))
    error_message = "Every path is HTTPS only (redirect or https-only), never plain HTTP."
  }

  # HTTP/3 swallowed early API responses (a 401/413/429 sent before the upload body was
  # read): uploads hung forever. See the comment on http_version in cloudfront.tf.
  assert {
    condition     = aws_cloudfront_distribution.main.http_version == "http2"
    error_message = "CloudFront must serve HTTP/2 only: over HTTP/3, early responses to uploads never reached the browser."
  }

  assert {
    condition = alltrue([for b in aws_cloudfront_distribution.main.ordered_cache_behavior :
      b.target_origin_id == "api" &&
      b.viewer_protocol_policy == "https-only" &&
      b.cache_policy_id == data.aws_cloudfront_cache_policy.caching_disabled.id &&
      b.origin_request_policy_id == data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id
      if b.path_pattern == "/api/*"
    ]) && length([for b in aws_cloudfront_distribution.main.ordered_cache_behavior : b if b.path_pattern == "/api/*"]) == 1
    error_message = "/api/* goes to the ALB, is never cached (responses are per user), and forwards cookies and headers."
  }

  assert {
    condition = alltrue([for o in aws_cloudfront_distribution.main.origin :
      length(o.vpc_origin_config) == 1 && length(o.custom_origin_config) == 0 if o.origin_id == "api"
    ])
    error_message = "The API origin is reached through the VPC origin, never as a public custom origin."
  }

  assert {
    condition     = length(aws_cloudfront_distribution.main.logging_config) == 0
    error_message = "CloudFront access logs stay off: they would record share tokens (/s/<token>)."
  }

  assert {
    condition = alltrue(concat(
      [for f in aws_cloudfront_distribution.main.default_cache_behavior[0].function_association : f.function_arn == aws_cloudfront_function.spa_routing.arn],
      [for b in aws_cloudfront_distribution.main.ordered_cache_behavior : length(b.function_association) == 1 if b.path_pattern == "/s/*"],
    )) && length(aws_cloudfront_distribution.main.custom_error_response) == 0
    error_message = "App routes use the SPA routing function; no custom error responses (they would turn API 404s into HTML)."
  }

  # ─── security headers ───
  assert {
    condition = (
      one(one(aws_cloudfront_response_headers_policy.pages["share"].security_headers_config).referrer_policy).referrer_policy == "no-referrer" &&
      alltrue([for b in aws_cloudfront_distribution.main.ordered_cache_behavior : b.response_headers_policy_id == aws_cloudfront_response_headers_policy.pages["share"].id if b.path_pattern == "/s/*"])
    )
    error_message = "Share pages (/s/*) are sent with Referrer-Policy: no-referrer, so the token never leaks to other sites."
  }

  assert {
    condition = alltrue([for p in aws_cloudfront_response_headers_policy.pages :
      one(one(p.security_headers_config).frame_options).frame_option == "DENY" &&
      one(one(p.security_headers_config).strict_transport_security).access_control_max_age_sec >= 31536000 &&
      one(one(p.security_headers_config).content_type_options).override
    ])
    error_message = "Every page: no framing, HSTS for at least a year, nosniff."
  }

  assert {
    # try(): a missing CSP block fails here as an assertion, not as an "Invalid index" error.
    condition = alltrue([for p in aws_cloudfront_response_headers_policy.pages : try(
      one(p.security_headers_config).content_security_policy[0].override == true &&
      strcontains(one(p.security_headers_config).content_security_policy[0].content_security_policy, "object-src 'none'") &&
      strcontains(one(p.security_headers_config).content_security_policy[0].content_security_policy, "frame-ancestors 'none'") &&
      can(regex("script-src 'self' 'sha256-[A-Za-z0-9+/]{43}='(;|$)", one(p.security_headers_config).content_security_policy[0].content_security_policy)) &&
      !strcontains(one(p.security_headers_config).content_security_policy[0].content_security_policy, "unsafe-inline") &&
      !strcontains(one(p.security_headers_config).content_security_policy[0].content_security_policy, "unsafe-eval"),
      false
    )])
    error_message = "CSP is ENFORCED on every page: scripts only from our origin plus the one hashed inline script; no unsafe-inline/eval, no plugins, no framing."
  }

  # Report-only is gone: an old Report-Only header next to the real one would only confuse.
  assert {
    condition = alltrue([for p in aws_cloudfront_response_headers_policy.pages :
      alltrue([for c in p.custom_headers_config : alltrue([for h in c.items :
        lower(h.header) != "content-security-policy-report-only"
      ])])
    ])
    error_message = "No Content-Security-Policy-Report-Only header: the CSP is enforced."
  }

  # ─── React app bucket ───
  assert {
    condition = (
      aws_s3_bucket_public_access_block.spa.block_public_acls && aws_s3_bucket_public_access_block.spa.block_public_policy &&
      aws_s3_bucket_public_access_block.spa.ignore_public_acls && aws_s3_bucket_public_access_block.spa.restrict_public_buckets
    )
    error_message = "The React app's bucket is private (all four Block Public Access settings)."
  }

  assert {
    condition = alltrue([for s in jsondecode(aws_s3_bucket_policy.spa.policy).Statement :
      s.Principal == { Service = "cloudfront.amazonaws.com" } && s.Action == "s3:GetObject" &&
      try(s.Condition.StringEquals["AWS:SourceArn"], null) == aws_cloudfront_distribution.main.arn
      if s.Effect == "Allow"
    ])
    error_message = "Only OUR CloudFront distribution may read the app's bucket (GetObject, matched by its ARN)."
  }

  # ─── the app's origin ───
  assert {
    condition = (
      { for e in one(jsondecode(aws_ecs_task_definition.api.container_definitions)).environment : e.name => e.value if contains(["APP_URL", "CORS_ORIGINS"], e.name) } ==
      { APP_URL = "https://dtest.cloudfront.net", CORS_ORIGINS = "https://dtest.cloudfront.net" }
    )
    error_message = "APP_URL and CORS_ORIGINS are exactly the CloudFront URL (no localhost in production)."
  }

  assert {
    condition     = one(aws_s3_bucket_cors_configuration.files.cors_rule).allowed_origins == toset(["https://dtest.cloudfront.net"])
    error_message = "The files bucket allows the preview's fetch() from the CloudFront URL only."
  }
}
