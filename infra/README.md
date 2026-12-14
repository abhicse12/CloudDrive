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

## What `live/` creates so far

| File                 | Resources                                                                                                                                                                                                                                                                                                                                                                                                                                                 | Cost                                                                                                           |
| -------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| `storage.tf`         | files bucket `clouddrive-files-dev-<account-id>`: private, SSE-S3, HTTPS only, CORS for the CloudFront URL only, no versioning                                                                                                                                                                                                                                                                                                                            | ~$0.025/GB-month + requests                                                                                    |
| `ecr.tf`             | repositories `clouddrive-api`, `clouddrive-migrate`: immutable tags, scan on push, keep the 10 newest images                                                                                                                                                                                                                                                                                                                                              | ~$0.10/GB-month of images                                                                                      |
| `iam.tf`             | role `clouddrive-dev-api-task` (ECS tasks of this account only): Get/Put/Delete under `users/*`, ListBucket on the bucket, `ses:SendEmail` from the verified sender only                                                                                                                                                                                                                                                                                  | free                                                                                                           |
| `ses.tf`             | SES email identity for `ses_sender_email` (set in the gitignored `terraform.tfvars`); the account stays in the SES sandbox                                                                                                                                                                                                                                                                                                                                | $0.10 per 1000 emails                                                                                          |
| `network.tf`         | VPC `10.20.0.0/16`; public `10.20.0-1.0/24` and private `10.20.10-11.0/24` subnets in ap-south-1a/1b; internet gateway; private route table with no internet route; free S3 gateway endpoint; default security group emptied                                                                                                                                                                                                                              | free                                                                                                           |
| `security_groups.tf` | `alb` → `app` (4000) → `db` (5432), each allowed only from the previous group; `app` may call HTTPS anywhere. No NAT Gateway (~$40/month): tasks run in public subnets, reachable only through the ALB                                                                                                                                                                                                                                                    | free                                                                                                           |
| `rds.tf`             | PostgreSQL 17 `db.t4g.micro`, single-AZ, 20 GB gp3, encrypted, private subnets only, TLS enforced, deletion protection on, no final snapshot. Password: ephemeral + write-only (never in state). Two SSM SecureStrings: `/clouddrive/dev/database-url` (API, `verify-full`) and `/clouddrive/dev/migrate-database-url` (migrations, `sslaccept=strict`)                                                                                                   | **$0.021/hour (~$15.33/month) while running** + $2.62/month storage (also when stopped); SSM free              |
| `ecs.tf`             | ECS cluster (Container Insights off); log group `/ecs/clouddrive-dev` (7 days); JWT secret (ephemeral + write-only, SSM `/clouddrive/dev/jwt-access-secret`); task definitions `api` and `migrate` (ARM64, 0.25 vCPU / 0.5 GB, read-only root, non-root, no capabilities); service `clouddrive-dev-api` (public IP, app security group, rollback on failed deploys). `iam.tf`: execution role limited to our repositories, log group and three parameters | **~$0.0073/hour per API task (~$5.30/month) + $0.005/hour public IPv4 (~$3.65/month)**; logs $0.67/GB ingested |
| `alb.tf`             | **internal** ALB in the private subnets (no public IP), HTTP :80 only from CloudFront's VPC-origin security group; target group (task IPs, :4000, health `/api/health`); no access logs (share tokens)                                                                                                                                                                                                                                                    | **$0.0239/hour (~$17.45/month)** + $0.008 per LCU-hour (tiny)                                                  |
| `cloudfront.tf`      | distribution `https://<id>.cloudfront.net`: `/api/*` → ALB via VPC origin (no cache, all viewer headers except Host), `/*` and `/s/*` → app bucket via OAC; SPA routing function; security headers (HSTS, nosniff, DENY, Referrer-Policy; `no-referrer` on `/s/*`), CSP **enforced**; no access logs                                                                                                                                                      | always-free tier: 1 TB, 10M requests, 2M function calls per month                                              |
| `spa.tf`             | private bucket `clouddrive-spa-dev-<account-id>` for `client/dist`, readable only by our distribution                                                                                                                                                                                                                                                                                                                                                     | ~$0 (a few MB)                                                                                                 |
| `jobs.tf`            | hourly cleanup jobs: EventBridge schedule `clouddrive-dev-jobs` (minute 10) → one ECS task from the API image running `node src/run-jobs.js`; task role that can only delete under `users/*`; scheduler role that can only start this task                                                                                                                                                                                                                | ~$0.22/month                                                                                                   |
| `alarms.tf`          | SNS topic `clouddrive-dev-alerts` → email to `ses_sender_email`; 7 CloudWatch alarms (API 5xx, ALB 5xx, API down, API memory, DB CPU, DB storage, jobs not running) that email on failure and on recovery; $60/month budget that ignores credits                                                                                                                                                                                                          | $0 in the free tier (10 alarms, 10 custom metrics), otherwise ~$1/month                                        |
| `github.tf`          | GitHub Actions without access keys: OIDC provider; role `clouddrive-dev-gha-build` (main branch: push images) and `clouddrive-dev-gha-deploy` (environment `production`: deploy); SSM `/clouddrive/dev/deployed/*` with the live versions                                                                                                                                                                                                                 | free                                                                                                           |

