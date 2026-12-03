# Private Docker registries for the two images built from server/Dockerfile:
# the API (runtime target) and the one-off migration task (migrate target).

locals {
  ecr_repositories = toset(["clouddrive-api", "clouddrive-migrate"])
}

resource "aws_ecr_repository" "this" {
  for_each = local.ecr_repositories

  name = each.key

  # A tag (the git commit SHA) can never be pushed twice, so a tag always means exactly
  # one image: what runs in AWS is always known.
  image_tag_mutability = "IMMUTABLE"

  # Basic vulnerability scan on every push (free).
  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }

  # DEV ONLY: lets `terraform destroy` delete a repository that still holds images.
  force_delete = true
}

# Old images cost storage: keep the 10 newest tagged images, drop untagged ones fast.
resource "aws_ecr_lifecycle_policy" "this" {
  for_each   = aws_ecr_repository.this
  repository = each.value.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Remove untagged images after 1 day"
        selection = {
          tagStatus   = "untagged"
          countType   = "sinceImagePushed"
          countUnit   = "days"
          countNumber = 1
        }
        action = { type = "expire" }
      },
      {
        rulePriority = 2
        description  = "Keep only the 10 newest images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = { type = "expire" }
      },
    ]
  })
}
