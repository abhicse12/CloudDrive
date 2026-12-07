# PostgreSQL 17 on RDS: the smallest instance, one AZ, in the private subnets, reachable
# only from the app security group. ~$0.021/hour while running (~$15.33/month) plus
# 20 GB gp3 storage ($2.62/month, also billed while stopped).
#
# The password never touches Terraform state or plans:
#   - it's an EPHEMERAL value (generated during apply, kept only in memory);
#   - RDS receives it through a WRITE-ONLY argument (password_wo);
#   - the two connection URLs (API and migrations) go to SSM Parameter Store, also
#     write-only (value_wo).
# All three are written only when db_password_version changes, in ONE apply (an ephemeral
# value is generated once per apply). To rotate the password, bump the version and apply,
# then restart the tasks so they read the new URLs. Never recreate just one parameter on
# its own: it would get a fresh password that the database doesn't know.

locals {
  db_name             = "clouddrive"
  db_username         = "clouddrive"
  db_password_version = 1
  # Certificates baked into the images (server/Dockerfile, "certs" stage), so TLS verifies
  # the server. The two clients need different URL formats (proven in server/docker/tls-test.sh):
  rds_ca_bundle_path = "/app/certs/rds-global-bundle.pem" # API (pg): whole bundle, verify-full
  rds_root_ca_path   = "/app/certs/rds-root-ca.pem"       # migrations: first cert only, sslaccept=strict
}

ephemeral "random_password" "db" {
  length = 40
  # Letters and digits only: safe in a connection URL without escaping.
  special = false
}

resource "aws_db_subnet_group" "main" {
  name        = "clouddrive-${var.environment}"
  description = "Private subnets for CloudDrive's database (RDS requires two AZs)"
  subnet_ids  = [for s in aws_subnet.private : s.id]
}

# Refuse unencrypted connections at the server, whatever a client asks for.
resource "aws_db_parameter_group" "postgres" {
  name        = "clouddrive-${var.environment}-postgres17"
  family      = "postgres17"
  description = "CloudDrive: TLS required"

  # Already the default on PostgreSQL 17, written out so it can't be lost. AWS reports a
  # parameter at its default with apply method "pending-reboot"; writing "immediate" here
  # would show a change on every plan. (The parameter is dynamic: no reboot is needed.)
  parameter {
    name         = "rds.force_ssl"
    value        = "1"
    apply_method = "pending-reboot"
  }
}

resource "aws_db_instance" "main" {
  identifier = "clouddrive-${var.environment}"

  engine                     = "postgres"
  engine_version             = "17" # same major version as docker-compose; minor upgrades are automatic
  auto_minor_version_upgrade = true
  parameter_group_name       = aws_db_parameter_group.postgres.name
  ca_cert_identifier         = "rds-ca-rsa2048-g1"

  instance_class        = "db.t4g.micro"
  allocated_storage     = 20
  storage_type          = "gp3"
  max_allocated_storage = 0 # no storage auto-scaling: the bill can't grow silently
  storage_encrypted     = true

  db_name             = local.db_name
  username            = local.db_username
  password_wo         = ephemeral.random_password.db.result
  password_wo_version = local.db_password_version

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  availability_zone      = "${var.region}a"
  multi_az               = false
  publicly_accessible    = false

  # Times are UTC: backups 03:30-04:00 IST, maintenance Monday 04:00-05:00 IST.
  backup_retention_period = 1
  backup_window           = "22:00-22:30"
  maintenance_window      = "sun:22:30-sun:23:30"
  copy_tags_to_snapshot   = true

  # Costs extra in CloudWatch; turn on later if needed.
  performance_insights_enabled = false
  monitoring_interval          = 0

  # Teardown (see infra/README.md): first apply with deletion_protection = false, then destroy.
  # No final snapshot in dev: a snapshot outlives the stack and keeps costing money.
  deletion_protection = true
  skip_final_snapshot = true

  apply_immediately = false
}

# The API reads DATABASE_URL from here (ECS injects it at start).
# SecureString with the AWS-managed aws/ssm key; standard parameters are free.
resource "aws_ssm_parameter" "database_url" {
  name        = "/clouddrive/${var.environment}/database-url"
  description = "DATABASE_URL for the API (TLS, server certificate and hostname verified)"
  type        = "SecureString"

  value_wo = format(
    "postgresql://%s:%s@%s:%d/%s?sslmode=verify-full&sslrootcert=%s",
    local.db_username,
    ephemeral.random_password.db.result,
    aws_db_instance.main.address,
    aws_db_instance.main.port,
    local.db_name,
    local.rds_ca_bundle_path,
  )
  value_wo_version = local.db_password_version
}

# The migration task's DATABASE_URL. Prisma's migration engine silently IGNORES
# sslmode=verify-full / sslrootcert (it would connect to ANY server, unverified); this
# format is the one it actually verifies with: server certificate against our root CA,
# plus the hostname.
resource "aws_ssm_parameter" "migrate_database_url" {
  name        = "/clouddrive/${var.environment}/migrate-database-url"
  description = "DATABASE_URL for prisma migrate deploy (TLS, verified with the region's root CA)"
  type        = "SecureString"

  value_wo = format(
    "postgresql://%s:%s@%s:%d/%s?sslmode=require&sslcert=%s&sslaccept=strict",
    local.db_username,
    ephemeral.random_password.db.result,
    aws_db_instance.main.address,
    aws_db_instance.main.port,
    local.db_name,
    local.rds_root_ca_path,
  )
  value_wo_version = local.db_password_version
}
