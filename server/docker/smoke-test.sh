#!/usr/bin/env bash
# Smoke test for the Docker images (Phase 8, step 1). Run from the repository root:
#
#   bash server/docker/smoke-test.sh
#
# Builds both images, checks how they are built, then runs them against a THROWAWAY
# database in the test Postgres container (never the dev database): migrations,
# health, a real register → upload → download, and a graceful stop. Cleans up after.
# Secrets are random per run and only passed as environment variables.
set -euo pipefail

API=clouddrive-api:local
MIGRATE=clouddrive-migrate:local
NET=clouddrive_default            # the docker compose network (db-test is reachable as db-test:5432)
DB=clouddrive_docker              # throwaway database inside the TEST container
DB_URL="postgresql://clouddrive:clouddrive_test_password@db-test:5432/$DB"
PORT=4100                         # host port (4000 may be used by `npm run dev`)
BASE="http://127.0.0.1:$PORT"
NAME=clouddrive-api-smoke
PSQL=(docker exec -i clouddrive-db-test psql -U clouddrive -d clouddrive_test -q -v ON_ERROR_STOP=1)
# Like ECS (readonlyRootFilesystem): nothing in the image is writable, only these mounts.
# Read-only problems then show up here instead of on AWS.
# /tmp and tmp-uploads get fresh anonymous volumes, like Fargate's: the folder's owner
# comes from the IMAGE, never from a flag here (a tmpfs with uid=1000 once hid an EACCES
# that only happened on Fargate). storage-data is local-driver only (not used on AWS).
RO=(--read-only -v /tmp)
RO_API=("${RO[@]}" -v /app/server/tmp-uploads
  --tmpfs /app/server/storage-data:rw,size=64m,uid=1000,gid=1000,mode=0700)

pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘ %s\033[0m\n' "$1"; exit 1; }
random() { node -e 'console.log(require("node:crypto").randomBytes(32).toString("base64url"))'; }

WORK=$(mktemp -d)
cleanup() {
  docker rm -f -v "$NAME" >/dev/null 2>&1 || true
  "${PSQL[@]}" -c "DROP DATABASE IF EXISTS $DB WITH (FORCE)" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "▶ build"
docker build -q -f server/Dockerfile --build-arg APP_VERSION=abc1234 -t "$API" . >/dev/null
docker build -q -f server/Dockerfile --target migrate -t "$MIGRATE" . >/dev/null
pass "images built ($(docker image inspect "$API" --format '{{.Size}}' | awk '{printf "%d MB", $1/1024/1024}') API)"

echo "▶ image checks"
inside() { docker run --rm --entrypoint sh "$API" -c "$1"; }
[ "$(inside 'id -u')" != "0" ] || fail "the API runs as root"
pass "runs as a non-root user ($(inside 'id -un'))"
inside 'test ! -e /app/server/.env && test ! -e /app/.env' || fail ".env file inside the image"
pass "no .env file in the image"
inside 'cd /app/node_modules && test ! -e prisma && test ! -e vitest && test ! -e eslint && test ! -e react' \
  || fail "dev tools in the runtime image"
pass "no dev tools (prisma CLI, vitest, eslint, react) in the runtime image"
inside 'touch /app/server/src/x 2>/dev/null' && fail "the app can modify its own code" || true
pass "code is read-only for the app user"
# Fargate keeps a mounted folder's owner/mode only for paths the image declares as VOLUME
# (see server/Dockerfile). Every containerPath in infra/live/ecs.tf must be declared.
volumes() { docker image inspect "$1" --format '{{range $p, $_ := .Config.Volumes}}{{$p}} {{end}}'; }
for path in /tmp /app/server/tmp-uploads; do
  [[ " $(volumes "$API") " == *" $path "* ]] || fail "API image does not declare VOLUME $path (EACCES on Fargate)"
done
[[ " $(volumes "$MIGRATE") " == *" /tmp "* ]] || fail "migrate image does not declare VOLUME /tmp"
pass "ECS mount paths are image VOLUMEs (Fargate keeps their owner): $(volumes "$API")"
inside 'stat -c "%U %a" /app/server/tmp-uploads /tmp' | tr '\n' ' ' | grep -q '^node 755 root 1777 $' \
  || fail "unexpected owner/mode: $(inside 'stat -c "%n %U %a" /app/server/tmp-uploads /tmp' | tr '\n' ' ')"
pass "tmp-uploads owned by node, /tmp is 1777"

echo "▶ production refuses unsafe settings"
COMMON=(-e DATABASE_URL="$DB_URL" -e JWT_ACCESS_SECRET="$(random)" -e STORAGE_SIGNING_SECRET="$(random)")
if out=$(docker run --rm --network "$NET" "${COMMON[@]}" -e NODE_ENV=production -e COOKIE_SECURE=true "$API" 2>&1); then
  fail "production started with the console email provider"
fi
grep -q EMAIL_PROVIDER <<<"$out" || fail "production failed, but not for the expected reason: $out"
pass "NODE_ENV=production refuses EMAIL_PROVIDER=console (SES needs EMAIL_PROVIDER=ses)"

echo "▶ migrations (throwaway database $DB in the test container, read-only root)"
"${PSQL[@]}" -c "DROP DATABASE IF EXISTS $DB WITH (FORCE)" -c "CREATE DATABASE $DB"
docker run --rm "${RO[@]}" --network "$NET" -e DATABASE_URL="$DB_URL" "$MIGRATE" >"$WORK/migrate.log" 2>&1 \
  || { cat "$WORK/migrate.log"; fail "migrate deploy failed"; }
pass "prisma migrate deploy: $(grep -c '^Applying migration' "$WORK/migrate.log" || true) migrations applied"

echo "▶ run the API (read-only root; writable: /tmp, tmp-uploads, storage-data)"
# NODE_ENV=test: reads no .env file, JSON logs, no prod-only rules (local storage, console email).
docker run -d --name "$NAME" "${RO_API[@]}" --network "$NET" -p "127.0.0.1:$PORT:4000" \
  "${COMMON[@]}" -e NODE_ENV=test -e LOG_LEVEL=info \
  -e JOBS_ENABLED=false \
  -e CORS_ORIGINS="$BASE" -e APP_URL="$BASE" "$API" >/dev/null
for _ in $(seq 1 60); do
  status=$(docker inspect "$NAME" --format '{{.State.Health.Status}}')
  [ "$status" = healthy ] && break
  [ "$(docker inspect "$NAME" --format '{{.State.Running}}')" = true ] || { docker logs "$NAME"; fail "container exited"; }
  sleep 1
done
[ "$status" = healthy ] || { docker logs "$NAME"; fail "never became healthy ($status)"; }
pass "Docker HEALTHCHECK: healthy"
docker exec "$NAME" sh -c 'touch /app/server/x 2>/dev/null' && fail "the root filesystem is writable" || true
pass "root filesystem is read-only (only the mounted folders are writable)"
[ "$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/health/ready")" = 200 ] || fail "/api/health/ready is not 200"
pass "/api/health/ready: database + storage OK"
version=$(curl -s "$BASE/api/health" | node -pe 'JSON.parse(require("fs").readFileSync(0)).data.version')
[ "$version" = abc1234 ] || fail "/api/health reports version '$version', not the one it was built with"
pass "/api/health: reports the version of the build"

echo "▶ a real request flow"
cd "$WORK"
J=jar.txt
H=(-H "Origin: $BASE")
CSRF=$(curl -s -c $J -b $J "$BASE/api/auth/csrf" | node -pe 'JSON.parse(require("fs").readFileSync(0)).data.csrfToken')
code=$(curl -s -o reg.json -w '%{http_code}' -c $J -b $J "${H[@]}" -H "X-CSRF-Token: $CSRF" \
  -H 'Content-Type: application/json' \
  -d '{"name":"Smoke Test","email":"smoke@example.com","password":"smoke-test-password-1"}' "$BASE/api/auth/register")
[ "$code" = 201 ] || { cat reg.json; fail "register: $code"; }
pass "register + login cookie"
printf 'Hello from the Docker smoke test\n' > hello.txt
code=$(curl -s -o up.json -w '%{http_code}' -b $J "${H[@]}" -H "X-CSRF-Token: $CSRF" \
  -F "files=@hello.txt;type=text/plain" "$BASE/api/files/upload")
FILE=$(node -pe 'JSON.parse(require("fs").readFileSync("up.json")).data?.uploaded?.[0]?.id ?? ""')
[ "$code" = 201 ] && [ -n "$FILE" ] || {
  cat up.json; docker logs "$NAME" 2>&1 | tail -5; fail "upload: HTTP $code (is tmp-uploads writable?)"
}
pass "upload (temp file + stored file on the writable mounts)"
URL=$(curl -s -b $J "$BASE/api/files/$FILE/download" | node -pe 'JSON.parse(require("fs").readFileSync(0)).data.url')
curl -s "$BASE$URL" -o back.txt
cmp -s hello.txt back.txt || fail "downloaded bytes differ"
pass "signed download returns the exact bytes"
cd - >/dev/null

echo "▶ scheduled jobs (same image, other command: node src/run-jobs.js)"
docker logs "$NAME" 2>&1 | grep -q '"jobs":\["cleanupTempFiles"\]' || fail "JOBS_ENABLED=false: the API should only clean its temp files"
pass "the API only cleans its own temp files (JOBS_ENABLED=false)"
docker run --rm "${RO_API[@]}" --network "$NET" "${COMMON[@]}" -e NODE_ENV=test -e LOG_LEVEL=info \
  "$API" node src/run-jobs.js >"$WORK/jobs.log" 2>&1 || { cat "$WORK/jobs.log"; fail "the jobs run failed"; }
grep -q '"event":"jobs_run_succeeded"' "$WORK/jobs.log" || { cat "$WORK/jobs.log"; fail "no success event"; }
pass "jobs run once with a read-only root, exit code 0"

echo "▶ graceful stop"
docker stop -t 15 "$NAME" >/dev/null
[ "$(docker inspect "$NAME" --format '{{.State.ExitCode}}')" = 0 ] || fail "exit code $(docker inspect "$NAME" --format '{{.State.ExitCode}}')"
docker logs "$NAME" 2>&1 | grep -q 'Shutdown complete' || fail "no graceful shutdown in the logs"
pass "SIGTERM → graceful shutdown, exit code 0"

echo "✔ all smoke checks passed"
