variable "region" {
  description = "AWS region for the whole stack."
  type        = string
  default     = "ap-south-1"
}

variable "app_origins" {
  description = "Browser origins of the web app, allowed to fetch() files from the bucket (CORS). The CloudFront domain is added in the CloudFront step."
  type        = list(string)
  default     = ["http://localhost:5173"]
}

variable "ses_sender_email" {
  description = "Verified SES sender address (EMAIL_FROM). Set it in the gitignored terraform.tfvars."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.ses_sender_email))
    error_message = "ses_sender_email must be an email address."
  }
}

variable "environment" {
  description = "Environment name, used in resource names and tags."
  type        = string
  default     = "dev"
}

variable "image_tag" {
  description = "Image tag to run, for both the API and the migration image: the git commit SHA that was pushed to ECR (e.g. -var image_tag=$(git rev-parse --short HEAD))."
  type        = string

  # A commit SHA, never "latest": the ECR repositories are immutable, so a tag always
  # means exactly one image, and the task definition shows which code is running.
  validation {
    condition     = can(regex("^[0-9a-f]{7,40}$", var.image_tag))
    error_message = "image_tag must be a git commit SHA (7-40 lowercase hex characters)."
  }
}

variable "api_desired_count" {
  description = "Number of API tasks. 0 stops the API (Fargate billing stops; the database keeps running)."
  type        = number
  default     = 1

  # Cost guard: each task is ~$5.30/month plus ~$3.65/month for its public IPv4 address.
  validation {
    condition     = var.api_desired_count >= 0 && var.api_desired_count <= 2
    error_message = "api_desired_count must be 0, 1 or 2."
  }
}
