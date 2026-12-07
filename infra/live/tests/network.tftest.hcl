# Guard rails for the network, checked on a PLAN: nothing is created in AWS.
#   terraform -chdir=infra/live test
# (Needs the AWS login: planning reads the account ID.)

variables {
  ses_sender_email = "test@example.com"
  image_tag        = "0123abc"
}

run "network_guard_rails" {
  command = plan

  assert {
    condition     = length(aws_route_table.private.route) == 0
    error_message = "The private route table must have no routes (no internet access for the database)."
  }

  assert {
    condition     = alltrue([for s in concat(values(aws_subnet.public), values(aws_subnet.private)) : !s.map_public_ip_on_launch])
    error_message = "No subnet may hand out public IPs automatically."
  }

  assert {
    condition     = length(setintersection(toset([for s in values(aws_subnet.private) : s.availability_zone]), toset([for s in values(aws_subnet.public) : s.availability_zone]))) == 2
    error_message = "Public and private subnets must cover the same two Availability Zones."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.db_from_app.cidr_ipv4 == null && aws_vpc_security_group_ingress_rule.db_from_app.cidr_ipv6 == null && aws_vpc_security_group_ingress_rule.db_from_app.from_port == 5432 && aws_vpc_security_group_ingress_rule.db_from_app.to_port == 5432
    error_message = "The database accepts only port 5432, and only from a security group (never from an IP range)."
  }

  assert {
    condition     = aws_vpc_security_group_ingress_rule.app_from_alb.cidr_ipv4 == null && aws_vpc_security_group_ingress_rule.app_from_alb.cidr_ipv6 == null && aws_vpc_security_group_ingress_rule.app_from_alb.from_port == 4000
    error_message = "The API accepts traffic only from the load balancer's security group, on port 4000."
  }

  assert {
    condition     = length(aws_default_security_group.default.ingress) == 0 && length(aws_default_security_group.default.egress) == 0
    error_message = "The VPC's default security group must have no rules."
  }
}
