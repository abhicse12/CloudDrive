# CloudDrive

[![CI](https://github.com/abhicse12/CloudDrive/actions/workflows/ci.yml/badge.svg)](https://github.com/abhicse12/CloudDrive/actions/workflows/ci.yml)

A cloud file storage and sharing SaaS: upload, organise, preview and securely share files,
with per-user storage quotas. **Ran on AWS** (ECS Fargate, RDS, S3, CloudFront), built with
Terraform, and released by GitHub Actions after a manual approval, without any stored AWS keys.

| Dashboard (dark)                                          | My Files (light)                                       |
| --------------------------------------------------------- | ------------------------------------------------------ |
| ![Dashboard in dark mode](docs/images/dashboard-dark.png) | ![My Files in light mode](docs/images/files-light.png) |

> **Status:** all 8 phases complete (app, tests, AWS deployment with CI/CD).
> **The AWS environment was torn down on 2026-12-23 to save cost**, so the former CloudFront URL no
> longer works. The sections below describe how it ran; it can be rebuilt from this repository
> ([Rebuild on AWS](#rebuild-on-aws)).
>
> **Demo video:** _link coming soon_ <!-- TODO: add the demo video link -->
>
> [docs/PHASE-1-PLAN.md](docs/PHASE-1-PLAN.md) has the architecture, API design, roadmap and progress log;
> [infra/README.md](infra/README.md) has the AWS setup and runbook.

## Features

- **Accounts:** register, log in, log out, forgot/reset password, update profile, change password
- **Secure sessions:** short-lived JWT + rotating refresh token in HttpOnly cookies, refresh-token
  reuse detection, CSRF protection, rate limiting, instant logout and suspension
- **Files & folders:** uploads streamed to a temp file, then in parts to storage (never held in
  memory), with per-user quotas and magic-byte type detection;
  folders with breadcrumbs, search/filter/sort, rename/move, trash with restore and auto-purge,
  previews and downloads through short-lived signed URLs, dashboard with usage and activity
- **Share links:** unguessable links (only a hash is stored) with expiry presets, shown once;
  a public download page that works without an account; turn off or replace a link; download
  counts; broken links all look the same; tokens are kept out of logs and Referer headers
- **Admin:** platform stats and sign-ups chart, user list with usage, role/status/quota changes
  with an audit log; the last active admin is protected; admins never see anyone's files
- **Web app:** landing page, split-screen auth pages, My Files, Shared, Trash, dashboard,
  admin, settings, light/dark/system theme, responsive down to phone size, WCAG AA contrast
  checked by tests; Settings shows which version of the web app and the API is live
- **Cloud:** files in private S3 behind short-lived pre-signed URLs, emails through Amazon SES,
  hourly cleanup jobs as a scheduled container, 7 CloudWatch alarms that email on failure
- **Quality:** 700+ automated tests (API against a real test database, UI with Testing Library,
  Terraform tests, deploy-script tests), ~97% server / ~93% client line coverage, an IDOR sweep
  over every endpoint, forced-overlap concurrency tests for quotas, and EXPLAIN-checked queries
  on 150k files

## Architecture on AWS

```mermaid
flowchart LR
  user([Browser])
  subgraph edge[Edge]
    cf[CloudFront<br/>HTTPS, CSP, security headers]
  end
  subgraph vpc[VPC, 2 availability zones]
    alb[Internal ALB]
    api[ECS Fargate: API<br/>ARM64, read-only, non-root]
    jobs[ECS task: hourly cleanup jobs]
    rds[(RDS PostgreSQL 17<br/>private subnets, TLS only)]
  end
  spa[(S3: web app)]
  files[(S3: user files)]
  ses[SES: email]
  ssm[SSM Parameter Store:<br/>secrets, live versions]
  sched[EventBridge Scheduler]
  cw[CloudWatch: logs + 7 alarms → email]
  gh[GitHub Actions]
  ecr[(ECR: images)]

  user --> cf
  cf -->|/*| spa
  cf -->|/api/* via VPC origin| alb --> api
  user -.->|pre-signed URL| files
  api --> rds
  api --> files
  api --> ses
  sched --> jobs
  jobs --> rds
  jobs --> files
  api --> cw
  jobs --> cw
  ssm -.-> api
  gh -->|OIDC, no keys| ecr
  gh -->|deploy after Approve| api
  gh -->|upload| spa
```

- **One origin:** CloudFront serves the web app from a private bucket and forwards `/api/*` to an
  internal load balancer that has no public address. Cookies, CSP and the CSRF check all rely on it.
- **Least privilege:** the API's role can reach its own bucket and SES only; RDS accepts the app's
  security group only; secrets come from SSM at start-up and never appear in Terraform state.
- **Infrastructure as code:** everything is Terraform (`infra/`), with `terraform test` guard rails
  (for example: the database stays private, GitHub can never change permissions).
- **Cost:** about $45/month for this dev setup while it ran; no NAT gateway (the API has an
  outbound-only public IP, and its security group admits traffic from the load balancer alone).
  Since the teardown only the Terraform state bucket is left (a few MB, well under a cent a month).

## Deployment

```
pull request ─▶ CI (lint, tests, ARM64 images + smoke test, Terraform tests, workflow rules)
merge to main ─▶ CI again ─▶ plan: what changed since the LIVE version ─▶ images to ECR
              ─▶ waits for the owner's Approve ─▶ migrations (only if new) ─▶ rolling API update
              ─▶ /api/health/ready + version check ─▶ jobs ─▶ web app ─▶ save the live versions
```

- **No AWS keys anywhere:** GitHub Actions signs in through OIDC. One role pushes images (only the
  `main` branch), one deploys (only the approved `production` environment). Pull requests, forks
  and other branches get nothing; workflow rules are tested so a change can't quietly loosen this.
- **Only what changed is deployed:** a docs-only merge deploys nothing; a migration runs only when
  the merge brings one.
- **Safe failure:** a release that doesn't become healthy is stopped by ECS's circuit breaker
  while the old version keeps serving; nothing is marked live and the jobs keep the old version.
- **Rollback:** run the workflow with an earlier image tag; it is checked before anything changes.
- **Tested for real:** a pull request's AWS login refused; a crashing release stopped with zero
  failed health checks; rollback and roll-forward with zero downtime.

Terraform itself is applied by hand from a laptop. Runbook: [infra/README.md](infra/README.md).

The Deploy workflow is **disabled** in GitHub while the AWS environment is torn down, so a merge
to `main` runs nothing against resources that no longer exist. CI still runs on every pull request.

## Rebuild on AWS

The Terraform state bucket (`infra/bootstrap`) was kept, so the stack can be created again from
this repository. Step-by-step commands: [infra/README.md → Rebuild after a teardown](infra/README.md#rebuild-after-a-teardown).
In short:

1. `aws login`, then `terraform -chdir=infra/live init -backend-config=backend.hcl`.
2. First apply with the API stopped (`-var image_tag=<commit> -var api_desired_count=0`): this
   creates ECR, the VPC, RDS, CloudFront and the rest. Most of the time is spent waiting for RDS and CloudFront.
3. Push both images to ECR, run the migration task, then apply again to start the API.
4. Build and upload the web app, and record its version in SSM.
5. Click the two confirmation emails again (SES sender and the alarm subscription).
6. Enable the Deploy workflow in GitHub (Actions → Deploy → Enable workflow); from then on,
   merges deploy as before.

The app gets a **new** CloudFront URL (`terraform output app_url`); Terraform passes it to the API
(`APP_URL`, `CORS_ORIGINS`) and to the files bucket's CORS rule by itself. Costs (~$1.50/day) start
with the first apply.

## Tech stack

| Layer    | Technology                                                                                    |
| -------- | --------------------------------------------------------------------------------------------- |
| Backend  | Node.js 24, Express 5, Prisma 7, PostgreSQL 17, Zod, bcrypt, JWT, pino                        |
| Frontend | React 19, Vite 8, Tailwind CSS 4, React Router 8, Redux Toolkit + RTK Query, Axios, RHF + Zod |
| Testing  | Vitest, Supertest, Testing Library, jsdom                                                     |
| Tooling  | npm workspaces, ESLint, Prettier, Docker (multi-stage, ARM64), Docker Compose                 |
| Cloud    | AWS: ECS Fargate, RDS, S3, CloudFront, ALB, SES, ECR, IAM, SSM, EventBridge, CloudWatch       |
| Delivery | Terraform 1.17 (with `terraform test`), GitHub Actions with OIDC, Dependabot                  |

## Prerequisites

- **Node.js 24+** and npm
- **Docker Desktop** (must be running) - provides PostgreSQL, so no local install is needed

## Getting started

```bash
# 1. Install dependencies (root + server + client workspaces)
npm install

# 2. Create your local environment file, then edit it:
#    - DATABASE_URL password must match docker-compose.yml (clouddrive_dev_password)
#    - JWT_ACCESS_SECRET: generate one (command is in the file)
#    - ADMIN_*: the first admin account
cp server/.env.example server/.env

# 3. Start PostgreSQL (dev on port 5434, test on port 5433)
npm run db:up

# 4. Create the tables, generate the Prisma client, create the admin user
npm run db:deploy -w server
npm run db:generate -w server
npm run db:seed -w server

# 5. Start API (port 4000) and web app (port 5173) together
npm run dev
```

Open <http://localhost:5173>. Stop both servers with `Ctrl + C`.

The browser only talks to port 5173; Vite forwards `/api/*` to the API, so the app and API share
one origin (cookies just work). CloudFront does the same job in production.

**Password reset emails** are printed in the `[api]` terminal during development
(`EMAIL_PROVIDER=console`); on AWS they are sent through Amazon SES.

## Scripts

Run from the project root:

| Command                          | What it does                                                                |
| -------------------------------- | --------------------------------------------------------------------------- |
| `npm run dev`                    | Start API (4000) and web app (5173) in watch mode                           |
| `npm run dev:server` / `:client` | Start only one of them                                                      |
| `npm test`                       | Run all tests (API tests use the separate test database)                    |
| `npm run test:coverage`          | Tests with coverage reports (`server/coverage`, `client/coverage`)          |
| `bash server/perf/run.sh setup`  | Query performance check on a throwaway database (see `docs/PERFORMANCE.md`) |
| `npm run build`                  | Production build of the web app (`client/dist`)                             |
| `npm run test:infra`             | CloudFront function, GitHub Actions security rules, deploy scripts          |
| `npm run lint` / `lint:fix`      | Check / auto-fix code quality issues                                        |
| `npm run format`                 | Format all files with Prettier                                              |
| `npm run db:up` / `db:down`      | Start / stop the PostgreSQL containers                                      |
| `npm run db:migrate -w server`   | Create + apply a migration after changing `schema.prisma`                   |
| `npm run db:seed -w server`      | Create (or promote) the admin user from `ADMIN_*` settings                  |
| `npm run db:studio -w server`    | Browse data in Prisma Studio (localhost:5555)                               |
| `npm run jobs -w server`         | Run the shared cleanup jobs once and exit (AWS does this on a schedule)     |

## Docker image (API)

```bash
docker build -f server/Dockerfile -t clouddrive-api .                       # the API (non-root)
docker build -f server/Dockerfile --target migrate -t clouddrive-migrate .  # prisma migrate deploy
bash server/docker/smoke-test.sh   # builds both, runs them against a throwaway DB, checks everything
bash server/docker/tls-test.sh     # verified TLS to a TLS-only Postgres, with the exact AWS URL formats
```

Both scripts run the containers with a **read-only root filesystem** (like ECS), with
only `/tmp`, `tmp-uploads` and `storage-data` mounted writable. The images carry the Amazon
RDS CA certificates (checksum-pinned) in `/app/certs/`. The app and the migrations need
**different** `DATABASE_URL` TLS parameters (see `tls-test.sh` for why):

| Container  | TLS part of `DATABASE_URL`                                             |
| ---------- | ---------------------------------------------------------------------- |
| API        | `?sslmode=verify-full&sslrootcert=/app/certs/rds-global-bundle.pem`    |
| migrations | `?sslmode=require&sslcert=/app/certs/rds-root-ca.pem&sslaccept=strict` |

Build from the repository root. The image contains production dependencies only, never a
`.env` file (`.dockerignore` is an allow-list); configuration comes from environment
variables. `NODE_ENV=production` refuses to start without HTTPS cookies and a real email
provider, by design.

## Viewing the database

- **Prisma Studio:** `npm run db:studio -w server`
- **psql:** `docker exec -it clouddrive-db psql -U clouddrive`
- **GUI tools** (pgAdmin, DBeaver, VS Code extensions): host `localhost`, port **5434**,
  user `clouddrive`, database `clouddrive`

Port 5434 (not the default 5432) avoids clashing with a natively installed PostgreSQL.

## Environment variables

Defined and validated in [server/src/config/env.js](server/src/config/env.js). The server
refuses to start if any value is missing or invalid. See
[server/.env.example](server/.env.example) for every variable with a placeholder.

| Variable                              | Default                 | Purpose                                                |
| ------------------------------------- | ----------------------- | ------------------------------------------------------ |
| `NODE_ENV`                            | `development`           | `development`, `test` or `production`                  |
| `PORT`                                | `4000`                  | API port                                               |
| `APP_VERSION`                         | `dev`                   | Git commit, set by the Docker build (`/api/health`)    |
| `LOG_LEVEL`                           | `info`                  | pino log level                                         |
| `DATABASE_URL`                        | -                       | PostgreSQL connection URL (required)                   |
| `CORS_ORIGINS`                        | `http://localhost:5173` | Comma-separated allowed browser origins                |
| `TRUST_PROXY`                         | `0`                     | Proxies in front of the API (2: CloudFront + ALB)      |
| `JWT_ACCESS_SECRET`                   | -                       | Signs access tokens; 32+ random characters (required)  |
| `JWT_ACCESS_TTL_SECONDS`              | `900`                   | Access token lifetime (15 min)                         |
| `REFRESH_TOKEN_TTL_DAYS`              | `7`                     | Refresh token lifetime, renewed on use                 |
| `BCRYPT_ROUNDS`                       | `12`                    | Password hashing cost (min 12 in production)           |
| `COOKIE_SECURE`                       | `false`                 | HTTPS-only cookies (must be `true` in production)      |
| `PASSWORD_RESET_TTL_MINUTES`          | `30`                    | Reset link lifetime                                    |
| `APP_URL`                             | `http://localhost:5173` | Web app URL used in email links                        |
| `EMAIL_PROVIDER`                      | `console`               | `console` (log, dev only) or `ses` (Amazon SES)        |
| `EMAIL_FROM`                          | -                       | Verified SES sender (required for `ses`)               |
| `DEFAULT_STORAGE_LIMIT_BYTES`         | `5368709120`            | New user quota (5 GiB)                                 |
| `STORAGE_DRIVER`                      | `local`                 | Where file bytes live: `local` disk or `s3`            |
| `STORAGE_LOCAL_ROOT`                  | `./storage-data`        | Local storage folder (relative to `server/`)           |
| `UPLOAD_TMP_DIR`                      | `./tmp-uploads`         | Temp folder for uploads in progress                    |
| `STORAGE_SIGNING_SECRET`              | -                       | Signs download links; 32+ characters (`local` only)    |
| `S3_BUCKET`                           | -                       | Bucket name (required for `s3`; no access keys needed) |
| `AWS_REGION`                          | `ap-south-1`            | Region for S3 and SES                                  |
| `SIGNED_URL_TTL_SECONDS`              | `300`                   | Download link lifetime (5 min)                         |
| `MAX_FILE_SIZE_MB`                    | `100`                   | Largest single file                                    |
| `MAX_FILES_PER_UPLOAD`                | `20`                    | Files per upload request                               |
| `TRASH_RETENTION_DAYS`                | `30`                    | Trash is emptied automatically after this              |
| `JOBS_ENABLED`                        | `true`                  | `false`: only temp files; `run-jobs.js` does the rest  |
| `ADMIN_EMAIL` / `_NAME` / `_PASSWORD` | -                       | Used only by `db:seed`                                 |

## Project structure

```
clouddrive/
├── .github/                  CI and deploy workflows, deploy scripts, their tests
├── docker-compose.yml        PostgreSQL (dev + test)
├── docs/                     Architecture, planning and performance docs, OpenAPI file
├── infra/                    Terraform: state bucket (bootstrap) and the AWS stack (live)
├── server/                   REST API
│   ├── prisma/               Schema, migrations (incl. hand-written SQL constraints), seed
│   ├── tests/                API tests (auth, files, uploads, folders, trash, shares, admin, ...)
│   └── src/
│       ├── app.js            Express app + middleware order
│       ├── server.js         Startup, background jobs and graceful shutdown
│       ├── config/           env validation, logger, Prisma client
│       ├── routes/           URL → middleware → controller
│       ├── controllers/      HTTP in/out only
│       ├── services/         Business rules (auth, files, uploads, folders, trash, shares, admin, ...)
│       ├── repositories/     Database queries (always scoped to the user)
│       ├── middleware/       auth, roles, CSRF, rate limits, validation, uploads, errors
│       ├── validators/       Zod request schemas
│       ├── storage/          StorageProvider interface: local disk and S3
│       ├── jobs/             Cleanup jobs, in-process scheduler and one-off run
│       ├── email/            Email provider interface: console (dev) and SES
│       └── utils/            AppError, cookies, DTOs, file types, pagination
└── client/                   React web app
    └── src/
        ├── router.jsx        Routes (lazy-loaded pages) and guards
        ├── services/         Axios client (CSRF + silent refresh) and RTK Query base
        ├── store/            Redux store
        ├── features/         auth, files, uploads, preview, shares, admin, ... (API, state, components)
        ├── layouts/          Public, Auth (split screen), App (sidebar + top bar)
        ├── pages/            One component per route
        ├── components/       Shared UI (Button, Input, Alert, ...)
        └── theme/            Light / dark / system theme
```

## API

**Full reference: [docs/openapi.yaml](docs/openapi.yaml)** (OpenAPI 3.1). Import it into
Bruno, Postman or Insomnia for a ready-made request collection; a test
(`server/tests/api-docs.test.js`) fails if a route is added without documenting it.

All responses follow one format:

```jsonc
{ "success": true, "data": { ... } }
{ "success": false, "error": { "code": "NOT_FOUND", "message": "...", "details": [ ... ] }, "requestId": "..." }
```

State-changing requests (`POST`, `PATCH`, `DELETE`) must send the CSRF token from
`GET /api/auth/csrf` in the `X-CSRF-Token` header. Auth tokens travel only in HttpOnly cookies.

| Method | Path                        | Auth | Description                                      |
| ------ | --------------------------- | ---- | ------------------------------------------------ |
| GET    | `/api/health`               | -    | Liveness, and the running version (git commit)   |
| GET    | `/api/health/ready`         | -    | Readiness: database and storage OK (else 503)    |
| GET    | `/api/auth/csrf`            | -    | Issue CSRF token (cookie + body)                 |
| POST   | `/api/auth/register`        | -    | Create account and log in                        |
| POST   | `/api/auth/login`           | -    | Log in                                           |
| POST   | `/api/auth/refresh`         | -    | Rotate refresh token, issue new access token     |
| POST   | `/api/auth/logout`          | -    | End this session                                 |
| GET    | `/api/auth/me`              | ✔    | Current user                                     |
| PATCH  | `/api/auth/me`              | ✔    | Update name                                      |
| POST   | `/api/auth/change-password` | ✔    | Change password, log out other devices           |
| POST   | `/api/auth/forgot-password` | -    | Email a reset link (same response for any email) |
| POST   | `/api/auth/reset-password`  | -    | Set new password from link, log out every device |

**Files, folders, trash and dashboard** (all require login; another user's items always
return 404):

| Method | Path                          | Description                                                             |
| ------ | ----------------------------- | ----------------------------------------------------------------------- |
| GET    | `/api/folders?parentId=`      | Subfolders (no `parentId` = root)                                       |
| GET    | `/api/folders/tree`           | Every folder, for the "Move to…" picker                                 |
| POST   | `/api/folders`                | Create `{ name, parentId? }`                                            |
| GET    | `/api/folders/:id`            | Folder + breadcrumbs                                                    |
| PATCH  | `/api/folders/:id`            | Rename and/or move `{ name?, parentId? }`                               |
| DELETE | `/api/folders/:id`            | Move folder and its contents to trash                                   |
| POST   | `/api/folders/:id/restore`    | Restore with everything trashed along with it                           |
| DELETE | `/api/folders/:id/permanent`  | Delete forever (must be in trash)                                       |
| GET    | `/api/files`                  | `folderId` (or `all`), `q`, `category`, sort, `page`/`pageSize`         |
| POST   | `/api/files/upload`           | Multipart `files` (≤ 20) + `folderId?`; per-file results                |
| GET    | `/api/files/:id`              | File + breadcrumbs                                                      |
| GET    | `/api/files/:id/download`     | 5-minute signed link; `disposition=inline\|attachment`, `redirect=true` |
| PATCH  | `/api/files/:id`              | Rename and/or move `{ name?, folderId? }`                               |
| DELETE | `/api/files/:id`              | Move to trash                                                           |
| POST   | `/api/files/:id/restore`      | Restore from trash                                                      |
| DELETE | `/api/files/:id/permanent`    | Delete forever (must be in trash)                                       |
| POST   | `/api/files/bulk`             | `{ action: trash\|restore\|move\|delete, ids[], folderId? }`            |
| GET    | `/api/trash`                  | Top-level trashed folders and files, with purge dates                   |
| DELETE | `/api/trash`                  | Empty trash                                                             |
| GET    | `/api/dashboard/stats`        | Storage used/limit, usage by category, trash size                       |
| GET    | `/api/dashboard/recent-files` | Newest files (`limit`, default 8)                                       |
| GET    | `/api/dashboard/activity`     | Activity feed (`limit`, `cursor` → `nextCursor`)                        |

**Share links** (owner endpoints require login; someone else's share is always 404):

| Method | Path                                 | Auth | Description                                                                 |
| ------ | ------------------------------------ | ---- | --------------------------------------------------------------------------- |
| POST   | `/api/files/:id/share`               | ✔    | `{ expiresIn: 1h\|1d\|7d\|30d\|never }` (default `7d`) → `{ share, url }`   |
| GET    | `/api/shares`                        | ✔    | My links: `status=active\|expired\|revoked`, `page`/`pageSize`              |
| GET    | `/api/shares/:id`                    | ✔    | One link (the token is never returned again)                                |
| DELETE | `/api/shares/:id`                    | ✔    | Revoke (idempotent)                                                         |
| POST   | `/api/shares/:id/regenerate`         | ✔    | Revoke + new link with the same expiry → `{ share, url }`                   |
| GET    | `/api/public/shares/:token`          | -    | File name, size, type, expiry, `canPreview`. Rate limited per IP            |
| GET    | `/api/public/shares/:token/download` | -    | `disposition=attachment\|inline` → 302 to a signed URL; counts the download |

The `url` with the token is shown **once**. Unknown, revoked, expired, trashed and
suspended-owner links all return the same `404`.

**Admin** (require the `ADMIN` role, else `403`):

| Method | Path                   | Description                                                                         |
| ------ | ---------------------- | ----------------------------------------------------------------------------------- |
| GET    | `/api/admin/stats`     | Users, files, storage, working links, sign-ups (30 days), by category, top users    |
| GET    | `/api/admin/users`     | `q`, `role`, `status`, `sortBy=createdAt\|name\|email\|storageUsed`, pagination     |
| PATCH  | `/api/admin/users/:id` | `{ role?, status?, storageLimit? }`; 409 for self-demotion, last admin, limit < use |

Request/response details for every endpoint are in [docs/openapi.yaml](docs/openapi.yaml);
the original API design and its reasoning are in [docs/PHASE-1-PLAN.md](docs/PHASE-1-PLAN.md#6-api-design).

**Testing and security notes:** [docs/PERFORMANCE.md](docs/PERFORMANCE.md) (EXPLAIN results)
and the security review in [docs/PHASE-1-PLAN.md §0](docs/PHASE-1-PLAN.md#0-progress--how-to-continue).
