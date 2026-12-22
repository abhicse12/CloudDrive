# CloudDrive — Phase 1: Planning & Architecture

> Status: **All 8 phases done. The AWS environment was TORN DOWN on 2026-12-23 to save cost** (it ran
> 2026-12-08 → 2026-12-23: ECS Fargate + RDS + internal ALB + CloudFront, CSP enforced, hourly jobs task, alarms by
> email, CI/CD with the owner's Approve). Only the Terraform state bucket and the $5 budget remain; the Deploy
> workflow is disabled. Rebuild: `infra/README.md` → "Rebuild after a teardown". Next: see §0.7.
> Plan written 2026-11-05 · Progress section last updated 2026-12-23

Contents

0. [Progress & how to continue](#0-progress--how-to-continue) ← **start here in a new session**
1. [Final requirements](#1-final-requirements)
2. [Feature breakdown](#2-feature-breakdown)
3. [Database design & ER diagram](#3-database-design--er-diagram)
4. [System architecture](#4-system-architecture)
5. [Key flows (upload, download, share, trash)](#5-key-flows)
6. [API design](#6-api-design)
7. [Frontend architecture & UI design](#7-frontend-architecture--ui-design)
8. [Security model](#8-security-model)
9. [Project structure](#9-project-structure)
10. [AWS mapping (local → cloud)](#10-aws-mapping-local--cloud)
11. [Development roadmap](#11-development-roadmap)
12. [Decisions needing your confirmation](#12-decisions-needing-your-confirmation)

---

## 0. Progress & how to continue

This section is the hand-off. A new session should read it first, then `README.md`
(setup, scripts, env vars, full API table), then the plan sections it points to.

### 0.1 Status by phase

| Phase                         | Status             | What exists                                                                                          |
| ----------------------------- | ------------------ | ---------------------------------------------------------------------------------------------------- |
| 1. Planning                   | ✅ Done            | This document                                                                                        |
| 2. Backend foundation         | ✅ Done            | Workspaces, Express 5, Prisma 7 + migrations, Docker Postgres, health checks, Vitest                 |
| 3+4. Auth + frontend (merged) | ✅ Done            | Cookie JWT + rotating refresh sessions, CSRF, rate limits; React app, auth pages, landing, settings  |
| 5A. Core backend (B1–B6)      | ✅ Done            | Storage layer, folders, uploads, file actions, trash + jobs, dashboard API                           |
| 5B. Core frontend (U1–U6)     | ✅ Done            | My Files, uploads, selection/menus/move/rename, preview/download, Trash page, dashboard              |
| 6A. Sharing & admin backend   | ✅ Done            | Share links (owner + public), admin users/stats. See §0.2b                                           |
| 6B. Sharing & admin UI        | ✅ Done            | Share dialog, public `/s/:token` page, Shared page, Admin page. See §0.2b                            |
| 7. Testing & optimisation     | ✅ Done            | IDOR sweep, quota concurrency, coverage, security review, EXPLAIN, frontend tidy-ups, OpenAPI. §0.2c |
| **8. AWS deployment**         | ✅ Done, torn down | Ran 12-08 → 12-23: S3, ECR, IAM, SES, VPC, RDS, ECS, ALB, CSP, jobs, alarms, CI/CD. Teardown: §0.7   |
| UI refresh (between 8 steps)  | ✅ Done            | "Champagne Gold" dark-glass design, PR #1 merged (`aba7cec`), deployed 2026-12-11. See §0.2d         |

Tests: end of Phase 5 **220 server + 143 client**; end of Phase 6 **271 + 187**; end of Phase 7 **337 + 211**,
all passing; lint and Prettier clean; production build OK. Coverage (lines): server **96.9%**, client **93.3%**.
Now (2026-12-15): **379 server + 253 client** (incl. 32 WCAG contrast checks and the upload session/timeout tests),
10 `terraform test` runs in 6 files, `npm run test:infra` 66 (CloudFront Function, workflow rules, deploy scripts),
Docker smoke test; all passing, locally and in CI.

### 0.2 Phase 5 steps and commits

| Step  | Commit    | Delivered                                                                                                                                              |
| ----- | --------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| B1+B2 | `54e89fb` | `StorageProvider` + local disk with HMAC-signed URLs (Range support); folders API with breadcrumbs, loop-safe move; ICU collation for name sorting     |
| B3    | `f7a9cc0` | Multer streaming upload, magic-byte type detection, atomic quota reservation, `UPLOADING → ACTIVE/FAILED`; file listing (search, filter, sort, paging) |
| B4    | `8755c4d` | File details, signed download links, rename/move, trash/restore, permanent delete (bytes first), bulk actions                                          |
| B5    | `6f215c4` | Folder trash/restore with shared subtree timestamp, trash page API, empty trash, in-process cleanup jobs                                               |
| B6    | `f3ba91b` | Dashboard stats (one transaction), recent files, activity feed (ID cursor); README API table                                                           |
| U1    | `42402ec` | RTK Query endpoints + cache tags; Dialog, DropdownMenu, Toaster, states, FileIcon                                                                      |
| U2    | `b53b43f` | My Files page: breadcrumbs, grid/list, sort, type filters, search, Load more; URL holds the state                                                      |
| U3    | `d3e23d7` | Upload queue (3 parallel, progress, real cancel), upload dialog, drag-and-drop, new folder; `GET /api/config`                                          |
| U4    | `e82d6a0` | Selection (click/Ctrl/Shift), toolbar, ⋯ + right-click menus, rename, move dialog, trash with Undo, shortcuts                                          |
| U5    | `d524958` | Preview (image, video, audio, PDF, text via Range), downloads; file-specific CSP on signed file responses                                              |
| U6    | `58ac72a` | Trash page, dashboard widgets, live sidebar storage meter                                                                                              |

### 0.2b Phase 6 steps and commits

| Step | Commit    | Delivered                                                                                                                                                      |
| ---- | --------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 6A   |           | **Backend**                                                                                                                                                    |
| A1   | `2a9df88` | Share create (expiry presets) / list (status filter) / get / revoke (idempotent) / regenerate (same expiry, race-safe); `isShared` on file DTOs                |
| A2   | `30d5a75` | Public share info + download (302 to signed URL); one query checks every condition; same 404 for every broken link; atomic count; per-IP limits; URL redaction |
| A3   | `76a80a4` | Admin users list + PATCH; self-protection, last active admin protected with `FOR UPDATE`, limit ≥ usage in one UPDATE; suspend revokes sessions; audit log     |
| A4   | `7b35944` | Admin stats (one transaction, sign-ups per UTC day via `generate_series`); README + this hand-off                                                              |
| 6B   |           | **Frontend**                                                                                                                                                   |
| U1   | `ea68663` | `sharesApi` + `adminApi`, cache tags (trash/delete/rename refresh shares; share changes refresh files); `RequireRole` shows the 404 page                       |
| U2   | `4365a67` | Share dialog (expiry presets, link shown once, Copy with select-text fallback); Share in ⋯ / right-click / toolbar for single files only; shared badge         |
| U3   | `0ca3f65` | Public `/s/:token` page: Download + "Open" (only when `canPreview`), no embedded preview, `no-referrer` + `noindex` meta, one generic error (429 separate)     |
| U4   | `c1c2958` | Shared page: Active/Expired/Revoked tabs in the URL, Downloads + last downloaded, "Turn off" (confirm) and "New link" (shown once), "File in trash" badge      |
| U5   | `e19c912` | Admin page: stat tiles, sign-ups chart (+ screen-reader table), storage by type, top users; users table (URL filters, pages); edit dialog; activity text       |

Decisions made in Phase 6 (all approved):

- Expiry is a preset only (`1h/1d/7d/30d/never`, default `7d`), no custom date.
- Trashing a file **pauses** its links (they work again after restore); permanent delete removes them (cascade).
- Regenerate = revoke + new token with the **same absolute expiry**; only for active links (else 409 `SHARE_NOT_ACTIVE`).
- `accessCount` counts every byte download, **inline "Open" included** (the page loads metadata only; that isn't counted).
  So the UI labels it **"Downloads"**, and the share page must **not** auto-embed a preview.
- Admins can't demote/suspend themselves (409 `CANNOT_CHANGE_OWN_ACCESS`), nobody can remove the last active admin
  (409 `LAST_ADMIN`), and a limit below current usage is refused (409 `LIMIT_BELOW_USAGE`).
- Admin changes are logged as `ADMIN_USER_UPDATED` on the admin's account with `{ name, email, changes: { field: { from, to } } }`.
- Admins see account data and usage only, never anyone's files.
- UI wording: "Turn off" (= revoke) and "New link" (= regenerate); "Share…" is offered for a single file only.
- Admin users table uses numbered pages (20 per page), not "Load more"; all its filters live in the URL.

### 0.2c Phase 7 steps and commits

Phase 7 ran in one go (the user waived per-step approval for this phase only; everything else in §0.4 applied).

| Step | Commit(s)            | Delivered                                                                                                                                                                                             |
| ---- | -------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1    | `d6acefe`            | `tests/idor.test.js`: every owner endpoint with another user's IDs must answer exactly like a random UUID (404); lists/bulk/dashboard leak nothing; admin 403s                                        |
| 2    | `88174bd`            | `tests/quota-concurrency.test.js`: forced-overlap uploads, deletes and empty-trash; `storage_used` always equals the sum of stored files                                                              |
| 3    | `00c193d`, `eafedb7` | v8 coverage (`npm run test:coverage`); tests for signed-but-malicious tokens, EXDEV uploads, cleanup resilience, logout, forgot password; **fix**: logout no longer leaves an unhandled rejection     |
| 4    | `48b3c8c`            | Security review (`tests/security-review.test.js`); **fixes**: stack traces only in `development`, `EMAIL_PROVIDER=console` refused in production, share creation limited to 100/hour/user             |
| 5    | `eb8b9cf`            | EXPLAIN on 150k files (`docs/PERFORMANCE.md`, `server/perf/`); `isShared` and admin file counts now per page (root listing 48 → 18 ms, recent files 48 → 1 ms, admin users 45 → 5 ms); no index added |
| 6    | `0c854d1`            | Uploads aborted and cleared on logout/expiry; a 403 `FORBIDDEN` re-reads `/auth/me` (demoted admin's UI updates); app shell lazy-loaded (−21 kB initial JS)                                           |
| 7    | `6eacb2f`            | `docs/openapi.yaml` (OpenAPI 3.1, every endpoint) + `tests/api-docs.test.js` (routes ⇄ docs, `$ref`s resolve); README                                                                                 |
| 8    | (this commit)        | This hand-off                                                                                                                                                                                         |

**Security review result** (details and reasons: §0.6):

- Fixed: stack traces outside development; console email provider in production (reset links in logs); unlimited
  share creation; logout unhandled rejection; upload queue surviving logout.
- Verified by tests: headers (CSP, frame-ancestors, nosniff, no-referrer, HSTS, COOP, no-store, no x-powered-by),
  CORS allow-list, cookie flags and paths, CSRF, generic 500s, IDOR, signed-token path traversal.
- Not fixed (accepted, see §0.6): `effect` ReDoS via the Prisma CLI, `minimatch` via ESLint, GET download counter,
  reusable 5-minute signed URLs, email enumeration at sign-up.

### 0.2d Phase 8 and UI refresh commits

| Step                      | Commits                                                                                    |
| ------------------------- | ------------------------------------------------------------------------------------------ |
| 1. Docker image           | `5a6fe34`, later `d64ce5c` (RDS CA certs), `cd0d33d` (Debian updates), `d497167` (VOLUMEs) |
| 2. S3 storage provider    | `6478a09`                                                                                  |
| 3. SES email provider     | `cefa2ee`                                                                                  |
| 4. Terraform base         | `2de4aa6` (state bucket), `e25d18a` (files bucket, ECR, task role), `292c0c6` (SES)        |
| 5–6. VPC, RDS             | `3c1f278`, `585102b`                                                                       |
| 7–8. ECS, first deploy    | `ed7e11c`, `7aca4ba`                                                                       |
| 9. ALB + CloudFront + SPA | `6cda34b`; fixes `d497167`, `a95270b` (Zod jitless); `9253f6d` (CSP enforced); `b4a6c09`   |
| UI refresh (PR #1)        | `cda4a6c` (tokens), `eaa28ec` (components), `e2ac44c` (pages), merge `aba7cec`             |
| Upload hang fix           | `49acbe9` (CloudFront HTTP/2 only), `3fea687` (client session check + no-answer timeout)   |
| 10. Jobs + alarms         | `e43bb55` (one-off jobs run), `f6cca68` (Terraform: schedule, 7 alarms, budget)            |
| 11. CI/CD                 | `6b2e497` CI (PR #2), `690da26` OIDC roles (PR #3), `7f53723` deploy workflow (PR #4)      |
| 11.5 drills               | PR #5 OIDC probe (closed), `0d455d0` bad deploy (PR #6) + revert `e2b338e` (PR #7)         |
| Teardown (2026-12-23)     | no code change (`rds.tf` edited locally, reverted); docs in this PR                        |

**UI refresh in short** (design tokens in `client/src/index.css`, AA guard in `client/src/theme/contrast.test.js`):

- Palette "Champagne Gold": `#5c3311 #a66b2e #d1a450 #f2d7a4 #fff5e1`, plus `#94602a` (`#a66b2e` darkened for AA
  button/link text). Light canvas `#fff5e1`; dark canvas warm near-black `#0f0c08` with 25% brown glass.
  Never use `#2e1a05`. Arctic Ice, Teal Ocean and a brown dark canvas were tried and rejected.
- Tokens: `primary` / `primary-hover` / `on-primary` (AA text on buttons), `popover` (OPAQUE: menus, toasts, upload
  tray), `glow`, `focus`, `border-strong` (inputs, 3:1), `danger-solid` (danger buttons). Utilities `glass` (blur:
  cards, sidebar, modals only) and `lift` (hover lift + glow, off with reduced motion). `Card` component.
- Pages: hero CSS radial glows + bright gold heading in dark; glass auth card; dark-glass login panel with gold
  glow (light keeps the gradient); gold logo; softened file-type colours (audio = orange, not gold); gold storage
  bar; full-page drop zone; upload progress toast; empty states; share page card.
- Screenshots were taken with headless Chrome over the DevTools protocol (scratchpad scripts, not in git).

### 0.3 Running it locally

```bash
docker compose up -d --wait   # Postgres: dev on 127.0.0.1:5434, test on 127.0.0.1:5433
npm run dev                   # API on :4000, web app on :5173 (Vite proxies /api)
npm test                      # all tests (server tests use the test DB on 5433)
```

- Port 5432 is taken by a native PostgreSQL 18 service on this machine; that's why dev uses **5434**.
- **Docker Desktop does not start by itself after a reboot.** If tests fail with
  `Can't reach database server at localhost:5433`, start Docker Desktop, then `docker compose up -d --wait`.
- `server/.env` holds real local secrets and is git-ignored; `server/.env.example` lists every variable.
- A local demo account exists in the dev database (its credentials are not stored in git). Since 2026-12-11 it
  holds DUMMY samples the user allowed for UI screenshots: folders "Sample Photos" and "Sample Projects", 8 files
  `Sample-*` (zip, xlsx, mp4, png, docx, pdf, txt, mp3; a few KB each) and a 7-day share link of
  `Sample-Report.pdf`. The user may delete them; never touch any other dev data.

### 0.4 How we work (the user's standing rules)

- Before each phase/step: inspect the workspace, show the plan (structure + steps), **wait for approval**.
- Build incrementally. For each step: explain the purpose, create files, explain important code,
  run tests, fix errors, then stop for approval. **Commit per step only when the user approves.**
- Explain concepts in **Hinglish** in replies; code comments stay in English.
- Production quality: security first, clean layers (routes → controllers → services → repositories).
- Every step ends with a deliberate **"break it" check**: disable the key guard, confirm a test fails, restore it.
- Don't overwrite files without reading them; never hard-code AWS credentials; never expose secrets to the frontend.
- Code lives on GitHub: `origin` = https://github.com/abhicse12/CloudDrive. Check `git status` for what is
  unpushed. Ask before pushing; the user often pushes from their own terminal.
- Commit prefixes: `feat(api)` / `fix(api)` for backend, `feat(client)` / `fix(client)` for frontend, `test`, `perf`,
  `docs`, `chore`. The user pushes; don't push.
- Never read `server/.env`, never touch the dev database's data (use the test DB or a throwaway database).
- AWS: show the exact command/plan and what it changes, then wait for an explicit "yes" for EACH change
  (Terraform apply, image push, S3 deploy, run-task, deletes). A "yes" for one step doesn't cover the next.
  Warn about hourly costs. If `aws` says the session expired, ask the user to run `aws login`.
- **Deploys go through GitHub, not Claude:** merging to `main` starts `.github/workflows/deploy.yml`; the user
  reads the plan on the run's page and clicks Approve. Claude never approves, pushes or merges. Terraform stays
  local (plan, then the user's "yes" for apply). Before an Approve the user may write "approving": Claude then
  watches `/api/health/ready` and the ECS rollout (scratchpad log) to measure downtime.
- UI work: phase by phase, screenshots (dark + light) and the user's choice before the next phase; WCAG AA,
  `prefers-reduced-motion`, no CDN / Google Fonts / external assets (CSP), no heavy new libraries without asking.

### 0.5 Gotchas learned (save time)

- **Prisma `migrate dev` fails non-interactively.** Instead: `npx prisma migrate diff --from-config-datasource
--to-schema prisma/schema.prisma --script` into a new `prisma/migrations/<UTC timestamp>_<name>/migration.sql`,
  then `npx prisma migrate deploy`. CHECK constraints, partial/expression indexes, pg_trgm and ICU collation are hand-written SQL.
- **Migration files must not start with a BOM.** PowerShell 5.1 `Out-File -Encoding utf8` writes one, and the Write tool keeps
  an existing one; Postgres then fails with `syntax error at or near "﻿"`. Strip it (`sed -i '1s/^\xEF\xBB\xBF//' file`),
  run `npx prisma migrate resolve --rolled-back <name>`, then deploy again. Run `npx prisma generate` after enum changes.
- **Don't start a second Vite/API server when the user's `npm run dev` is running.** Check ports 5173/4000 first and
  test against the running servers. A second Vite wiped the shared dep cache once (blank page, `504 Outdated Optimize Dep`;
  fix: restart `npm run dev`, hard refresh).
- In the Bash tool, scripts containing backticks or `${...}` get mangled; use the Edit tool for such changes.
- Zod 4: use `.prefault()` (not `.default()`) when the default must pass through a transform.
- React: `.jsx` files may only export components (react-refresh lint rule); helpers go in `.js` files.
- Client tests: `mockApi()` in `client/src/test-utils/renderWithApp.jsx` fakes the API and records params;
  jsdom lacks `<dialog>.showModal()`, stubbed in `test-utils/setup.js`.
- Concurrency tests must **force** the overlap (e.g. make storage wait until both requests arrive);
  otherwise they can pass by luck. When the code under test holds a row lock (`FOR UPDATE`), give the barrier a
  timeout (see the last-admin test in `server/tests/admin.test.js`), or the correct code deadlocks the test.
- React Hook Form turns **disabled** fields into `undefined`. For a locked field, don't register it (see `EditUserDialog.jsx`).
- Dates in tests: this machine's locale formats "30 Oct", not "Oct 30". Build expected strings with the app's own
  formatter instead of hard-coding them.
- curl against the dev API needs an `Origin: http://localhost:5173` header (CSRF origin check) and a cookie jar
  path that exists; an empty jar variable once made curl write a file named `-b` in the repo root.
- **Prisma's filtered `_count` include is a performance trap**: it LEFT JOINs an aggregate over the WHOLE related
  table. For per-row counts on a page, run a second query for just those IDs (`withShareState`, `withFileCounts`).
- **Partial indexes don't help Prisma queries on enum columns**: Prisma sends `status = CAST('ACTIVE'::text AS
"FileStatus")`, which the planner can't match to `WHERE status = 'ACTIVE'`. Prove every index with EXPLAIN.
- For EXPLAIN work, `server/perf/run.sh` captures the app's real SQL via Postgres statement logging on a throwaway
  database; it applies migration SQL with `psql`, because `prisma.config.js` loads `.env` from the current folder.
- `env.js` loads `server/.env` unless `NODE_ENV=test`. Test config rules with `parseEnv({...})`, never with a child
  process in production mode (it would read the real `.env`).
- PowerShell 5.1 `Set-Content -Encoding utf8` also writes a BOM (any file type). Use `[IO.File]::WriteAllText` or
  the Edit tool.
- npm `overrides` were ignored for a transitive dependency in this workspace setup (lockfile kept the old version);
  don't fight it with lockfile surgery, it churned the lockfile.
- Lazy routes can take more than Testing Library's default 1 s under a full run: pass `{ timeout: 5000 }` to
  `findBy*` (see `client/src/router.test.jsx`).
- Running an external tool via `npx` (e.g. an OpenAPI linter) was blocked by the permission system; ask the user.
- **Docker + npm workspaces:** `npm ci --omit=dev` still installs the Prisma CLI (an optional PEER of `@prisma/client`,
  flagged `devOptional`), so the image also needs `--omit=optional`. Never `--omit=peer`: it drops direct dependencies
  that are also someone's peer (express, pg, zod). React gets in as a "peer" too and is removed explicitly.
  `server/docker/smoke-test.sh` catches all of these.
- **TLS to RDS needs two URL formats** (`server/docker/tls-test.sh` proves each): the app's `pg` driver uses
  `sslmode=verify-full&sslrootcert=<bundle>`; Prisma's migration engine silently IGNORES those (it connected with an
  untrusted CA) and needs `sslmode=require&sslcert=<ca>&sslaccept=strict`, and it reads only the FIRST certificate of
  the file, so it gets the single ap-south-1 root extracted from the bundle at build time.
- Prisma downloads the migration engine for the OpenSSL it finds at install time: install `openssl` in the build
  stage too, or it fetches another engine at migration time (fails with a read-only filesystem).
- Docker: `ADD <url>` creates files with mode 0600; `COPY --chmod` also applies to a folder it creates (a 0444
  folder can't be entered). `chmod` in the source stage instead. `--tmpfs` is root-owned (pass `uid=1000,gid=1000`),
  but don't use that to mimic Fargate: it hid the EACCES below. The smoke test uses anonymous volumes instead.
- Git Bash: `MSYS_NO_PATHCONV=1` (for docker `/app/...` paths) breaks Windows programs that get `/tmp/...` paths
  (openssl); use `cygpath -m` paths (`C:/...`), which both understand.
- **ECR login on Windows:** `docker login` fails (`The stub received bad data`): the ECR token (~2.8 KB) is longer
  than Credential Manager allows. Use the ECR credential helper via `credHelpers` (see `infra/README.md`). Docker
  Desktop ships an old `docker-credential-ecr-login` first on PATH, so the user's copy is named `…-ecr-login-v13`.
  Claude's shell may have an old PATH: prefix `PATH=/c/Tools/ecr-helper:$PATH`.
- **buildx pushes an image INDEX by default** (image + provenance attestation as untagged children): the ECR scan
  isn't on the tag and the untagged-images lifecycle rule could expire a child. Build with
  `--provenance=false --sbom=false`. Deleting an index tag leaves its children behind (delete them by digest).
- The official `node:*-slim` image lagged Debian security fixes (7 critical); the Dockerfile's `os` stage runs
  `apt-get upgrade`, and release builds use `--no-cache-filter os`.
- Under ARM64 emulation, `node -e` takes ~5 s to start, so Docker's 3 s HEALTHCHECK times out; the emulated smoke
  run needs `--health-timeout 15s` (real Graviton: milliseconds; ECS uses 5 s).
- RDS reports a parameter left at its default (`rds.force_ssl=1` on PG17) with apply method `pending-reboot`;
  writing `immediate` in Terraform causes a permanent plan diff.
- CloudWatch logs through the AWS CLI on Windows: `--output text` fails on Unicode (`charmap` codec); use
  `--output json` with `PYTHONUTF8=1` and print with Node.
- **Fargate volumes are EMPTY and root-owned (755)**, hiding the image's folder at that path: uploads failed with
  EACCES in `tmp-uploads` although the image `chown`s it to `node`. Declaring the path as a Dockerfile `VOLUME`
  makes Fargate copy the image's folder (owner + mode) into the volume. Every ECS `containerPath` must be a
  `VOLUME`; the smoke test checks it.
- **New AWS accounts can't create CloudFront distributions** until AWS Support verifies the account (403
  `Your account must be verified…`, only at apply time; plan and tests can't see it). The apply stops half-way;
  the rest is created by a fresh plan after verification.
- **Zod 4 and CSP:** Zod probes for eval with `Function('')` and JIT-compiles object schemas with `new Function`;
  without `'unsafe-eval'` the browser reports a violation. `z.config({ jitless: true })` in `client/src/zodConfig.js`,
  imported FIRST in `main.jsx` (test: `zodConfig.test.js`). The bundle must hold one Zod copy (one global config).
- Git Bash rewrites AWS CLI arguments that start with `/` into Windows paths (log group `/ecs/...`, invalidation
  paths `/index.html`): prefix those commands with `MSYS_NO_PATHCONV=1`.
- `TRUST_PROXY` counts proxies: CloudFront + ALB = `2`. App logs don't record client IPs (only the `sessions`
  table does), so checking it needs a database query.
- **CloudFront over HTTP/3 lost early responses** (2026-12-11): uploads hung forever after the session's access
  token expired. The API answered 401 in 1 ms, before reading the body, and over HTTP/3 that response never
  reached the browser (HTTP/2: ~100 ms; curl uses HTTP/2, so it looked fine). Fixes: `http_version = "http2"`
  (edge test guards it), the client checks `/auth/me` (refreshing if needed) before an upload batch, and an
  upload fails if the server stays silent 2 min after the last byte. Reproduce such issues with headless Chrome
  (h3 by default, `--disable-quic` for h2), not curl.
- **Translucent `bg-surface` (glass) under overlays shows the page through them**: menus, toasts and trays use the
  opaque `bg-popover` token. Blur (`glass`) only on cards, the sidebar and modals.
- When a colour pair changes, run `npm test -w client`: `client/src/theme/contrast.test.js` parses `index.css` and
  checks every text/background pair for WCAG AA in both themes. White text on `#a66b2e` or on `#d1a450` fails.
- On Windows, Python scripts that edit repo files must write with `newline=''`, or every line gets CRLF (the repo
  and Prettier use LF). The Edit tool is fine.
- Screenshots of the dev app (headless Chrome over CDP): log in through the real form, then move with in-app links.
  A full page reload right after an API-only login went back to `/login` in dev (not investigated; production
  login and refresh work).
- Throttled-upload screenshots: going offline did NOT stop an upload already in flight (it finished and had to be
  deleted). Close the browser while still throttled instead, then check the account's files through the API.
- **A container's temp folder is private**: the scheduled jobs task can't clean the API's `tmp-uploads`. So
  `cleanupTempFiles` (`LOCAL_JOBS`) always runs in the API; `JOBS_ENABLED=false` only moves the `SHARED_JOBS` out.
- The `jobs_run_succeeded` event in `server/src/jobs/runOnce.js` is what the `jobs-not-running` alarm counts.
  Rename it only together with the metric filter in `alarms.tf` (a `terraform test` compares them).
- **AWS Budgets and credits:** a budget that leaves credits out alerts on usage; one that includes them shows ~$0.
  The FORECAST ignores future credits either way, so a forecast alert on a credits-included budget always fires.
- `terraform test -filter=tests/x.tftest.hcl` matches nothing on Windows and still says "Success! 0 passed":
  run the whole suite, and read the count.
- New CloudWatch alarms with `ok_actions` send one "OK" email each when created (INSUFFICIENT_DATA → OK).
- SNS topics for alarms: don't encrypt with the AWS-managed `aws/sns` key, CloudWatch can't publish through it.
- **GitHub Actions + AWS (Step 11):**
  - This repository was created after GitHub switched to immutable OIDC subjects, which contain the owner and
    repository IDs: `repo:abhicse12@160418290/CloudDrive@1448315376:...`. A trust policy with the plain
    `repo:abhicse12/CloudDrive` never matches. Check: `curl https://api.github.com/repos/abhicse12/CloudDrive/actions/oidc/customization/sub`.
  - Which identity tried to log in, accepted or refused: CloudTrail `AssumeRoleWithWebIdentity` events
    (`userIdentity.userName` = the `sub`). Job logs need a GitHub login even in a public repo (API → 403);
    annotations (`/check-runs/<job>/annotations`) are public and carry the error lines.
  - `.terraform.lock.hcl` needs Linux checksums for CI (`terraform providers lock -platform=linux_amd64 ...`);
    `terraform test` in CI runs on `mock_provider "aws"` (`infra/live/tests/mocks`), without credentials.
  - `track_latest = true` on the task definitions: the workflow registers versions Terraform didn't make. After a
    FAILED API deploy the newest version is the broken one, so `terraform plan` shows a replacement until the next
    successful deploy or rollback. The deploy bases a new version on what the service RUNS, never on the newest.
  - A run waiting for Approve holds the `deploy` concurrency group: the next merge or a rollback waits (and a
    second waiting run replaces the first). Reject a stale run to let the next one start.
  - ECS rollout: while old and new tasks overlap (~1 min) both answer, so `/api/health` alternates versions. The
    circuit breaker gave up on a crashing version after 3 failed tasks in ~5 min; the old task kept serving.
  - ECS times (`createdAt`) come in local time (+05:30) from the CLI: compare as epoch seconds, never as strings.
- **Teardown (2026-12-23):**
  - The Tag Editor / `resourcegroupstaggingapi get-resources` still listed deleted resources (cluster, security
    groups, VPC endpoint, stopped tasks) after the destroy: it lags. Check each service's own API instead.
  - `aws ecs list-task-definitions --family-prefix` needs the FULL family name (`clouddrive-dev-api`); a partial
    prefix (`clouddrive`) silently returns nothing. Deleted revisions stay `DELETE_IN_PROGRESS` for a while.
  - RDS `deletion_protection` changes apply at once, even with `apply_immediately = false`.
  - The Cost Explorer API costs $0.01 per request; one daily, grouped-by-service call is enough.

### 0.6 Known follow-ups and accepted risks

Accepted in the Phase 7 security review (with the reason):

- **`npm audit`: 3 high (`effect` ReDoS, GHSA-7589-6fvf-x4pw)** via `prisma` → `@prisma/config`. Only the Prisma
  CLI loads it, on our own config file; no request input reaches it, and the runtime `@prisma/client` doesn't use it.
  The suggested fix downgrades Prisma to 6 (breaking), and an npm override didn't take. Re-check on the next Prisma upgrade.
- **`npm audit`: moderate (`minimatch`)** via ESLint: dev-only, input is our own glob patterns. ESLint 10.15 fixes
  it but was only 10 days old at review time; upgrade later.
- **`npm audit`: critical (`cross-spawn` 7.0.6, GHSA-ghv9-86vm-4v8m**, command injection on Windows when spawning
  batch files; seen 2026-12-03) via ESLint and the Prisma CLI: dev-only, not in the runtime image. The fixed 7.1.x
  releases were only days old, so **update after ~2 weeks** (mid-December 2026) in a separate `chore` commit.
- **The public download counter is a GET**, so another site could inflate "Downloads" with `<img src=…>`. It's only a
  counter (no data leaves without the token); making it a POST would break plain `<a href>` downloads.
- **Signed file URLs can be reused for their 5 minutes** without a limit (bandwidth only). In AWS they become S3
  pre-signed URLs, which behave the same; CloudFront/S3 take the load.
- **Sign-up reveals whether an email is registered** (409 `EMAIL_TAKEN`): a usability trade-off, rate limited
  (5/hour/IP). Login and password reset don't reveal it.
- **OpenAPI file not linted with a full OpenAPI validator** (running one via `npx` was blocked). Prettier parses the
  YAML and `tests/api-docs.test.js` checks routes and `$ref`s. Optional: `npx @redocly/cli lint docs/openapi.yaml`.
- Performance limits (numbers in `docs/PERFORMANCE.md`): shares list for very heavy sharers (needs `shares.user_id`),
  search across very many files (`btree_gin` index helps there but hurts elsewhere), admin stats are full scans
  (cache them if the platform grows).

Still open:

- Jobs task: the first live run (2026-12-13) had nothing to delete, so its `s3:DeleteObject` permission is proven by
  tests only. Check the `purgeTrash` result in the `jobs/` log streams once 30-day-old trash exists.
- One jobs run handles at most 500 stale uploads, 100 trashed folders and 500 trashed files, now hourly (it was every
  15 minutes). Loop until empty if the app grows.
- **Credits:** Free plan, $132.51 left on 2026-12-13; the plan itself expires on 2027-05-03. Since the teardown
  (2026-12-23) CloudDrive uses almost none (state bucket only). A rebuild costs ~$45/month again: check the credits
  left and the plan's end date first. Other, unrelated projects share this AWS account: never touch them.
- **`dd10575` is the deliberately crashing drill image** (step 11.5 C). It is a commit of `main`, so the rollback
  checks would accept the tag: never roll back to it. **dd10575 deleted on 2026-12-15 (both repos), api:6
  deregistered** (by digest, with the user's "yes"), so a rollback to it stops before anything changes ("No image
  with tag dd10575 in ECR"). After a rebuild it is still a commit of `main`: never build or deploy it.
- Deploy workflow: the API's container definition (incl. `EMAIL_FROM`) passes through the deploy job; the script
  never prints AWS answers, but read new error messages with that in mind (the logs are public).
- Folder download (ZIP) is not supported; Download is offered for files only.
- The client-side quota pre-check can be slightly pessimistic near the limit (the server is authoritative).
- `publicShareLimiter` / `publicDownloadLimiter` (like every other limiter) use an in-memory store: with several
  API servers each counts separately. They need a shared store (Redis / ElastiCache) in Phase 8.
- ALB and CloudFront **access logs record full URLs**, so share tokens in `/s/<token>` and
  `/api/public/shares/<token>` would be written there. Both are OFF (Step 9). If they are ever turned on:
  restrict and expire those log buckets, or strip the path/query in a CloudFront log configuration.
- **Verified 2026-12-10:** rate limits see the real client IP with `TRUST_PROXY=2`. A one-off ECS task (API
  image, command override, `BEGIN READ ONLY`, masked output) read the latest `sessions.ip`: 3/3 public (the
  user's IPv6 address, as the browser reaches CloudFront over IPv6), 0 private; task exit code 0.
- Phase 8, S3 driver: pre-signed S3 responses **can't carry our file CSP or `nosniff`** (the local
  `/api/storage` route sends both). Still safe because only safe types are inline, with a safe Content-Type, from a
  different origin with no cookies. To get the headers back, serve files through CloudFront with a response-headers
  policy (CloudFront step).
- Phase 8, files bucket: the text preview `fetch`es the signed URL with a `Range` header, so the bucket needs a CORS
  rule: `GET`/`HEAD` from `APP_URL` only, expose `Content-Range`. `<img>`, `<video>` and downloads don't need CORS.
  The task role needs `s3:ListBucket` too, or a missing key answers 403 instead of 404.
- Phase 8, email (SES): the account is in the **SES sandbox** (verified recipients only, 200/day, 1/s), and the
  sender is a verified Gmail address without a custom domain. SPF/DKIM can't align with gmail.com, so mail may land
  in spam (Gmail's DMARC is `p=none`; a Yahoo sender would be rejected, `p=reject`). Confirmed on 2026-12-03:
  the `npm run test:ses` email landed in Gmail's spam folder. Upgrade path: a domain with Easy
  DKIM + custom MAIL FROM + DMARC, then request production access, and before that add bounce/complaint handling
  (configuration set → SNS), or SES may pause sending.
- The category palette (Phase 5) fails the dataviz validator's chroma floor for "Other" (slate, on purpose) and warns on
  CVD/contrast for some pairs. Every chart that uses it therefore labels each category in text (kept in Phase 7).
- The admin page was tested with unit tests and a production build only; the dev demo account isn't an admin, so
  check it in the browser with the seeded admin account.
- UI refresh: the admin page, dashboard cards, settings and trash got the new tokens (colours, glass where they used
  the shared styles) but no page-specific redesign; check them in the browser with the gold theme.
- Upload hang fix (2026-12-11): verified with a headless 300 KB no-login upload (401 in ~50 ms over HTTP/2), and
  **confirmed by the user in a browser on 2026-12-13: PASS** (upload worked from a tab idle for 15+ min, after the
  access token had expired).
- Dev only: a full page reload right after an API-only login went back to `/login` (seen in headless Chrome,
  maybe the StrictMode `getMe` abort). Not investigated.

### 0.7 Where to continue: Phase 8 (AWS deployment)

Phases 1–7 are complete. Phase 8 moves the app to AWS (§10 has the local → AWS mapping, §11 row 8 the deliverables).
It's the main learning phase, so it goes in **small sub-steps, each explained and approved** (back to the normal
§0.4 rules). AWS costs money: free-tier sizes, and `terraform destroy` instructions for every resource.

**Account rules.**

- The AWS account is on the Free plan with credits.
- **Never enable IAM Identity Center/SSO or AWS Organizations.** Doing so can upgrade the plan and expire the credits.
- The CLI uses an IAM user via `aws login` (default profile). Terraform reads those credentials directly.
- No access keys in any file.
- Every apply or destroy needs the plan shown first and an explicit "yes".

**Done so far.**

- Step 1 (Dockerfile + `server/docker/smoke-test.sh`).
- Terraform setup (`infra/`, see `infra/README.md`):
  - `infra/bootstrap` created the state bucket `clouddrive-tfstate-<account-id>` (versioned, SSE-S3, Block Public Access, HTTPS-only, old versions expire after 30 days);
  - `infra/live` stores its state there with S3-native locking. Its bucket name lives in the gitignored `backend.hcl`.
- Applied in `infra/live` (2026-12-08), each with `terraform test` guard rails: files bucket, ECR repositories,
  API task role, SES sender identity, VPC + security groups, **RDS** (private, TLS forced, password write-only),
  **ECS** (cluster, API service with 1 ARM64 task, migration task definition, least-privilege execution role, three
  write-only SSM parameters). Running image `cd0d33d`; migrations applied by the one-off task; no secrets in state;
  `plan` shows no drift.
- **Step 9 (applied 2026-12-10): LIVE at `https://d1hny9mjg573c.cloudfront.net`** (`terraform output app_url`).
  Internal ALB reached only through a CloudFront VPC origin; private SPA bucket via OAC; SPA routing function;
  `TRUST_PROXY=2`; the CloudFront URL is the only production origin. CloudFront first needed AWS Support's
  account verification (§0.5). Fixes found by the end-to-end check: uploads hit EACCES on Fargate (`d497167`,
  Dockerfile `VOLUME`), and Zod's eval probe triggered a CSP report (`a95270b`, jitless). CSP then switched from
  report-only to **enforced**. Image at that point: `d497167` (task definition `clouddrive-dev-api:3`); `cd0d33d` stays
  in ECR as a rollback image.
- Browser end-to-end check passed (user, 2026-12-10, incognito): register/login, upload, preview, download,
  rename, delete/restore, share link, theme reload, no CSP violations. `curl`: `/api/health/ready` 200 (DB + S3),
  security headers on every page, `http` `/api/*` → 403, direct S3 → 403, assets `immutable`.
- **2026-12-11:** client IP behind CloudFront + ALB verified (§0.6). UI refresh merged and deployed (§0.2d).
  Upload hang found and fixed: CloudFront now serves **HTTP/2 only** (`49acbe9`, applied) and the client checks the
  session before uploading + fails uploads the server never answers (`3fea687`, deployed). §0.5 has the story.
- **Step 10 (applied 2026-12-13): background jobs + alarms.**
  - `jobs.tf`: EventBridge schedule `clouddrive-dev-jobs` (minute 10 of every hour) → one ECS task, same image,
    `node src/run-jobs.js`. First scheduled run: exit code 0, about 40 s.
  - `alarms.tf`: 7 alarms → SNS topic `clouddrive-dev-alerts` → email (confirmed), on failure and on recovery.
    Test alarm on `api-5xx` (2026-12-13): ALARM, then OK by itself after ~100 s; both emails arrived.
  - `api_desired_count=0` also pauses the schedule and mutes `api-down`, `alb-5xx` and `jobs-not-running`.
  - Budgets: `clouddrive-dev-monthly-usage` ($60, ignores credits, Terraform) and "My Monthly Cost Budget" ($5,
    includes credits = real money only, made by hand, actual-cost alerts only). "My budget 10" was deleted.
  - Browser check on the new image passed (user): login, upload, image preview.
- **Step 11 (2026-12-14/15): CI/CD with GitHub Actions + OIDC, no access keys, no GitHub secrets.**
  - `ci.yml` on every PR (lint, both test suites with Postgres, ARM64 images + smoke test, Terraform tests,
    workflow rules); the ruleset `protect-main` requires "CI passed". `deploy.yml` calls it again on `main`.
  - `github.tf`: OIDC provider, roles `clouddrive-dev-gha-build` (only `main`: push images, read versions) and
    `clouddrive-dev-gha-deploy` (only environment `production`, whose only reviewer is the user and only branch is
    `main`: task definitions, update the API service, run the migrate task, SPA upload + invalidation, versions).
    Exact-match trust (`StringEquals` on `aud` + `sub`); the IAM simulator denies everything else.
  - `deploy.yml` + `.github/scripts/{release-plan,deploy}.mjs` (no npm packages in jobs with AWS access): deploys
    only what changed since the LIVE versions in SSM `/clouddrive/dev/deployed/{image-tag,web-version}` (Terraform
    reads the image tag too, so no more `-var image_tag`). Order: checks → migrations (only if new) → API rolling →
    `/api/health/ready` + version through CloudFront → jobs definition → web app (CSP hash checked first) → save
    versions. Rollback: Run workflow with a tag (format, a commit of `main`, `e43bb55` or newer, both images in ECR).
  - Version: `GET /api/health` → `version`; Settings → Account → Version (`Web … · API …`); `e43bb55` says none.
  - **Proven live (11.5):** PR and other-branch logins refused by AWS (CloudTrail) and `production` refused by GitHub;
    3 bad rollback tags stopped before Approve with AWS unchanged; a crashing API version (`dd10575`) was stopped by
    ECS with 0 failed checks out of 69 (old task kept serving), jobs stayed on `cfde735` and the next hourly run
    passed; the revert deployed nothing; rollback to `e43bb55` and back to `cfde735`: 0 failed checks each, then
    `terraform plan` No changes.
- **Teardown (2026-12-23), each step with the user's "yes"** (the demo video was recorded first):
  1. Read-only inventory: 90 resources in `infra/live` state; outside Terraform only task definition revisions,
     2 automated RDS snapshots, service-owned network interfaces and CloudFront's own security group. Cost before:
     ~$1.47–1.50/day (RDS, ALB, ECS, public IPv4).
  2. Files bucket listed (5 files, 5.5 MB; the user had copies). No final RDS snapshot (demo data only).
  3. The user disabled the Deploy workflow in GitHub (API: `disabled_manually`, no run waiting).
  4. `deletion_protection = false` applied alone (saved plan, 1 change), verified with `describe-db-instances`.
  5. Saved `plan -destroy` (90) applied 03:02–03:18 IST: no errors, no `DependencyViolation`. `rds.tf` reverted.
  6. Verified with each service's API (ap-south-1 + global): nothing with "clouddrive" in the name or tag left
     except the state bucket; no network interfaces, Elastic IPs, snapshots, log groups, IAM roles, OIDC provider
     or CloudFront resources. 18 task definition revisions (api 1–8, jobs 1–4, migrate 1–6) deregistered and
     deleted. AWS service-linked roles (ECS, ELB, RDS, CloudFront) kept: AWS-owned, free.
- **What is left in AWS:** only the state bucket `clouddrive-tfstate-<account>` (under a cent a month, kept for a
  rebuild) and the hand-made $5 budget. **Nothing runs, no hourly costs.**
- **What ran until 2026-12-23** (ap-south-1, account `<account>`), for the record:
  - CloudFront `EJYNX5R80ACZR` → `https://d1hny9mjg573c.cloudfront.net` (gone; a rebuild gets a new URL).
  - SPA build of `cfde735`; ECS service `clouddrive-dev-api` (1 ARM64 task, `cfde735`, task definition
    `clouddrive-dev-api:8`); jobs `clouddrive-dev-jobs:4`. Images in ECR were `cfde735`, `e43bb55`, `d497167`,
    `cd0d33d`; dd10575 deleted on 2026-12-15 (both repos), api:6 deregistered.
  - RDS `clouddrive-dev`, internal ALB, files bucket, SES (sandbox), GitHub OIDC provider + `gha-*` roles, SSM, alarms.
  - Cost while running: ~$45/month (RDS ~$0.021/h, API task + public IP ~$0.012/h, ALB ~$0.024/h).
- **Deploys:** the Deploy workflow is **disabled**; merges to `main` run CI only. After a rebuild: Enable it in
  GitHub, then merge a PR and Approve as before (`infra/README.md` → "Deploy a new version").

**Start of the next session (checklist).**

1. Read this §0 (you are here), then `git status` / `git log origin/main -1` (the user pushes; check for unpushed commits).
2. Start Docker Desktop, `docker compose up -d --wait`; check whether the user's `npm run dev` is already running.
3. Before any AWS command: ask the user to run `aws login`, check with `aws sts get-caller-identity`.
4. ~~Idle-tab upload check~~: passed on 2026-12-13 (§0.6).
5. AWS is torn down: work that needs it starts with `infra/README.md` → "Rebuild after a teardown" (with the
   user's "yes", ~$45/month again). Local development and CI don't need AWS.

**Next (each a small, approved sub-step, in this order).**

1. ~~Step 10: background jobs + alarms~~: done on 2026-12-13 (see above).
2. ~~CI/CD with GitHub Actions + OIDC~~: done on 2026-12-15 (see above).
3. Custom domain (ACM, HTTPS on the ALB hop, TLS 1.2 minimum) — optional, needs a domain and a rebuild.
4. ~~Teardown~~: done on 2026-12-23 (see above; state bucket kept for a rebuild).
5. `cross-spawn` chore (mid-December 2026, §0.6), ESLint `minimatch` upgrade. Through a PR (CI only while Deploy is disabled).

6. Inspect the workspace, then propose the Phase 8 step plan and **wait for approval**. Suggested order:
   1. **Dockerfile** (multi-stage, non-root, `npm ci --omit=dev`, healthcheck on `/api/health`) + local `docker run`.
   2. **`S3StorageProvider`** (same interface as `LocalStorageProvider`: upload, download, delete, getMetadata,
      checkHealth, getSignedUrl via S3 pre-signed URLs; `STORAGE_DRIVER=s3` already removes `/api/storage`).
      Test it against S3 itself or a local S3 emulator; keep `tests/hardening.test.js`-style tests.
   3. **SES email provider**. Required: production now **refuses** `EMAIL_PROVIDER=console` (`env.js`).
   4. **Terraform** in `infra/`: IAM (task role with access to this bucket only, no access keys) → S3 (private,
      Block Public Access, SSE) → VPC + security groups → RDS (private subnets) → ECR/ECS Fargate + ALB →
      CloudFront (`/` → SPA bucket, `/api/*` → ALB) + ACM + Route 53 → CloudWatch logs/alarms → Secrets Manager.
   5. **CI/CD** (GitHub Actions): lint, both test suites with a Postgres service, build, push image, deploy.
7. Production settings the code already enforces or expects: `NODE_ENV=production`, `COOKIE_SECURE=true` (enables
   the `__Host-` CSRF cookie), `BCRYPT_ROUNDS>=12`, `EMAIL_PROVIDER` not `console`, `TRUST_PROXY=2` behind CloudFront + ALB
   (rate limits use the client IP), `CORS_ORIGINS` and `APP_URL` = the real domain.
8. Phase 8 items from §0.6: a **shared rate-limit store** (ElastiCache/Redis) once there is more than one task;
   ~~background jobs as one scheduled task~~ (Step 10);
   **ALB/CloudFront access logs** contain share tokens (restrict + expire those buckets, or strip paths);
   run **migrations** as a one-off task with `prisma migrate deploy` (no `.env` file exists there);
   re-run **`server/perf/run.sh`** against an RDS copy (never production data) and compare with `docs/PERFORMANCE.md`;
   CloudFront `Referrer-Policy: no-referrer` on `/s/*` is done (Step 9).
9. Keep the working rules in §0.4 and the gotchas in §0.5.

---

## 1. Final requirements

### 1.1 Functional requirements

| Area      | Requirement                                                                                                                                                                                   |
| --------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Accounts  | Register, log in, log out, view/update profile, change password, forgot/reset password (backend-ready; email sent via a pluggable provider that logs to the console locally).                 |
| Files     | Single and multiple upload with progress, size and type validation, download, inline preview (image, PDF, video, audio, text), rename, move, soft delete (trash), restore, permanent delete.  |
| Folders   | Create, rename, move, delete (to trash), restore, nested to any depth, breadcrumb navigation. Folder names unique per parent (case-insensitive).                                              |
| Browse    | Grid and list views; search by name; filter by category (image, video, audio, document, archive, other); sort by name, size, date; pagination.                                                |
| Sharing   | Read-only public links for **files**, optional expiry, revoke, copy link, list my shares, access counter. Public page reveals only that file's name, size, type and download button.          |
| Storage   | 5 GB default quota per user; used / remaining / percent; file count; usage by category. Uploads over quota rejected. Trash counts toward quota (like Google Drive) until permanently deleted. |
| Dashboard | Storage card, recent files, category breakdown, recent activity, quick upload.                                                                                                                |
| Admin     | Total users, files, storage; user list with search/pagination; change a user's role, quota, or suspend them.                                                                                  |
| Landing   | Hero, intro, features, how it works, plans (no payments), FAQ, footer.                                                                                                                        |

### 1.2 Non-functional requirements

| Concern       | Target                                                                                                                                             |
| ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Security      | OWASP-aligned: HttpOnly cookies, CSRF protection, rate limiting, Helmet, strict ownership checks, no secrets in the client, private storage.       |
| Portability   | Storage, email and job-queue behind interfaces → swap Local → S3 / SES / SQS via config only.                                                      |
| Statelessness | API servers keep no local state that matters (sessions in DB, files in a provider) → horizontally scalable behind an ALB later.                    |
| Consistency   | Quota and file metadata never drift from stored objects; failed uploads are rolled back; a cleanup job repairs anything left behind after a crash. |
| Observability | Structured JSON logs (pino) with request IDs → CloudWatch-ready. `/api/health` and `/api/health/ready` endpoints for load balancers.               |
| Config        | All config from environment variables, validated at startup with Zod (app refuses to boot with bad config).                                        |
| Quality       | ESLint + Prettier, Vitest + Supertest API tests against a real test database.                                                                      |
| UX            | Responsive (mobile → desktop), light + dark mode, loading / empty / error states everywhere.                                                       |

### 1.3 Out of scope (initially)

Real payments, file versioning, collaborative editing, sharing _folders_ publicly, sharing with specific users (invite to folder), virus scanning, server-side thumbnails. The schema leaves room for each; thumbnails and virus scanning are natural Phase 8 Lambda exercises.

---

## 2. Feature breakdown

Each epic lists the backend and frontend pieces it needs. The phase number shows when it's built.

| #   | Epic                | Backend                                                                                       | Frontend                                                                                          | Phase |
| --- | ------------------- | --------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------- | ----- |
| E1  | Foundation          | Express app, config validation, Prisma, Docker Postgres, logger, error handler, health checks | —                                                                                                 | 2     |
| E2  | Auth                | Register, login, refresh, logout, me, CSRF, rate limits, `requireAuth`, `requireRole`         | —                                                                                                 | 3     |
| E3  | App shell           | —                                                                                             | Vite, Tailwind, router, layouts (public / auth / app), theme toggle, API client, protected routes | 4     |
| E4  | Auth UI             | Forgot/reset password endpoints                                                               | Login, register, forgot, reset pages with RHF + Zod, password toggle                              | 4     |
| E5  | Landing             | —                                                                                             | Landing page sections                                                                             | 4     |
| E6  | Folders             | CRUD, move with cycle check, breadcrumbs, soft delete subtree                                 | Folder grid, create/rename dialogs, breadcrumbs                                                   | 5     |
| E7  | Uploads             | Multer streaming, type sniffing, quota reservation, StorageProvider, status machine           | Upload dialog, drag & drop, per-file progress, cancel                                             | 5     |
| E8  | Browse              | List/search/filter/sort/paginate                                                              | Grid/list views, toolbar, context menu, multi-select                                              | 5     |
| E9  | Download & preview  | Signed URLs, range requests, safe content-disposition                                         | Preview modal (image/PDF/video/audio/text)                                                        | 5     |
| E10 | Trash               | Trash list, restore, permanent delete, empty trash, 30-day purge job                          | Trash page                                                                                        | 5     |
| E11 | Dashboard & storage | Stats, category usage, recent files, activity log                                             | Dashboard widgets                                                                                 | 5     |
| E12 | Settings            | Update profile, change password                                                               | Settings page                                                                                     | 5     |
| E13 | Sharing             | Create/list/revoke, public metadata + download                                                | Share dialog, Shared page, public `/s/:token` page                                                | 6     |
| E14 | Admin               | Stats, users list, update user                                                                | Admin dashboard                                                                                   | 6     |
| E15 | Hardening           | Tests (auth, ownership, quota, sharing), security review, indexes, query tuning               | Error boundaries, code splitting                                                                  | 7     |
| E16 | AWS                 | S3 provider, SES, Terraform, ECS/EC2, RDS, CloudFront…                                        | Build for CloudFront                                                                              | 8     |

---

## 3. Database design & ER diagram

### 3.1 ER diagram

```mermaid
erDiagram
    User ||--o{ Folder : owns
    User ||--o{ File : owns
    User ||--o{ Session : "has"
    User ||--o{ PasswordResetToken : "has"
    User ||--o{ ActivityLog : "generates"
    Folder ||--o{ Folder : "parent of"
    Folder ||--o{ File : contains
    File ||--o{ Share : "shared via"

    User {
        uuid id PK
        string name
        string email UK "stored lower-cased"
        string passwordHash
        enum role "USER | ADMIN"
        enum status "ACTIVE | SUSPENDED"
        bigint storageUsed "bytes, includes reservations"
        bigint storageLimit "bytes, default 5 GiB"
        datetime createdAt
        datetime updatedAt
    }
    Folder {
        uuid id PK
        uuid userId FK
        uuid parentId FK "nullable = root"
        string name
        datetime deletedAt "nullable"
        datetime createdAt
        datetime updatedAt
    }
    File {
        uuid id PK
        uuid userId FK
        uuid folderId FK "nullable = root"
        string originalName
        string storageKey UK "generated, never user input"
        string mimeType "sniffed, not trusted from client"
        enum category "IMAGE | VIDEO | AUDIO | DOCUMENT | ARCHIVE | OTHER"
        bigint sizeBytes
        enum status "UPLOADING | ACTIVE | FAILED"
        datetime deletedAt "nullable = in trash"
        datetime createdAt
        datetime updatedAt
    }
    Share {
        uuid id PK
        uuid fileId FK
        string tokenHash UK "SHA-256 of token"
        datetime expiresAt "nullable = never"
        datetime revokedAt "nullable"
        int accessCount
        datetime lastAccessedAt "nullable"
        datetime createdAt
    }
    Session {
        uuid id PK
        uuid userId FK
        string refreshTokenHash UK
        string userAgent
        string ip
        datetime expiresAt
        datetime revokedAt "nullable"
        datetime createdAt
    }
    PasswordResetToken {
        uuid id PK
        uuid userId FK
        string tokenHash UK
        datetime expiresAt
        datetime usedAt "nullable"
        datetime createdAt
    }
    ActivityLog {
        uuid id PK
        uuid userId FK
        enum action "FILE_UPLOADED | FILE_DELETED | SHARE_CREATED | ..."
        string targetType "FILE | FOLDER | SHARE"
        uuid targetId
        json metadata "e.g. file name at time of event"
        datetime createdAt
    }
```

### 3.2 Additions beyond the original spec, and why

| Addition                              | Reason                                                                                                                                                                                                |
| ------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Session` model                       | A JWT can't be cancelled before it expires. Short-lived access tokens (15 min) plus a **refresh token stored hashed in the DB** make logout, "log out everywhere" and suspending users actually work. |
| `PasswordResetToken`                  | Forgot-password flow needs single-use, expiring tokens. Stored hashed, same pattern as shares.                                                                                                        |
| `ActivityLog`                         | Powers "Recent activity" on the dashboard and gives admins an audit trail (a local precursor to CloudTrail-style thinking).                                                                           |
| `File.category`                       | Computed from the MIME type at upload. Lets "usage by category" be one indexed `GROUP BY` instead of string-matching MIME types on every dashboard load.                                              |
| `Folder.deletedAt`                    | Deleting a folder must move its whole subtree to trash, not just its files.                                                                                                                           |
| `User.status`                         | Admin "user management" needs a way to suspend accounts.                                                                                                                                              |
| `Share.accessCount`, `lastAccessedAt` | Cheap and useful in the Shared Files page.                                                                                                                                                            |

### 3.3 Constraints, indexes and cascades

| Table                | Constraint / index                                                                                        | Why                                                                                                                                                                                               |
| -------------------- | --------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| User                 | `UNIQUE(email)`                                                                                           | One account per email. Emails are lower-cased before saving.                                                                                                                                      |
| User                 | `CHECK (storage_used >= 0 AND storage_used <= storage_limit)`                                             | The database itself refuses to let quota go negative or over the limit, even if application code has a bug. Added via raw SQL in a migration (Prisma has no CHECK syntax).                        |
| Folder               | Partial unique index on `(user_id, COALESCE(parent_id, zero-uuid), lower(name)) WHERE deleted_at IS NULL` | No duplicate folder names in the same parent, ignoring case and ignoring trashed folders. Postgres treats `NULL`s as distinct, so `COALESCE` is needed for root-level folders. Raw SQL migration. |
| Folder               | `INDEX(user_id, parent_id)`                                                                               | Listing a folder's children.                                                                                                                                                                      |
| File                 | `UNIQUE(storage_key)`                                                                                     | One DB row per stored object.                                                                                                                                                                     |
| File                 | `INDEX(user_id, folder_id, deleted_at)`                                                                   | Listing folder contents (the hottest query).                                                                                                                                                      |
| File                 | `INDEX(user_id, deleted_at, created_at DESC)`                                                             | Recent files, trash.                                                                                                                                                                              |
| File                 | `INDEX(user_id, category)`                                                                                | Category filter and usage stats.                                                                                                                                                                  |
| File                 | GIN trigram index on `original_name` (`pg_trgm`)                                                          | Fast `ILIKE '%term%'` search. Raw SQL migration.                                                                                                                                                  |
| File                 | `INDEX(status, created_at)`                                                                               | Cleanup job finds stale `UPLOADING` rows.                                                                                                                                                         |
| Share                | `UNIQUE(token_hash)`, `INDEX(file_id)`                                                                    | Token lookup, list shares for a file.                                                                                                                                                             |
| Session / ResetToken | `UNIQUE(token_hash)`, `INDEX(user_id)`                                                                    | Token lookup, revoke all for a user.                                                                                                                                                              |

**Cascades** (all `ON DELETE CASCADE` from the parent): User → Folder, File, Session, ResetToken, ActivityLog; Folder → child Folder; File → Share.
`File.folderId` uses `ON DELETE SET NULL`: folders are only hard-deleted after their files are, so this is a safety net, not a normal path.

> Note: a DB cascade deletes **rows**, not the **objects** in storage. Hard deletes always go through a service that deletes objects first (or queues them for deletion). That's why we never rely on cascades to "clean up" files.

### 3.4 Data-type decisions

- **UUID primary keys** (`gen_random_uuid()`): IDs can't be guessed or enumerated (`/files/1`, `/files/2`…), and can be generated anywhere.
- **`BIGINT` for bytes**: 5 GiB = 5,368,709,120, which is larger than a 32-bit int. Prisma returns `BigInt`, which `JSON.stringify` can't handle, so the API serialises sizes as numbers (safe up to 9 PB).
- **`timestamptz`** for all dates, stored in UTC.

---

## 4. System architecture

### 4.1 Local development

```mermaid
flowchart LR
    B[Browser<br/>React SPA] -->|"http://localhost:5173<br/>/api/* proxied by Vite"| V[Vite dev server]
    V -->|/api| API[Express API :4000]
    API --> PG[(PostgreSQL 17<br/>Docker)]
    API --> SP{{StorageProvider}}
    SP --> LS[LocalStorageProvider<br/>./server/storage-data]
    API --> EP{{EmailProvider}}
    EP --> CE[ConsoleEmailProvider<br/>logs reset links]
    API --> J[In-process jobs<br/>node-cron]
```

**Why the Vite proxy matters:** the browser sees the SPA and the API on the **same origin** (`localhost:5173`). Cookies just work, CORS isn't needed in development, and this matches production, where CloudFront serves both `/` and `/api/*` from one domain.

### 4.2 Backend layers

```
HTTP request
   │
   ▼
routes/        → URL + method → middleware chain → controller
middleware/    → requestId, helmet, rate limit, auth, csrf, validate(zodSchema), upload
controllers/   → read validated input, call ONE service method, shape HTTP response. No business logic.
services/      → business rules: ownership, quota, state transitions, transactions
repositories/  → Prisma queries. EVERY query on user data takes userId.
storage/       → StorageProvider interface + Local / S3 implementations
jobs/          → cleanup of stale uploads, trash purge, expired sessions
```

**Rule:** controllers never import Prisma or `fs`; services never touch `req`/`res`. That keeps services testable and is exactly what lets S3 drop in later.

### 4.3 StorageProvider interface

```js
// server/src/storage/StorageProvider.js — the contract every provider implements
class StorageProvider {
  async upload({ key, sourcePath, contentType }) {} // move/upload a file into storage
  async download(key) {} // → readable stream (server-side use)
  async delete(key) {} // idempotent: deleting a missing key is OK
  async getSignedUrl(key, { expiresIn, disposition, filename, contentType }) {} // → time-limited URL
  async getMetadata(key) {} // → { size, contentType, lastModified } | null
}
```

| Method         | LocalStorageProvider                                                 | S3StorageProvider (Phase 8)    |
| -------------- | -------------------------------------------------------------------- | ------------------------------ |
| `upload`       | `fs.rename` temp → `storage-data/<key>`                              | `PutObject` / multipart upload |
| `download`     | `fs.createReadStream`                                                | `GetObject` body stream        |
| `delete`       | `fs.rm` with `force`                                                 | `DeleteObject`                 |
| `getSignedUrl` | HMAC-signed URL to `/api/storage/:key?exp=…&sig=…` served by our API | S3 pre-signed `GetObject` URL  |
| `getMetadata`  | `fs.stat`                                                            | `HeadObject`                   |

The local provider **imitates S3 pre-signed URLs** on purpose: the download flow ("check ownership → issue a short-lived signed URL → browser fetches it") is identical in both modes. When we switch to S3 you'll already understand pre-signed URLs, and nothing in the controllers or frontend changes.

Storage keys look like `users/<userId>/<fileUuid>`. They never contain the user's original filename (no path traversal, no special characters, no information leak).

### 4.4 Configuration

Every setting comes from environment variables, validated by a Zod schema in `server/src/config/env.js`. Examples: `DATABASE_URL`, `JWT_ACCESS_SECRET`, `STORAGE_DRIVER=local|s3`, `MAX_FILE_SIZE_MB`, `DEFAULT_STORAGE_LIMIT_BYTES`, `CORS_ORIGINS`. In AWS the same variables are injected from **Secrets Manager / Parameter Store** into the ECS task. The code doesn't change, only where the values come from.

---

## 5. Key flows

### 5.1 Upload with safe quota reservation

The problem: two uploads that each fit in the remaining quota can arrive at the same moment. If each one runs "read storageUsed → check → write", both pass and the user goes over quota. That's a **race condition**.

The fix: **reserve quota atomically in the database** with a single conditional update:

```sql
UPDATE users
SET storage_used = storage_used + $size
WHERE id = $userId AND status = 'ACTIVE' AND storage_used + $size <= storage_limit
RETURNING storage_used;
-- 0 rows updated → quota exceeded → 413
```

Postgres locks the row for that statement, so concurrent reservations are serialised. The `CHECK` constraint is the last line of defence.

```mermaid
sequenceDiagram
    autonumber
    participant C as Client
    participant API as Express
    participant DB as PostgreSQL
    participant S as StorageProvider
    C->>API: POST /api/files/upload (multipart, Content-Length)
    API->>DB: quick pre-check: Content-Length > remaining quota? → 413 early
    API->>API: Multer streams to temp dir (per-file size limit)
    API->>API: sniff magic bytes → real MIME, reject disallowed types
    API->>DB: TX: conditional UPDATE storage_used (+total)<br/>+ INSERT File rows status=UPLOADING
    alt quota exceeded
        API->>API: delete temp files
        API-->>C: 413 QUOTA_EXCEEDED
    end
    API->>S: upload(key, tempPath)
    alt storage succeeded
        API->>DB: UPDATE File status=ACTIVE, write ActivityLog
        API-->>C: 201 [file DTOs]
    else storage failed
        API->>DB: TX: status=FAILED, storage_used -= size
        API->>S: delete(key) (best-effort)
        API-->>C: 500 UPLOAD_FAILED for that file
    end
    Note over API,DB: Cleanup job (every 15 min): UPLOADING rows older than 1h →<br/>mark FAILED, release quota, delete object; remove orphaned temp files
```

**Why a status machine (`UPLOADING → ACTIVE | FAILED`)?** If the server crashes between steps 5 and 6, the row stays `UPLOADING` and the quota stays reserved. The cleanup job finds it and repairs it. Without the status we couldn't tell "in progress" from "abandoned". The same states support **direct-to-S3 uploads** in Phase 8 (reserve → client uploads straight to S3 with a pre-signed PUT → confirm), where the API never touches the bytes.

**Multi-file uploads:** each file is reserved and committed independently, so one bad file doesn't fail the batch. The response reports per-file results.

**Type validation:** the browser's `Content-Type` and the file extension are both easy to fake. We read the file's first bytes with the `file-type` library and check them against an allow-list (images, PDF, Office/ODF docs, text, audio, video, zip/7z/tar). Plain text formats (txt, csv, md, json) have no magic bytes, so they are validated separately.

### 5.2 Download & preview

1. `GET /api/files/:id/download?disposition=inline|attachment`
2. Service loads the file with `WHERE id = :id AND user_id = :me AND deleted_at IS NULL AND status = 'ACTIVE'`. If nothing matches → **404** (not 403: we don't reveal that someone else's file exists).
3. Provider returns a signed URL valid for 5 minutes → API responds `302` to it (or `200 { url }` for previews).
4. The signed URL serves the bytes with HTTP **Range** support, so videos can seek.

**XSS guard:** user-uploaded HTML/SVG/XML is always served as `attachment`, with `X-Content-Type-Options: nosniff` and a strict CSP. Otherwise an uploaded `.html` file could run scripts on our origin. In production, file bytes come from S3 or CloudFront on a **different origin**, which isolates them completely.

### 5.3 Share links

```
create:  token = randomBytes(32).toString('base64url')   → 256 bits of entropy
         store  sha256(token) in Share.tokenHash
         return https://app/s/<token> ONCE to the owner (we can't show it again)
access:  GET /api/public/shares/:token
         hash token → lookup → check: not revoked, not expired, file ACTIVE and not deleted,
         owner not suspended → return { name, size, mimeType } only
         GET /api/public/shares/:token/download → signed URL (attachment)
```

**Why SHA-256 here but bcrypt for passwords?** Passwords are low-entropy (people choose them), so we need a deliberately slow hash to resist guessing. Share tokens are 256 random bits; brute force is impossible anyway, and a fast deterministic hash lets us **look the token up by its hash** in an indexed column. If the database leaks, the attacker gets hashes, which aren't usable as links.

Invalid, expired and revoked tokens all return the same `404`, so an attacker learns nothing. Public routes get their own stricter rate limit and `Referrer-Policy: no-referrer`.

The link points to a frontend page (`/s/:token`), and the token stays in the path. The "copy link" UI only works right after creation, so the Shared page offers **"regenerate link"** (revoke + create) rather than re-showing old tokens.

### 5.4 Trash semantics

- **Delete a file** → `deletedAt = now()`. It disappears from listings, shares stop working, and it **still counts toward quota**.
- **Delete a folder** → in one transaction, set `deletedAt = T` (same timestamp) on the folder, all descendant folders, and all files in them that aren't already trashed. Descendants are found with a **recursive CTE**.
- **Trash view** shows only _top-level_ trashed items (items whose parent isn't trashed).
- **Restore a folder** → clear `deletedAt` on subtree items whose `deletedAt = T`. Items the user had deleted separately before that stay in trash, which is the correct behaviour. If the original parent no longer exists, restore to root. If the name now collides, append ` (restored)`.
- **Permanent delete** → delete storage objects, delete rows, decrement `storage_used` in one transaction (object deletion is retried by the job if it fails).
- **Auto-purge** job deletes items trashed more than 30 days ago.

---

## 6. API design

### 6.1 Conventions

- Base path `/api`, JSON, `camelCase` fields, ISO-8601 UTC dates, sizes in bytes.
- **Success:** `{ "success": true, "data": …, "meta": { … } }`
- **Error:**
  ```json
  { "success": false, "error": { "code": "QUOTA_EXCEEDED", "message": "Not enough storage space.", "details": [ … ] }, "requestId": "…" }
  ```
- **Pagination:** `?page=1&pageSize=50` (max 100) → `meta: { page, pageSize, total, totalPages }`. Offset pagination is simple and fine at this scale; cursor pagination can come later if needed.
- **Sorting:** `?sortBy=name|size|createdAt&sortOrder=asc|desc`
- **Auth:** HttpOnly cookies. Every non-GET request must send header `X-CSRF-Token` (see §8).
- **Status codes:** 200, 201, 204, 302, 400 (validation), 401 (not logged in), 403 (logged in but wrong role/suspended or bad CSRF), 404 (missing **or not yours**), 409 (name conflict), 413 (file too large / quota), 415 (type not allowed), 429 (rate limited), 500.

### 6.2 Endpoints

Legend: 🔓 public · 🔐 logged-in · 👑 admin · ⏱ rate-limited · ✳ added to the original spec

**Health**

| Method | Path                     | Description                                                            |
| ------ | ------------------------ | ---------------------------------------------------------------------- |
| GET    | `/api/health` 🔓         | Liveness: process is up.                                               |
| GET    | `/api/health/ready` 🔓 ✳ | Readiness: DB reachable, storage writable. ALB target groups use this. |

**Auth**

| Method | Path                              | Body / query                       | Response                                                |
| ------ | --------------------------------- | ---------------------------------- | ------------------------------------------------------- |
| GET    | `/api/auth/csrf` 🔓 ✳             | —                                  | Sets CSRF cookie, returns `{ csrfToken }`               |
| POST   | `/api/auth/register` 🔓⏱          | `{ name, email, password }`        | 201 `{ user }` + auth cookies                           |
| POST   | `/api/auth/login` 🔓⏱             | `{ email, password }`              | 200 `{ user }` + auth cookies                           |
| POST   | `/api/auth/refresh` 🔓⏱ ✳         | refresh cookie                     | 200, rotates both cookies                               |
| POST   | `/api/auth/logout` 🔐             | —                                  | 204, revokes session, clears cookies                    |
| GET    | `/api/auth/me` 🔐                 | —                                  | `{ user }` incl. storage summary                        |
| PATCH  | `/api/auth/me` 🔐 ✳               | `{ name }`                         | `{ user }`                                              |
| POST   | `/api/auth/change-password` 🔐⏱ ✳ | `{ currentPassword, newPassword }` | 204, revokes other sessions                             |
| POST   | `/api/auth/forgot-password` 🔓⏱ ✳ | `{ email }`                        | Always 202, so it never reveals whether an email exists |
| POST   | `/api/auth/reset-password` 🔓⏱ ✳  | `{ token, newPassword }`           | 204, revokes all sessions                               |

**Files**

| Method | Path                          | Body / query                                                                                             | Notes                                                                                          |
| ------ | ----------------------------- | -------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------- |
| GET    | `/api/files` 🔐               | `folderId` (omit = root, `all` = everywhere), `q`, `category`, `sortBy`, `sortOrder`, `page`, `pageSize` | Active, non-trashed files                                                                      |
| POST   | `/api/files/upload` 🔐⏱       | multipart: `files[]` (≤ 20), `folderId?`                                                                 | 201 per-file results                                                                           |
| GET    | `/api/files/:id` 🔐           | —                                                                                                        | File DTO + folder path                                                                         |
| GET    | `/api/files/:id/download` 🔐  | `disposition=attachment\|inline`, `redirect=true\|false`                                                 | 302 to signed URL or `{ url, expiresAt }`                                                      |
| PATCH  | `/api/files/:id` 🔐           | `{ name?, folderId? }`                                                                                   | Rename and/or move                                                                             |
| DELETE | `/api/files/:id` 🔐           | —                                                                                                        | Move to trash, 204                                                                             |
| POST   | `/api/files/:id/restore` 🔐   | —                                                                                                        | Restore from trash                                                                             |
| DELETE | `/api/files/:id/permanent` 🔐 | —                                                                                                        | Must already be in trash, 204                                                                  |
| POST   | `/api/files/bulk` 🔐 ✳        | `{ action: trash\|restore\|move\|delete, ids[], folderId? }`                                             | Multi-select actions                                                                           |
| GET    | `/api/storage/:key` 🔓 ✳      | `exp`, `sig`, `disp`                                                                                     | **Local provider only.** Serves bytes when the HMAC signature is valid. Removed when using S3. |

**Folders**

| Method | Path                              | Body / query                                    | Notes                                                           |
| ------ | --------------------------------- | ----------------------------------------------- | --------------------------------------------------------------- |
| GET    | `/api/folders` 🔐                 | `parentId` (omit = root), `sortBy`, `sortOrder` | Child folders                                                   |
| POST   | `/api/folders` 🔐                 | `{ name, parentId? }`                           | 409 on duplicate name                                           |
| GET    | `/api/folders/:id` 🔐             | —                                               | `{ folder, breadcrumbs: [{id,name}…] }`                         |
| PATCH  | `/api/folders/:id` 🔐             | `{ name?, parentId? }`                          | Move rejects cycles (moving into own descendant)                |
| DELETE | `/api/folders/:id` 🔐             | —                                               | Trash folder subtree                                            |
| POST   | `/api/folders/:id/restore` 🔐 ✳   | —                                               | Restore subtree                                                 |
| DELETE | `/api/folders/:id/permanent` 🔐 ✳ | —                                               | Delete subtree + objects                                        |
| GET    | `/api/folders/tree` 🔐 ✳          | —                                               | Lightweight `{id,name,parentId}` list for the "Move to…" picker |

**Trash** ✳

| Method | Path            | Notes                                                               |
| ------ | --------------- | ------------------------------------------------------------------- |
| GET    | `/api/trash` 🔐 | Top-level trashed files and folders, with `deletedAt` and `purgeAt` |
| DELETE | `/api/trash` 🔐 | Empty trash                                                         |

**Sharing**

| Method | Path                                       | Body / query                                                          | Notes                                                    |
| ------ | ------------------------------------------ | --------------------------------------------------------------------- | -------------------------------------------------------- |
| POST   | `/api/files/:id/share` 🔐                  | `{ expiresAt? }` or `{ expiresIn: "1h"\|"1d"\|"7d"\|"30d"\|"never" }` | 201 `{ share, url }`; URL shown once                     |
| GET    | `/api/shares` 🔐                           | `status=active\|expired\|revoked`, pagination                         | My shares with file info                                 |
| GET    | `/api/shares/:id` 🔐                       | —                                                                     | One share (no token)                                     |
| DELETE | `/api/shares/:id` 🔐                       | —                                                                     | Revoke (sets `revokedAt`), 204                           |
| GET    | `/api/public/shares/:token` 🔓⏱            | —                                                                     | `{ fileName, sizeBytes, mimeType, category, expiresAt }` |
| GET    | `/api/public/shares/:token/download` 🔓⏱ ✳ | `disposition`                                                         | 302 to signed URL, increments `accessCount`              |

**Dashboard**

| Method | Path                             | Response                                                                                                                            |
| ------ | -------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| GET    | `/api/dashboard/stats` 🔐        | `{ storageUsed, storageLimit, remaining, percentUsed, fileCount, folderCount, byCategory: [{category, count, bytes}], trashBytes }` |
| GET    | `/api/dashboard/recent-files` 🔐 | `?limit=8` → files                                                                                                                  |
| GET    | `/api/dashboard/activity` 🔐 ✳   | `?limit=10` → activity entries                                                                                                      |

**Admin**

| Method | Path                        | Notes                                                                          |
| ------ | --------------------------- | ------------------------------------------------------------------------------ |
| GET    | `/api/admin/stats` 👑       | Totals, signups over the last 30 days, storage by category, top users by usage |
| GET    | `/api/admin/users` 👑       | `q`, `role`, `status`, sort, pagination                                        |
| PATCH  | `/api/admin/users/:id` 👑 ✳ | `{ role?, status?, storageLimit? }`; admins can't demote or suspend themselves |

### 6.3 Example DTO

```json
{
  "id": "0b8f…",
  "name": "Specification.pdf",
  "mimeType": "application/pdf",
  "category": "DOCUMENT",
  "sizeBytes": 482113,
  "folderId": null,
  "createdAt": "2026-11-05T10:12:00.000Z",
  "updatedAt": "2026-11-05T10:12:00.000Z",
  "isShared": true
}
```

`storageKey`, `userId` and `status` internals are **never** included in API responses.

---

## 7. Frontend architecture & UI design

### 7.1 State management

| Kind of state                   | Tool                                                                    | Examples                                                                     |
| ------------------------------- | ----------------------------------------------------------------------- | ---------------------------------------------------------------------------- |
| Server data (cached, refetched) | **RTK Query** (part of Redux Toolkit), using an Axios-based `baseQuery` | files, folders, shares, stats                                                |
| Global client state             | Redux Toolkit slices                                                    | current user, upload queue + progress, view mode (grid/list), selection      |
| Local UI state                  | `useState`                                                              | open dialogs, hover                                                          |
| URL state                       | React Router search params                                              | current folder, `q`, `category`, `sortBy`, so links and the back button work |
| Theme                           | Context + `localStorage`                                                | light/dark                                                                   |

Why RTK Query: it is part of the required Redux Toolkit stack, removes hand-written loading/error/caching code, and **tag invalidation** means uploading a file automatically refreshes the file list and the storage card. Uploads use Axios directly because we need `onUploadProgress` and `AbortController` for cancelling.

### 7.2 Routes

```
/                      Landing                      (public layout)
/login /register       Auth pages                   (auth layout; redirect to /app if logged in)
/forgot-password
/reset-password?token=
/s/:token              Public share page            (minimal layout)
/app                   Dashboard                    (app layout, protected)
/app/files             My Files (root)
/app/folders/:id       Folder view with breadcrumbs
/app/shared            Shared links
/app/trash             Trash
/app/settings          Profile, password, storage
/app/admin             Admin dashboard               (ADMIN only)
*                      404
```

Pages are lazy-loaded with `React.lazy`, so the landing page doesn't download the dashboard code.

### 7.3 Visual design (from your reference images)

The references are design inspiration only. CloudDrive gets its own identity (name, logo, indigo/violet palette), not a copy of pCloud's look.

| Reference          | What we take from it                                                                                                                                                                                                                                                                                                                                                                                                                                                                                   |
| ------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| pCloud dashboard   | Slim **icon rail sidebar** that expands to labels on desktop; top bar with page title, prominent **"New" button** (dropdown: upload files, new folder), search, notifications, avatar. Folders as compact **pill cards** above a **file grid of large type icons**. A **selection toolbar** replaces the filter bar when items are selected ("1 selected · Share · Download · Move · ⋯"). **Right-click / ⋯ context menu** with a nested Share submenu. Grid/list toggle + sort dropdown on the right. |
| File upload dialog | **Dashed dropzone** with cloud icon, "Drag & drop or Browse files", and a **per-file list with type icon, size, progress bar, ✓ / ✕** (✕ cancels in-flight, removes finished). We also allow dropping files anywhere on the files page.                                                                                                                                                                                                                                                                |
| Dark sign-up       | **Split-screen auth**: left image/gradient panel with tagline and carousel dots, right form card. Two-column first/last name → we'll use a single "Full name" field (the model has `name`). Social login buttons are left out until OAuth exists, so the UI doesn't show buttons that don't work.                                                                                                                                                                                                      |

Design tokens (Tailwind v4 `@theme`): primary indigo-600 / violet-500 accents, slate neutrals, `rounded-xl` cards, soft shadows, glass (`backdrop-blur`, translucent white) **only** on the top bar, dialogs and the auth panel. Font: Inter. Dark mode via a `.dark` class with matching tokens. Motion: 150–200 ms transitions on hover/menus, respecting `prefers-reduced-motion`.

Responsive: below `md`, the sidebar becomes a drawer, the grid drops to 2 columns, and the context menu becomes a bottom sheet.

### 7.4 Shared components

`Button`, `Input`, `PasswordInput`, `Dialog`, `DropdownMenu`, `ContextMenu`, `Toast`, `Skeleton`, `EmptyState`, `ErrorState`, `FileIcon` (category → Lucide icon + colour), `FileCard`, `FileRow`, `FolderCard`, `Breadcrumbs`, `StorageMeter`, `UploadDialog`, `PreviewModal`, `ShareDialog`, `MoveDialog`, `ConfirmDialog`.

---

## 8. Security model

| Threat                                | Mitigation                                                                                                                                                                                                                                     |
| ------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Password theft from DB leak           | bcrypt with cost factor 12. Passwords: at least 8 characters, a maximum length (bcrypt truncates at 72 bytes), and checks against common weak passwords.                                                                                       |
| Token theft via XSS                   | Access and refresh tokens live in **HttpOnly** cookies, which JavaScript can't read. CSP via Helmet. React escapes output by default.                                                                                                          |
| CSRF (cookies are sent automatically) | `SameSite=Lax` cookies **plus** a double-submit token: the server sets a readable `csrf` cookie, and Axios copies it into an `X-CSRF-Token` header on every non-GET request. Another site can't read our cookie, so it can't forge the header. |
| Session hijack / logout not working   | 15-min access JWT + 7-day refresh token, **rotated on every refresh** and stored hashed. If an already-used refresh token is presented again, that session is revoked (reuse detection).                                                       |
| Brute-force login                     | `express-rate-limit`: login 10 per 15 min per IP+email, register 5 per hour per IP, password reset 5 per hour. Same error message for "no such user" and "wrong password".                                                                     |
| IDOR (changing IDs in requests)       | Every repository query includes `userId` from the verified JWT, never from the request body. Foreign IDs (e.g. `folderId` when moving) are ownership-checked too. Covered by dedicated tests in Phase 7.                                       |
| Path traversal                        | Generated storage keys. The local provider resolves paths and checks they stay inside the storage root.                                                                                                                                        |
| Malicious uploads                     | Size limits, magic-byte type checks, allow-list, `attachment` for active content, `nosniff`. Separate origin for file bytes in production.                                                                                                     |
| Quota abuse / races                   | Atomic conditional update + DB `CHECK` constraint + cleanup job.                                                                                                                                                                               |
| Info leaks                            | 404 for other users' resources. Error responses never include stack traces outside development. DTOs whitelist their fields.                                                                                                                   |
| Secret exposure                       | Secrets only in server env vars. `.env` is git-ignored and only `.env.example` is committed. Secrets Manager in AWS.                                                                                                                           |
| Header hardening                      | Helmet (CSP, HSTS in production, frameguard, noSniff), `x-powered-by` disabled, CORS allow-list from env.                                                                                                                                      |

`Secure` cookies require HTTPS. They're turned on via `COOKIE_SECURE=true` in production (ACM certificate on the ALB/CloudFront) and off for `http://localhost`.

---

## 9. Project structure

The original structure, with three changes:

- an npm-workspaces root so `npm run dev` starts everything
- `docker-compose.yml` for Postgres
- `client/src/features/` organised **by feature** (each feature holds its API slice, components and hooks)

```
clouddrive/
├── package.json                 # npm workspaces + root scripts (dev, lint, test)
├── docker-compose.yml           # postgres:17 (+ separate test DB)
├── .editorconfig  .prettierrc  eslint.config.js  .gitignore
├── README.md
├── docs/
│   ├── PHASE-1-PLAN.md          # this file
│   ├── API.md                   # generated/maintained in Phase 7
│   └── postman/                 # Postman collection + environment
├── client/
│   ├── index.html  vite.config.js  package.json  .env.example
│   └── src/
│       ├── main.jsx  App.jsx  router.jsx  index.css
│       ├── assets/
│       ├── components/ui/       # Button, Dialog, Input, Toast…
│       ├── components/common/   # FileIcon, StorageMeter, EmptyState…
│       ├── layouts/             # PublicLayout, AuthLayout, AppLayout
│       ├── features/
│       │   ├── auth/            # authApi.js, authSlice.js, LoginForm.jsx, schemas.js
│       │   ├── files/           # filesApi.js, FileGrid.jsx, FileContextMenu.jsx…
│       │   ├── folders/
│       │   ├── uploads/         # uploadSlice.js, UploadDialog.jsx, useUpload.js
│       │   ├── sharing/
│       │   ├── trash/
│       │   ├── dashboard/
│       │   └── admin/
│       ├── pages/               # thin route components composing features
│       ├── hooks/               # useDebounce, useTheme, useMediaQuery
│       ├── services/            # axios instance (CSRF header, refresh-on-401), baseApi.js
│       ├── store/               # configureStore
│       └── utils/               # formatBytes, formatDate, fileCategory
└── server/
    ├── package.json  .env.example  vitest.config.js
    ├── prisma/
    │   ├── schema.prisma
    │   ├── migrations/
    │   └── seed.js              # admin user + demo data
    ├── storage-data/            # local file storage (git-ignored)
    ├── tmp-uploads/             # multer temp dir (git-ignored)
    ├── tests/                   # auth, ownership, quota, upload, sharing
    └── src/
        ├── app.js               # builds the Express app (no listen → testable)
        ├── server.js            # listen + graceful shutdown + start jobs
        ├── config/              # env.js (Zod), prisma.js, logger.js, constants.js
        ├── routes/              # index.js + one router per resource
        ├── controllers/
        ├── services/            # auth, file, folder, upload, share, quota, trash, dashboard, admin, activity
        ├── repositories/        # user, file, folder, share, session
        ├── middleware/          # auth, requireRole, csrf, rateLimits, validate, upload, errorHandler, requestId
        ├── validators/          # Zod schemas per resource
        ├── storage/             # StorageProvider.js, LocalStorageProvider.js, index.js (factory by env)
        ├── email/               # EmailProvider + ConsoleEmailProvider (SES later)
        ├── jobs/                # cleanupStaleUploads, purgeTrash, purgeSessions, scheduler.js
        └── utils/               # AppError, asyncHandler, tokens, mime/category, pagination, dto
```

**Module system:** ES modules (`"type": "module"`) on both sides. It's the modern standard, and current versions of key libraries (e.g. `file-type`) are ESM-only.

**Planned versions** (to be confirmed against the npm registry at the start of Phase 2): Node 24 LTS (you have 24.12), Express 5 (handles errors thrown in `async` handlers natively), Prisma (latest stable), PostgreSQL 17, React 19, Vite (latest), Tailwind CSS v4, React Router 7, Redux Toolkit 2, Zod 4, Vitest + Supertest.

---

## 10. AWS mapping (local → cloud)

Everything we build locally has a direct AWS counterpart. That's what "AWS-ready" means here.

| Local component                  | AWS service                                                                                                              | What changes in our code                                     |
| -------------------------------- | ------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------ |
| `LocalStorageProvider`           | **S3** private bucket (Block Public Access on, SSE encryption)                                                           | New `S3StorageProvider` + `STORAGE_DRIVER=s3`. Nothing else. |
| HMAC signed local URLs           | **S3 pre-signed URLs**, optionally via **CloudFront signed URLs**                                                        | None (same interface)                                        |
| Docker Postgres                  | **RDS PostgreSQL** in private subnets, Multi-AZ                                                                          | `DATABASE_URL` only                                          |
| `.env` file                      | **Secrets Manager** / SSM Parameter Store                                                                                | None; values are injected as env vars                        |
| `node server.js`                 | Docker image in **ECR** → **ECS Fargate** (or **EC2** + **Auto Scaling Group**)                                          | Add a `Dockerfile`                                           |
| Vite proxy (same origin)         | **CloudFront**: `/` → S3 (SPA build), `/api/*` → **ALB**                                                                 | None                                                         |
| `localhost`                      | **Route 53** domain + **ACM** certificate (HTTPS)                                                                        | `COOKIE_SECURE=true`, CORS origins                           |
| Network                          | **VPC**: public subnets (ALB, NAT), private subnets (app, RDS); **Security Groups**: ALB → app:4000, app → RDS:5432 only | None                                                         |
| Credentials                      | **IAM role** for the ECS task with least-privilege S3 access to its bucket only. No access keys anywhere.                | AWS SDK picks up the role automatically                      |
| pino JSON logs                   | **CloudWatch Logs** + metrics/alarms on 5xx, latency, DB CPU                                                             | None                                                         |
| node-cron jobs                   | **EventBridge Scheduler** → **Lambda** or ECS scheduled task                                                             | Job functions are already standalone                         |
| (future) thumbnails / virus scan | S3 event → **SQS** → **Lambda**                                                                                          | New Lambda; `File` gets `thumbnailKey`                       |
| `ConsoleEmailProvider`           | **SES** for email (SNS for admin alerts)                                                                                 | New provider class                                           |
| —                                | **CloudTrail** for auditing AWS API calls                                                                                | None                                                         |
| Click-ops                        | **Terraform** modules for all of the above                                                                               | New `infra/` folder                                          |

```mermaid
flowchart LR
    U[User] --> R53[Route 53] --> CF[CloudFront + ACM]
    CF -->|"/*"| S3W[(S3: SPA build)]
    CF -->|"/api/*"| ALB[ALB<br/>public subnets]
    ALB --> ECS[ECS Fargate tasks<br/>private subnets, Auto Scaling]
    ECS --> RDS[(RDS PostgreSQL<br/>private subnets)]
    ECS -->|IAM task role| S3F[(S3: user files<br/>private)]
    ECS --> SM[Secrets Manager]
    ECS --> CW[CloudWatch Logs]
    S3F -.event.-> SQS[SQS] -.-> L[Lambda: thumbnails]
    U -.pre-signed URL.-> S3F
```

---

## 11. Development roadmap

Each phase ends with a **verification checklist**. We don't move on until it passes.

| Phase                         | Deliverables                                                                                                                                                                                                                                                                          | Verified by                                                                                                                                            |
| ----------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **1. Planning**               | This document                                                                                                                                                                                                                                                                         | Your confirmation of §12                                                                                                                               |
| **2. Backend foundation**     | git init, workspaces, ESLint/Prettier, docker-compose Postgres, Express 5 app (helmet, cors, pino, requestId, error handler, 404), Zod env config, Prisma schema for **all** models + raw-SQL migration (CHECK, partial unique, pg_trgm), seed script, health endpoints, Vitest setup | `docker compose up`, `npx prisma migrate dev` applies cleanly, `GET /api/health/ready` → 200 with DB ok, first test passes, Prisma Studio shows tables |
| **3. Authentication**         | Register/login/refresh/logout/me, bcrypt, JWT cookies, session rotation, CSRF, rate limits, `requireAuth`/`requireRole`, Zod validators, profile + change-password + forgot/reset endpoints                                                                                           | Postman collection flows; tests: register → login → me; bad password; refresh rotation + reuse detection; CSRF rejection; 429 on brute force           |
| **4. Frontend foundation**    | Vite + React + Tailwind v4, tokens + dark mode, router, layouts, API client (CSRF + auto-refresh), Redux store, protected/admin routes, login/register/forgot/reset pages, landing page                                                                                               | Register and log in from the browser; refresh the page and stay logged in; logout; route guards redirect correctly; responsive check                   |
| **5. Core features**          | StorageProvider + Local, upload pipeline with quota reservation, folders (CRUD, move, breadcrumbs), files list/search/filter/sort, download & preview, trash & jobs, dashboard, settings                                                                                              | Upload many files with progress; quota rejection; nested folders; move; preview each type; trash/restore/purge; dashboard numbers match DB             |
| **6. Sharing & admin**        | Share create/list/revoke/expire, public page, admin stats/users/update                                                                                                                                                                                                                | Open a link in a private window; expired/revoked → 404; trashed file → 404; non-admin → 403                                                            |
| **7. Testing & optimisation** | Full API test suite (auth, ownership/IDOR, quota concurrency, sharing, uploads), security review, EXPLAIN on hot queries, code splitting, README + API docs + Postman                                                                                                                 | `npm test` green; coverage report; concurrent-upload test never exceeds quota                                                                          |
| **8. AWS deployment**         | Dockerfile, S3StorageProvider, SES provider, Terraform (VPC, SGs, RDS, S3, ECR/ECS, ALB, CloudFront, Route 53, ACM, IAM, CloudWatch, Secrets Manager), CI/CD (GitHub Actions)                                                                                                         | App reachable over HTTPS on your domain; files land in a private S3 bucket; logs in CloudWatch                                                         |

Phase 8 is split into small sub-steps (IAM → S3 → VPC → RDS → compute → CloudFront → monitoring), each explained in turn, because it's the main learning part. Note that AWS resources cost money; we'll use free-tier sizes and include `terraform destroy` instructions.

---

## 12. Decisions needing your confirmation

| #   | Decision                         | Recommendation                                                                                                    | Alternative                                                                                   |
| --- | -------------------------------- | ----------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------- |
| D1  | Auth tokens                      | **HttpOnly cookie access JWT (15 min) + rotating refresh token stored in a `Session` table** + double-submit CSRF | Single long-lived JWT (simpler, but logout and suspension can't take effect immediately)      |
| D2  | Extra models                     | **Add `Session`, `PasswordResetToken`, `ActivityLog`; add `category`, `Folder.deletedAt`, `User.status`**         | Strict original 4 models (loses refresh tokens, reset flow, activity feed, folder trash)      |
| D3  | Server-state management          | **RTK Query (Redux Toolkit) + Axios for uploads**                                                                 | Plain Redux thunks + Axios, or TanStack Query (outside the listed stack)                      |
| D4  | Local downloads                  | **HMAC-signed URLs that imitate S3 pre-signed URLs**                                                              | Stream bytes directly through the authenticated endpoint (simpler now, more to change for S3) |
| D5  | Trash & quota                    | **Trashed files still count toward quota; auto-purge after 30 days**                                              | Release quota on soft delete                                                                  |
| D6  | Duplicate file names in a folder | **Allowed** (like Google Drive; files are identified by ID)                                                       | Auto-rename to `name (1).ext`, or reject with 409                                             |
| D7  | Database locally                 | **PostgreSQL 17 in Docker Compose** (you have Docker; no local `psql` installed)                                  | Native Windows PostgreSQL install                                                             |
| D8  | Max upload size                  | **100 MB per file, 20 files per request** (configurable via env)                                                  | Higher limits will need direct-to-S3 uploads, planned for Phase 8                             |
| D9  | Sign-up form                     | **Single "Full name" field**, no social buttons until OAuth exists                                                | First/last name fields like the reference                                                     |
