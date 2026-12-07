# Application Load Balancer in front of the API tasks.
#
# INTERNAL: it lives in the private subnets and has no public address. Only CloudFront
# reaches it, through a "VPC origin" (cloudfront.tf). Compared to a public ALB this saves
# its two public IPv4 addresses (~$7.30/month) and leaves nothing to attack directly.
#
# Cost: $0.0239/hour (~$17.45/month) + $0.008 per LCU-hour (traffic units; tiny here).
# It can't be stopped: when idle for long, remove it (infra/README.md, teardown).
#
# HTTP only: CloudFront → ALB travels inside AWS's network. HTTPS on this hop needs a
# certificate for a domain we own (custom domain step).

resource "aws_lb" "api" {
  name               = "clouddrive-${var.environment}-api"
  internal           = true
  load_balancer_type = "application"
  subnets            = [for s in aws_subnet.private : s.id]
  security_groups    = [aws_security_group.alb.id]

  # Requests with malformed header names are dropped instead of passed to the app.
  drop_invalid_header_fields = true

  # Long uploads: the connection may sit idle while a large file is copied to S3.
  idle_timeout = 120

  # DEV ONLY: lets `terraform destroy` remove it.
  enable_deletion_protection = false

  # Access logs stay off: they would record share tokens in /s/<token> URLs (§0.6).
}

# The tasks register themselves here by IP (Fargate's awsvpc mode).
resource "aws_lb_target_group" "api" {
  name        = "clouddrive-${var.environment}-api"
  target_type = "ip"
  protocol    = "HTTP"
  port        = 4000
  vpc_id      = aws_vpc.main.id

  # On deploy, give in-flight requests 30 s to finish before the old task is removed.
  deregistration_delay = 30

  # Liveness, not /ready: if the database blipped, /ready would fail on EVERY task at
  # once and the ALB would have nothing healthy to send traffic to.
  health_check {
    path                = "/api/health"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.api.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.api.arn
  }
}

# CloudFront creates this security group in our VPC when the VPC origin is created; its
# network interfaces carry the requests to the ALB. The ALB accepts port 80 from that
# group only.
data "aws_security_group" "cloudfront_vpc_origins" {
  vpc_id = aws_vpc.main.id
  name   = "CloudFront-VPCOrigins-Service-SG"

  depends_on = [aws_cloudfront_vpc_origin.api]
}

resource "aws_vpc_security_group_ingress_rule" "alb_from_cloudfront" {
  security_group_id            = aws_security_group.alb.id
  description                  = "HTTP from CloudFront (VPC origin) only"
  ip_protocol                  = "tcp"
  from_port                    = 80
  to_port                      = 80
  referenced_security_group_id = data.aws_security_group.cloudfront_vpc_origins.id
}
