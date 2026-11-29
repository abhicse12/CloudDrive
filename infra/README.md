# CloudDrive infrastructure (Terraform)

Region **ap-south-1**. Credentials come from the AWS CLI login (`aws login`, default
profile). No keys or account IDs are written into this repo.

| Folder       | What it manages                                                               | Where its state lives                                                   |
| ------------ | ----------------------------------------------------------------------------- | ----------------------------------------------------------------------- |
| `bootstrap/` | the S3 bucket for `live/`'s state (versioned, encrypted, private, HTTPS only) | local `bootstrap/terraform.tfstate` (gitignored, no secrets)            |
| `live/`      | the CloudDrive stack, added step by step in Phase 8                           | `s3://clouddrive-tfstate-<account-id>/clouddrive/dev/terraform.tfstate` |

Never commit: `*.tfstate`, `.terraform/`, `*.tfvars`, `backend.hcl` (all gitignored).
Do commit: `.terraform.lock.hcl` (pins the exact provider build).

## Set up (once)

```sh
terraform -chdir=infra/bootstrap init
terraform -chdir=infra/bootstrap plan
terraform -chdir=infra/bootstrap apply      # creates only the state bucket (~$0/month)

terraform -chdir=infra/bootstrap output -raw backend_hcl > infra/live/backend.hcl
terraform -chdir=infra/live init -backend-config=backend.hcl
```

In PowerShell, write `backend.hcl` with `| Out-File -Encoding ascii infra/live/backend.hcl`
(Terraform can't read the default UTF-16 output).

## Daily use

```sh
terraform -chdir=infra/live plan     # read-only: shows what would change
terraform -chdir=infra/live apply    # only after reviewing the plan
```

If `aws login` credentials aren't picked up by Terraform, export short-lived ones for
the current terminal only (nothing is written to disk):

```powershell
aws configure export-credentials --format powershell | Invoke-Expression
```

## Delete everything (teardown)

Order matters: the stack first, its state bucket last.

```sh
terraform -chdir=infra/live destroy
terraform -chdir=infra/bootstrap destroy    # also removes every old state version
```

Then check that nothing is left: AWS console → Resource Groups → Tag Editor →
all regions, tag `Project = clouddrive` → should be empty.
