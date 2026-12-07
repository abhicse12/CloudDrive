# The bucket that holds users' files ("users/<userId>/<fileId>").
# Private: files are only ever reached through short-lived pre-signed URLs.

data "aws_caller_identity" "current" {}

locals {
  account_id   = data.aws_caller_identity.current.account_id
  files_bucket = "clouddrive-files-${var.environment}-${local.account_id}"
}

resource "aws_s3_bucket" "files" {
  bucket = local.files_bucket

  # DEV ONLY: lets `terraform destroy` delete the bucket even when it still holds files
  # (it deletes them too). In production this must be false.
  force_destroy = true
}

# ACLs disabled: access is decided only by IAM policies, never per-object ACLs.
resource "aws_s3_bucket_ownership_controls" "files" {
  bucket = aws_s3_bucket.files.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "files" {
  bucket = aws_s3_bucket.files.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Encryption at rest with S3-managed keys (free).
resource "aws_s3_bucket_server_side_encryption_configuration" "files" {
  bucket = aws_s3_bucket.files.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# No versioning on purpose: "delete forever" must really delete, and old versions
# would keep costing money.

data "aws_iam_policy_document" "files_bucket" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    resources = [
      aws_s3_bucket.files.arn,
      "${aws_s3_bucket.files.arn}/*",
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

resource "aws_s3_bucket_policy" "files" {
  bucket     = aws_s3_bucket.files.id
  policy     = data.aws_iam_policy_document.files_bucket.json
  depends_on = [aws_s3_bucket_public_access_block.files]
}

# The text preview fetch()es a signed URL with a Range header from the app's origin
# (the CloudFront URL only: no localhost in production).
# <img>, <video> and downloads don't need CORS; only fetch() does.
resource "aws_s3_bucket_cors_configuration" "files" {
  bucket = aws_s3_bucket.files.id

  cors_rule {
    allowed_methods = ["GET", "HEAD"]
    allowed_origins = [local.app_url]
    allowed_headers = ["Range"]
    expose_headers  = ["Content-Range", "Content-Length", "Content-Type", "Content-Disposition"]
    max_age_seconds = 3600
  }
}

# The API aborts failed multipart uploads itself, but a crash mid-upload leaves parts
# behind that are billed while invisible. Clean those up after a day.
resource "aws_s3_bucket_lifecycle_configuration" "files" {
  bucket = aws_s3_bucket.files.id

  rule {
    id     = "abort-incomplete-multipart-uploads"
    status = "Enabled"

    filter {}

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}