**`rds.tf`, `ecs.tf` and `alb.tf` have hourly costs** (~$45/month together). When not in use: stop the API with `-var api_desired_count=0` and the database with `aws rds stop-db-instance --db-instance-identifier clouddrive-dev` (AWS starts it again after 7 days). `force_destroy` (bucket) and `force_delete` (ECR) are on for this dev
stack, so `destroy` also deletes stored files and images.

`image_tag` is read from SSM (`/clouddrive/dev/deployed/image-tag`), which always names the
running version, so a plan or apply needs no `-var image_tag`. Only the very first apply of
a new stack does: there is no deployed version yet.

Before the first plan, create `infra/live/terraform.tfvars` (gitignored):

```hcl
ses_sender_email = "you@example.com"   # a Gmail/Outlook address; Yahoo senders are rejected (DMARC p=reject)
```

After `apply`, click the verification link AWS emails to that address (check spam too).
The alarm topic sends a second link ("AWS Notification - Subscription Confirmation"): no alarm
reaches you until you click it. With `api_desired_count=0` the jobs and the alarms about the
API being away are paused.

Check the provider against the real bucket (your own login; leaves nothing behind):

```sh
S3_TEST_BUCKET=$(terraform -chdir=infra/live output -raw files_bucket) npm run test:s3 -w server
SES_TEST_FROM=you@example.com npm run test:ses -w server   # sends one email to that address
```

## Daily use

```sh
terraform -chdir=infra/live test     # guard rails (tests/*.tftest.hcl), AWS is mocked: no login needed, creates nothing
terraform -chdir=infra/live plan     # read-only: shows what would change
terraform -chdir=infra/live apply    # only after reviewing the plan
```

After a provider upgrade, record the checksums for Linux too, or CI fails at `terraform init`:
`terraform -chdir=infra/live providers lock -platform=windows_amd64 -platform=linux_amd64 -platform=linux_arm64`
(same for `infra/bootstrap`).

If `aws login` credentials aren't picked up by Terraform, export short-lived ones for
the current terminal only (nothing is written to disk):

```powershell
aws configure export-credentials --format powershell | Invoke-Expression
```

## Deploy a new version

Merging a pull request into `main` deploys it (`.github/workflows/deploy.yml`):

1. CI runs again on `main`, the web app is built, and "Plan and images" shows on the run's
   page what will change. Images are pushed to ECR only if the API changed. If nothing
   changed (docs, infra), the run ends here.
2. The run waits for **Review deployments → production → Approve**.
3. It then runs the migrations (only if there are new ones), replaces the API, checks
   `/api/health/ready` and the version, updates the hourly jobs, and uploads the web app.
   Any failure stops the rest. "Re-run failed jobs" continues with what is missing.

**What is live?** `GET /api/health` → `version`, and the app → Settings → Account → Version.
The two can differ: only the part that changed is replaced.

**Roll back the API:** Actions → Deploy → Run workflow (branch `main`) → an earlier image tag
(`aws ecr describe-images --repository-name clouddrive-api`). The tag's format, its commit
and the images in ECR are checked before anything changes, and it needs Approve too. Then
revert the bad commit on `main`, or the next deploy brings it back. Migrations are never
undone, so a migration must always keep working with the previous version of the API. To roll
back the web app, revert the commit on `main`.

Only one run at a time: a run waiting for Approve blocks the next one, also a rollback.
Reject it to let the rollback start.

**Terraform** is still applied by hand, BEFORE merging code that needs it (new settings, a
changed inline script in `client/index.html`). It takes the live image tag from SSM, so plans
need no `-var image_tag`. After a FAILED deploy, a plan can show task definition changes:
fix or repeat the deploy first.

### By hand (if GitHub Actions is not available)

Afterwards, tell the workflow and Terraform what is live:
`aws ssm put-parameter --overwrite --name /clouddrive/dev/deployed/image-tag --value $TAG`
(and `.../web-version` after a web app upload).

Migrations run as a one-off task BEFORE the new API version starts. The images must be
built for ARM64 (the tasks run on Graviton).

