# syntax=docker/dockerfile:1
#
# CloudDrive API image. Build from the REPOSITORY ROOT (npm workspaces need the root
# package.json and lockfile):
#
#   docker build -f server/Dockerfile -t clouddrive-api .                    # the API
#   docker build -f server/Dockerfile --target migrate -t clouddrive-migrate .  # migrations
#
# Stages:
#   os         the Node base image + current Debian security updates (all stages start here)
#   build      all dependencies (incl. the Prisma CLI) + `prisma generate`
#   prod-deps  production dependencies only (npm ci --omit=dev)
#   certs      Amazon RDS CA certificates (checksum-pinned) for verified TLS to the database
#   migrate    one-off task: `prisma migrate deploy` (needs the CLI, a devDependency)
#   runtime    the API: production deps + code + generated client, non-root (default)

ARG NODE_VERSION=24.12.0

# ─── os ──────────────────────────────────────────────────────────────────────
# Debian "slim" (glibc), not Alpine (musl): bcrypt ships prebuilt binaries for glibc,
# so nothing has to be compiled during the build.
# The official image is rebuilt only now and then, so it lags behind Debian's security
# fixes (the ECR scan found 7 critical + 30 high CVEs in OS packages that already had
# fixes). Install them here. Docker caches this layer: release builds pass
# `--no-cache-filter os` to fetch the latest fixes (see infra/README.md).
FROM node:${NODE_VERSION}-bookworm-slim AS os
RUN apt-get update   && apt-get upgrade -y --no-install-recommends   && rm -rf /var/lib/apt/lists/*

# ─── base ────────────────────────────────────────────────────────────────────
FROM os AS base
WORKDIR /app
# Only the manifests first: Docker caches this layer, so `npm ci` reruns only when
# dependencies change, not on every code change.
COPY package.json package-lock.json ./
COPY client/package.json client/
COPY server/package.json server/

# ─── build ───────────────────────────────────────────────────────────────────
FROM base AS build
# OpenSSL here too: Prisma downloads the migration engine built for the OpenSSL it finds.
# Without it, it falls back to an OpenSSL 1.1 build, then tries to fetch the 3.x one at
# migration time (fails with a read-only filesystem, and shouldn't download at runtime).
RUN apt-get update && apt-get install -y --no-install-recommends openssl   && rm -rf /var/lib/apt/lists/*
RUN npm ci --workspace server --include-workspace-root=false && mkdir -p server/node_modules
COPY server/prisma.config.js server/
COPY server/prisma server/prisma
# `prisma generate` only reads the schema; the config still needs SOME url. This dummy
# value is not a secret and exists only in this build stage, never in the final image.
RUN cd server && DATABASE_URL=postgresql://build:build@localhost:5432/build npx prisma generate

# ─── prod-deps ───────────────────────────────────────────────────────────────
FROM base AS prod-deps
# Why --omit=optional as well: @prisma/client lists the Prisma CLI as an OPTIONAL peer,
# so the lockfile marks the CLI and everything it pulls in (Prisma Studio, React,
# `effect`...) as "devOptional", which --omit=dev alone keeps: ~250 MB, plus the audit's
# `effect` advisory, in a server that only needs the generated client. "devOptional" is
# dropped only when BOTH dev and optional are omitted. The only other optional package
# is pg-cloudflare (Cloudflare Workers, unused).
# NOT --omit=peer: npm then also drops direct dependencies that happen to be someone's
# peer too (express, pg, zod), and the server crashes at start.
# Finally, React: a CLIENT dependency that the lockfile flags only as "peer", so npm
# installs it for the server workspace too. The server never imports it.
RUN npm ci --workspace server --include-workspace-root=false --omit=dev --omit=optional \
  && rm -rf node_modules/react node_modules/react-dom node_modules/scheduler \
  && npm cache clean --force \
  # May not exist (npm hoists everything it can); COPY below needs the folder.
  && mkdir -p server/node_modules

# ─── certs ───────────────────────────────────────────────────────────────────
# RDS servers present certificates from Amazon's own CAs, which Node doesn't trust by
# default. The bundle is pinned by checksum: if AWS changes it, the build fails until the
# new checksum is reviewed here. (Check with: curl -fsS <url> | sha256sum)
FROM os AS certs
ADD --checksum=sha256:90a6f1a7978a1b1b096dca6c57511ca48d3b8cf052f8e704baf358f34ea2f21b   https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem /certs/rds-global-bundle.pem
COPY server/docker/extract-rds-ca.mjs /certs/
# The migration engine reads only the first certificate of a file: give it just our root
# (it must match ca_cert_identifier in infra/live/rds.tf).
ARG RDS_CA_NAME="Amazon RDS ap-south-1 Root CA RSA2048 G1"
# chmod: read-only for everyone (ADD gives remote files 0600, unreadable for the app
# user). Done here, not with COPY --chmod, which would also apply to the new /app/certs folder.
RUN RDS_CA_NAME="$RDS_CA_NAME" node /certs/extract-rds-ca.mjs /certs/rds-global-bundle.pem /certs/rds-root-ca.pem   && chmod 0444 /certs/*.pem

# ─── migrate ─────────────────────────────────────────────────────────────────
# Run once per deploy, BEFORE the new API version starts (ECS one-off task in AWS).
FROM os AS migrate
# The migration engine looks for OpenSSL on the system (slim images don't have the CLI).
RUN apt-get update && apt-get install -y --no-install-recommends openssl   && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/server/node_modules ./server/node_modules
COPY server/package.json server/prisma.config.js server/
COPY server/prisma server/prisma
# Migration URL: ...?sslmode=require&sslcert=/app/certs/rds-root-ca.pem&sslaccept=strict
# (this engine silently IGNORES sslmode=verify-full / sslrootcert: see server/docker/tls-test.sh).
COPY --from=certs /certs/rds-root-ca.pem /app/certs/rds-root-ca.pem
# /tmp keeps its 1777 mode on Fargate (see the VOLUME note in the runtime stage).
VOLUME ["/tmp"]
USER node
WORKDIR /app/server
# DATABASE_URL comes from the environment (SSM Parameter Store in AWS). No .env exists here.
CMD ["node", "/app/node_modules/prisma/build/index.js", "migrate", "deploy"]

# ─── runtime (default target) ────────────────────────────────────────────────
FROM os AS runtime
ENV NODE_ENV=production
WORKDIR /app
# Code and dependencies stay owned by root and are read-only for the app user, so a
# compromised process can't rewrite its own code.
COPY --from=prod-deps /app/node_modules ./node_modules
COPY --from=prod-deps /app/server/node_modules ./server/node_modules
COPY package.json ./
COPY server/package.json server/
COPY server/src server/src
COPY --from=build /app/server/src/generated server/src/generated
# App URL: ...?sslmode=verify-full&sslrootcert=/app/certs/rds-global-bundle.pem
COPY --from=certs /certs/rds-global-bundle.pem /app/certs/rds-global-bundle.pem
# The only writable places: local file storage and upload temp files. (In AWS, files go
# to S3, and the root filesystem is read-only: ECS mounts a writable volume on
# tmp-uploads; the smoke test does the same with --read-only + anonymous volumes.)
RUN mkdir -p server/storage-data server/tmp-uploads \
  && chown node:node server/storage-data server/tmp-uploads
# Fargate mounts EMPTY, root-owned (755) volumes on the task definition's containerPaths,
# unless the image declares the same paths as VOLUMEs: then it copies the image's folder
# (owner + mode) into the volume. Without this, the node user gets EACCES in tmp-uploads.
# Must match infra/live/ecs.tf (mountPoints); smoke-test.sh checks it. Keep it the last
# instruction that touches these paths: later RUN changes inside a VOLUME are discarded.
VOLUME ["/tmp", "/app/server/tmp-uploads"]
USER node
WORKDIR /app/server
# The git commit, shown by GET /api/health. Part of the image, not of the task definition,
# so it always describes the code that is really running. Last, so it busts no other layer.
ARG APP_VERSION=dev
ENV APP_VERSION=$APP_VERSION
EXPOSE 4000
# Docker's own health check (docker ps shows "healthy"). ECS and the ALB use their own
# checks against the same endpoint. No curl in slim images: Node's fetch does the job.
HEALTHCHECK --interval=30s --timeout=3s --start-period=15s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:' + (process.env.PORT || 4000) + '/api/health').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
# Node runs as PID 1 and handles SIGTERM itself (graceful shutdown in server.js).
CMD ["node", "src/server.js"]
