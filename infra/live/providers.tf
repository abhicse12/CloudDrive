# Credentials come from the AWS CLI login (default profile), never from this repo.
provider "aws" {
  region = var.region

  # Added to every resource: Cost Explorer can then show what CloudDrive costs, and a
  # forgotten resource can be found with the tag editor (Project = clouddrive).
  default_tags {
    tags = {
      Project   = "clouddrive"
      Env       = var.environment
      ManagedBy = "terraform"
      Stack     = "live"
    }
  }
}