ECR login goes through the [Amazon ECR credential helper](https://github.com/awslabs/amazon-ecr-credential-helper)
(no `docker login`: the token is fetched from your AWS login on every push and never
stored; on Windows, `docker login` fails anyway because the token is longer than
Credential Manager allows). In `~/.docker/config.json`:
`"credHelpers": { "<account-id>.dkr.ecr.ap-south-1.amazonaws.com": "ecr-login" }`
(the suffix after `docker-credential-` of the helper's file name).

Build flags:

- `--provenance=false --sbom=false`: push ONE plain image. Otherwise buildx pushes an
  image index with untagged children: the ECR scan is then not shown on the tag, and the
  "expire untagged images" lifecycle rule could delete a child the tag depends on.
- `--no-cache-filter os`: re-run the `apt-get upgrade` stage, so every release gets
  the latest Debian security fixes instead of a cached layer.

```sh
TAG=$(git rev-parse HEAD | cut -c1-7)      # commit first: the tag must match the code
REGISTRY=<account-id>.dkr.ecr.ap-south-1.amazonaws.com
BUILD=(docker buildx build --platform linux/arm64 --provenance=false --sbom=false --no-cache-filter os -f server/Dockerfile)
"${BUILD[@]}" --build-arg APP_VERSION=$TAG -t $REGISTRY/clouddrive-api:$TAG --push .
"${BUILD[@]}" --target migrate -t $REGISTRY/clouddrive-migrate:$TAG --push .
# Scan result (basic scan: OS packages only; npm packages are covered by npm audit):
aws ecr describe-image-scan-findings --repository-name clouddrive-api --image-id imageTag=$TAG --query imageScanFindings.findingSeverityCounts

# First deploy only: create everything with the API stopped (the database is still empty).
terraform -chdir=infra/live apply -var image_tag=$TAG -var api_desired_count=0
# Later deploys: register the new migrate task definition only.
terraform -chdir=infra/live apply -var image_tag=$TAG -target=aws_ecs_task_definition.migrate

# Run the migrations (subnets + security group: terraform output migrate_task).
aws ecs run-task --cluster clouddrive-dev --task-definition clouddrive-dev-migrate --launch-type FARGATE   --network-configuration "awsvpcConfiguration={subnets=[<subnet-a>,<subnet-b>],securityGroups=[<app-sg>],assignPublicIp=ENABLED}"
aws ecs wait tasks-stopped --cluster clouddrive-dev --tasks <task-arn>
aws ecs describe-tasks --cluster clouddrive-dev --tasks <task-arn> --query 'tasks[0].containers[0].exitCode'   # must be 0
# Logs: CloudWatch → /ecs/clouddrive-dev → migrate/...

# Start (or update) the API; apply waits until the new task is healthy.
terraform -chdir=infra/live apply -var image_tag=$TAG
```

### The web app (React build → SPA bucket)

```sh
VITE_APP_VERSION=$(git rev-parse HEAD | cut -c1-7) npm run build   # client/dist
SPA=$(terraform -chdir=infra/live output -raw spa_bucket)
CF=$(terraform -chdir=infra/live output -raw cloudfront_distribution_id)
# 1. Hashed files first, cached for a year. No --delete: a browser still holding the
#    previous index.html may ask for the previous files for a while.
aws s3 sync client/dist/assets s3://$SPA/assets --cache-control "public, max-age=31536000, immutable"
# 2. Then index.html & co., revalidated on every visit (excluded paths are never deleted).
aws s3 sync client/dist s3://$SPA --exclude "assets/*" --cache-control "no-cache" --delete
# 3. Drop CloudFront's copy of index.html (first 1000 paths/month are free).
aws cloudfront create-invalidation --distribution-id $CF --paths "/index.html" "/"
```

New AWS accounts may not create CloudFront distributions until AWS Support verifies the
account (`403 AccessDenied: Your account must be verified…`): open a free "Account and
billing" case with the error text, then re-plan and apply.

Production has ONE origin, the CloudFront URL (`terraform output app_url`): it is
`APP_URL`, `CORS_ORIGINS` and the files bucket's CORS origin. `localhost` is not allowed.

Security headers: the CSP is **enforced** (`content_security_policy` in `cloudfront.tf`;
it ran report-only first and the browser check was clean). A violation now BLOCKS the
resource, so after changing `client/index.html`, previews or adding third-party code,
check the browser console. No `'unsafe-eval'`: Zod runs jitless (`client/src/zodConfig.js`).
The inline theme script in `client/index.html` is allowed by its SHA-256 hash, computed by
Terraform from that file: re-apply after editing that script, BEFORE uploading the build.

## Delete everything (teardown)

Order matters: the stack first, its state bucket last.

```sh
# 1. The database has deletion protection: set `deletion_protection = false` in
#    infra/live/rds.tf, then apply that one change.
terraform -chdir=infra/live apply -var image_tag=<current SHA>
# 2. Everything else (no final snapshot is kept: nothing keeps costing money).
terraform -chdir=infra/live destroy -var image_tag=0000000   # any SHA: nothing is pulled
terraform -chdir=infra/bootstrap destroy    # also removes every old state version
```

`destroy` waits for CloudFront to disable and delete the distribution (several minutes).
CloudFront also removes the `CloudFront-VPCOrigins-Service-SG` group it created in the VPC;
if deleting the VPC fails with `DependencyViolation`, wait a few minutes and run destroy again.

Then check that nothing is left: AWS console → Resource Groups → Tag Editor →
all regions, tag `Project = clouddrive` → should be empty.
