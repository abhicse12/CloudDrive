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
