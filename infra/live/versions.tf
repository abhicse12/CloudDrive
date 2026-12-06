# The CloudDrive stack (S3, ECR, VPC, RDS, ECS, ALB, CloudFront... added step by step).
# Its state lives in the S3 bucket created by infra/bootstrap, never on this machine.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    # Ephemeral random_password (>= 3.7): generated during apply, never stored in state.
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  # Partial configuration: the bucket name (it contains the account ID) comes from the
  # gitignored backend.hcl, written from the bootstrap output:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    key     = "clouddrive/dev/terraform.tfstate"
    region  = "ap-south-1"
    encrypt = true
    # S3-native state locking (Terraform >= 1.10): a .tflock object next to the state
    # stops two applies from running at once. No DynamoDB table needed.
    use_lockfile = true
  }
}
