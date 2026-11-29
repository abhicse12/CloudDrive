# Bootstrap: the S3 bucket that holds the Terraform state of infra/live.
#
# A chicken-and-egg problem: the state bucket can't store its own state before it exists,
# so THIS config keeps a local state file (infra/bootstrap/terraform.tfstate, gitignored).
# It only records the bucket's name and settings, no secrets.
#
# Apply once at the start, destroy LAST (after infra/live is destroyed). See infra/README.md.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "clouddrive"
      Env       = var.environment
      ManagedBy = "terraform"
      Stack     = "bootstrap"
    }
  }
}

# The account ID comes from the logged-in CLI session, so it never has to be written
# into the repo. Bucket names are global across all AWS accounts; the ID makes it unique.
data "aws_caller_identity" "current" {}

locals {
  bucket_name = "clouddrive-tfstate-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket" "state" {
  bucket = local.bucket_name

  # A versioned bucket can only be deleted once every old version is gone. This lets
  # `terraform destroy` do that itself in the teardown drill. Destroy still needs an
  # explicit confirmation, and infra/live must be destroyed first.
  force_destroy = true
}

# Every state write keeps the previous version, so a broken state can be rolled back.
resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id

  versioning_configuration {
    status = "Enabled"
  }
}

# Encryption at rest with S3-managed keys (SSE-S3): free, no KMS key to pay for or manage.
resource "aws_s3_bucket_server_side_encryption_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# State can contain sensitive values: the bucket can never become public, whatever
# policy or ACL is added later.
resource "aws_s3_bucket_public_access_block" "state" {
  bucket = aws_s3_bucket.state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Refuse any request that doesn't use HTTPS.
data "aws_iam_policy_document" "state" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.state.arn,
      "${aws_s3_bucket.state.arn}/*",
    ]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "state" {
  bucket = aws_s3_bucket.state.id
  policy = data.aws_iam_policy_document.state.json

  # The public access block must exist first, or AWS may evaluate the policy without it.
  depends_on = [aws_s3_bucket_public_access_block.state]
}

# Housekeeping so old versions don't pile up forever:
#   - previous state versions are kept 30 days (enough to roll back a mistake);
#   - delete markers left behind by the lock file (`.tflock`, written and removed on
#     every plan/apply) are cleaned up;
#   - unfinished multipart uploads are aborted after 7 days.
resource "aws_s3_bucket_lifecycle_configuration" "state" {
  bucket = aws_s3_bucket.state.id

  rule {
    id     = "expire-old-state-versions"
    status = "Enabled"

    filter {}

    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    expiration {
      expired_object_delete_marker = true
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }

  # Lifecycle rules on a versioned bucket only make sense once versioning is on.
  depends_on = [aws_s3_bucket_versioning.state]
}
