variable "region" {
  description = "AWS region for the whole stack."
  type        = string
  default     = "ap-south-1"
}

variable "ses_sender_email" {
  description = "Verified SES sender address (EMAIL_FROM); alarm and budget emails go there too. Set it in the gitignored terraform.tfvars."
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
  description = "Leave it out: the deployed version is read from SSM (github.tf). Only for the very first apply of a new stack: the git commit SHA of the images pushed to ECR."
  type        = string
  default     = null

  # A commit SHA, never "latest": the ECR repositories are immutable, so a tag always
  # means exactly one image, and the task definition shows which code is running.
  validation {
    condition     = var.image_tag == null || can(regex("^[0-9a-f]{7,40}$", var.image_tag))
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
