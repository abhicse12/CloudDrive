# Guard rails for the database, checked on a PLAN: nothing is created in AWS.
#   terraform -chdir=infra/live test
# (Subnet IDs aren't known in a plan from empty state; that the DB uses only the private
# subnets, and that no password reached the state, are verified after apply.)

mock_provider "aws" {
  source = "./tests/mocks"
}

variables {
  ses_sender_email = "test@example.com"
  image_tag        = "0123abc"
}

run "database_guard_rails" {
  command = plan

  assert {
    condition     = aws_db_instance.main.publicly_accessible == false
    error_message = "The database must never be publicly accessible."
  }

  assert {
    condition     = aws_db_instance.main.storage_encrypted == true
    error_message = "Database storage must be encrypted."
  }

  assert {
    condition     = aws_db_instance.main.instance_class == "db.t4g.micro" && aws_db_instance.main.multi_az == false && aws_db_instance.main.max_allocated_storage == 0
    error_message = "Cost guard: db.t4g.micro, single-AZ, no storage auto-scaling (or change this test on purpose)."
  }

  assert {
    condition     = aws_db_instance.main.deletion_protection == true
    error_message = "Deletion protection must be on (turn it off explicitly before a teardown)."
  }

  assert {
    condition     = aws_db_instance.main.password == null && aws_db_instance.main.password_wo_version == 1 && aws_db_instance.main.manage_master_user_password != true
    error_message = "The password must only go through password_wo (never the stored `password` argument)."
  }

  assert {
    condition     = aws_ssm_parameter.database_url.type == "SecureString" && aws_ssm_parameter.database_url.value_wo_version == 1
    error_message = "DATABASE_URL must be a SecureString written through value_wo (nothing in state)."
  }

  assert {
    condition     = one([for p in aws_db_parameter_group.postgres.parameter : p.value if p.name == "rds.force_ssl"]) == "1"
    error_message = "The database must refuse connections without TLS (rds.force_ssl = 1)."
  }

  assert {
    condition = (
      aws_ssm_parameter.migrate_database_url.type == "SecureString" &&
      aws_ssm_parameter.migrate_database_url.value_wo_version == aws_db_instance.main.password_wo_version &&
      aws_ssm_parameter.database_url.value_wo_version == aws_db_instance.main.password_wo_version
    )
    error_message = "Both URL parameters are write-only SecureStrings with the SAME version as the password (all three must be written in one apply)."
  }
}
