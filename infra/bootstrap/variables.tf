variable "region" {
  description = "AWS region for the state bucket (same as the rest of the stack)."
  type        = string
  default     = "ap-south-1"
}

variable "environment" {
  description = "Environment name, used in tags."
  type        = string
  default     = "dev"
}
