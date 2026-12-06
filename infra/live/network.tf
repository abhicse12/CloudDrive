# Network: one VPC, two Availability Zones (the ALB and the RDS subnet group require two),
# public subnets for the ALB and the API task, private subnets for the database.
#
# No NAT Gateway (~$40/month): the API task runs in a PUBLIC subnet with a public IP,
# and its security group admits traffic only from the ALB. Production designs usually
# put tasks in private subnets behind a NAT; this is the cost-saving trade-off.

locals {
  vpc_cidr = "10.20.0.0/16"
  azs      = ["${var.region}a", "${var.region}b"]

  public_subnets  = { for i, az in local.azs : az => cidrsubnet(local.vpc_cidr, 8, i) }      # 10.20.0.0/24, 10.20.1.0/24
  private_subnets = { for i, az in local.azs : az => cidrsubnet(local.vpc_cidr, 8, 10 + i) } # 10.20.10.0/24, 10.20.11.0/24
}

resource "aws_vpc" "main" {
  cidr_block = local.vpc_cidr

  # Both needed for AWS-provided DNS names (e.g. the RDS endpoint) to resolve inside the VPC.
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "clouddrive-${var.environment}" }
}

# The VPC's door to the internet (free).
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "clouddrive-${var.environment}" }
}

resource "aws_subnet" "public" {
  for_each = local.public_subnets

  vpc_id            = aws_vpc.main.id
  availability_zone = each.key
  cidr_block        = each.value
  # No automatic public IPs: ECS assigns one to the task explicitly, nothing else gets one.
  map_public_ip_on_launch = false

  tags = { Name = "clouddrive-${var.environment}-public-${each.key}", Tier = "public" }
}

resource "aws_subnet" "private" {
  for_each = local.private_subnets

  vpc_id                  = aws_vpc.main.id
  availability_zone       = each.key
  cidr_block              = each.value
  map_public_ip_on_launch = false

  tags = { Name = "clouddrive-${var.environment}-private-${each.key}", Tier = "private" }
}

# Public subnets: everything that isn't inside the VPC goes to the internet gateway.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "clouddrive-${var.environment}-public" }
}

# Private subnets: NO route to the internet, on purpose (the database never needs one).
# `route = []` makes Terraform enforce that: a route added by hand would be removed on
# the next apply. (The VPC-local route and the S3 endpoint route are managed by AWS.)
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.main.id
  route  = []

  tags = { Name = "clouddrive-${var.environment}-private" }
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  for_each       = aws_subnet.private
  subnet_id      = each.value.id
  route_table_id = aws_route_table.private.id
}

# S3 traffic stays inside AWS instead of crossing the internet. Gateway endpoints for S3
# are free (unlike interface endpoints, ~$8/month each per AZ).
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.public.id, aws_route_table.private.id]

  tags = { Name = "clouddrive-${var.environment}-s3" }
}

# Every VPC comes with a "default" security group that lets its members talk to each
# other freely. Take over that group and remove all its rules, so nothing placed in it
# by mistake gets any access.
resource "aws_default_security_group" "default" {
  vpc_id  = aws_vpc.main.id
  ingress = []
  egress  = []
  tags    = { Name = "clouddrive-${var.environment}-default-locked" }
}
