# Security groups: a firewall around each kind of resource. Rules point at OTHER groups
# instead of IP addresses ("the database accepts 5432 only from the app"), so they keep
# working when tasks get new IPs.
#
#   CloudFront ──(VPC origin, 80)──▶ alb ──4000──▶ app ──5432──▶ db
#                                           └──443──▶ AWS APIs (ECR, S3, SES, SSM, Logs)
#
# Terraform removes the default "allow all outbound" rule from groups it creates, so a
# group only has the rules written here. The ALB's one inbound rule (from CloudFront's
# VPC-origin security group) is in alb.tf.

resource "aws_security_group" "alb" {
  name        = "clouddrive-${var.environment}-alb"
  description = "Load balancer: inbound decided in the ALB step, outbound only to the API"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "clouddrive-${var.environment}-alb" }
}

resource "aws_security_group" "app" {
  name        = "clouddrive-${var.environment}-app"
  description = "API and migration tasks: inbound only from the ALB"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "clouddrive-${var.environment}-app" }
}

resource "aws_security_group" "db" {
  name        = "clouddrive-${var.environment}-db"
  description = "PostgreSQL: inbound only from the app tasks"
  vpc_id      = aws_vpc.main.id
  tags        = { Name = "clouddrive-${var.environment}-db" }
}

# ─── alb ─────────────────────────────────────────────────────────────────────
resource "aws_vpc_security_group_egress_rule" "alb_to_app" {
  security_group_id            = aws_security_group.alb.id
  description                  = "Forward requests to the API"
  ip_protocol                  = "tcp"
  from_port                    = 4000
  to_port                      = 4000
  referenced_security_group_id = aws_security_group.app.id
}

# ─── app ─────────────────────────────────────────────────────────────────────
resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  security_group_id            = aws_security_group.app.id
  description                  = "Requests from the load balancer only"
  ip_protocol                  = "tcp"
  from_port                    = 4000
  to_port                      = 4000
  referenced_security_group_id = aws_security_group.alb.id
}

# AWS APIs have no fixed IPs, so HTTPS to anywhere. (DNS to the VPC resolver and the
# AWS time service are not filtered by security groups.)
resource "aws_vpc_security_group_egress_rule" "app_https" {
  security_group_id = aws_security_group.app.id
  description       = "HTTPS to AWS APIs: ECR, S3, SES, SSM, CloudWatch Logs"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "app_to_db" {
  security_group_id            = aws_security_group.app.id
  description                  = "PostgreSQL"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.db.id
}

# ─── db ──────────────────────────────────────────────────────────────────────
# One inbound rule, no outbound rules: the database never starts a connection.
resource "aws_vpc_security_group_ingress_rule" "db_from_app" {
  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from the app tasks only"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.app.id
}
