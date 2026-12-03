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

variable "environment" {
  description = "Environment name, used in resource names and tags."
  type        = string
  default     = "dev"
}
