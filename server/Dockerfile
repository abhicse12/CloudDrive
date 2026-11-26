# syntax=docker/dockerfile:1
#
# CloudDrive API image. Build from the REPOSITORY ROOT (npm workspaces need the root
# package.json and lockfile):
#
#   docker build -f server/Dockerfile -t clouddrive-api .                    # the API
#   docker build -f server/Dockerfile --target migrate -t clouddrive-migrate .  # migrations
#
# Stages:
#   build      all dependencies (incl. the Prisma CLI) + `prisma generate`
#   prod-deps  production dependencies only (npm ci --omit=dev)
#   migrate    one-off task: `prisma migrate deploy` (needs the CLI, a devDependency)
#   runtime    the API: production deps + code + generated client, non-root (default)

ARG NODE_VERSION=24.12.0

# ─── base ────────────────────────────────────────────────────────────────────
# Debian "slim" (glibc), not Alpine (musl): bcrypt ships prebuilt binaries for glibc,
# so nothing has to be compiled during the build.
FROM node:${NODE_VERSION}-bookworm-slim AS base
WORKDIR /app
# Only the manifests first: Docker caches this layer, so `npm ci` reruns only when
# dependencies change, not on every code change.
COPY package.json package-lock.json ./
COPY client/package.json client/
COPY server/package.json server/

# ─── build ───────────────────────────────────────────────────────────────────
FROM base AS build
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

# ─── migrate ─────────────────────────────────────────────────────────────────
# Run once per deploy, BEFORE the new API version starts (ECS one-off task in AWS).
FROM node:${NODE_VERSION}-bookworm-slim AS migrate
WORKDIR /app
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/server/node_modules ./server/node_modules
COPY server/package.json server/prisma.config.js server/
COPY server/prisma server/prisma
USER node
WORKDIR /app/server
# DATABASE_URL comes from the environment (SSM Parameter Store in AWS). No .env exists here.
CMD ["node", "/app/node_modules/prisma/build/index.js", "migrate", "deploy"]

# ─── runtime (default target) ────────────────────────────────────────────────
FROM node:${NODE_VERSION}-bookworm-slim AS runtime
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
# The only writable places: local file storage and upload temp files. (In AWS, files go
# to S3; these folders are then only used for uploads in progress.)
RUN mkdir -p server/storage-data server/tmp-uploads \
  && chown node:node server/storage-data server/tmp-uploads
USER node
WORKDIR /app/server
EXPOSE 4000
# Docker's own health check (docker ps shows "healthy"). ECS and the ALB use their own
# checks against the same endpoint. No curl in slim images: Node's fetch does the job.
HEALTHCHECK --interval=30s --timeout=3s --start-period=15s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:' + (process.env.PORT || 4000) + '/api/health').then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))"]
# Node runs as PID 1 and handles SIGTERM itself (graceful shutdown in server.js).
CMD ["node", "src/server.js"]
