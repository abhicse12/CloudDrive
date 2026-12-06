#!/usr/bin/env bash
# TLS test for the database connection (Phase 8). Run from the repository root:
#
#   bash server/docker/tls-test.sh
#
# Starts a throwaway TLS-only Postgres 17 (like RDS with rds.force_ssl=1) whose server
# certificate comes from a test CA made on the fly (temp folder, deleted after). The test
# CA is mounted over /app/certs, so the images run with the EXACT URL formats and paths
# used in AWS:
#
#   app (pg driver)         ?sslmode=verify-full&sslrootcert=/app/certs/rds-global-bundle.pem
#   migrations (Prisma CLI) ?sslmode=require&sslcert=/app/certs/rds-root-ca.pem&sslaccept=strict
#
# Two formats because the migration engine silently IGNORES sslmode=verify-full and
# sslrootcert (it connects without verifying anything), and reads only the FIRST
# certificate of a file. Both containers also run with a read-only root filesystem.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Git Bash on Windows: don't rewrite /app/... paths

API=clouddrive-api:local
MIGRATE=clouddrive-migrate:local
NET=clouddrive-tlstest
PG=clouddrive-pg-tls
APP=clouddrive-api-tls
DB_PASS=tls_test_password
BASE_URL="postgresql://clouddrive:$DB_PASS@$PG:5432/clouddrive"
APP_URL_TLS="$BASE_URL?sslmode=verify-full&sslrootcert=/app/certs/rds-global-bundle.pem"
MIGRATE_URL_TLS="$BASE_URL?sslmode=require&sslcert=/app/certs/rds-root-ca.pem&sslaccept=strict"
RO=(--read-only --tmpfs /tmp:rw,size=64m)

pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘ %s\033[0m\n' "$1"; exit 1; }
host_path() { if command -v cygpath >/dev/null; then cygpath -w "$1"; else echo "$1"; fi; }

WORK=$(mktemp -d)
# Git Bash: a C:/... path works for both Windows programs (openssl, docker) and bash.
if command -v cygpath >/dev/null; then WORK=$(cygpath -m "$WORK"); fi
cleanup() {
  docker rm -f "$APP" "$PG" >/dev/null 2>&1 || true
  docker network rm "$NET" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "▶ test certificates (temporary, never committed)"
mkdir -p "$WORK/good" "$WORK/bad" "$WORK/pg"
cert() { openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$1" -keyout "$2.key" -out "$2.crt" 2>/dev/null; }
cert "CloudDrive Test CA" "$WORK/ca"
cert "Some Other CA" "$WORK/other"
openssl req -newkey rsa:2048 -nodes -subj "/CN=$PG" -keyout "$WORK/pg/server.key" -out "$WORK/server.csr" 2>/dev/null
printf 'subjectAltName=DNS:%s\n' "$PG" >"$WORK/san.ext"
openssl x509 -req -in "$WORK/server.csr" -CA "$WORK/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial -days 1 \
  -extfile "$WORK/san.ext" -out "$WORK/pg/server.crt" 2>/dev/null
printf 'local all all trust\nhostssl all all all scram-sha-256\n' >"$WORK/pg/pg_hba.conf" # TLS only
# "good": what the images expect, but signed by the test CA. The bundle holds the right
# CA SECOND, like the real 114-certificate bundle (pg must read all of it).
cat "$WORK/other.crt" "$WORK/ca.crt" >"$WORK/good/rds-global-bundle.pem"
cp "$WORK/ca.crt" "$WORK/good/rds-root-ca.pem"
cp "$WORK/other.crt" "$WORK/bad/rds-global-bundle.pem"
cp "$WORK/other.crt" "$WORK/bad/rds-root-ca.pem"
chmod -R a+rX "$WORK"
GOOD=(-v "$(host_path "$WORK/good"):/app/certs:ro")
BAD=(-v "$(host_path "$WORK/bad"):/app/certs:ro")
pass "test CA, server certificate for \"$PG\", TLS-only pg_hba.conf"

echo "▶ TLS-only Postgres 17"
docker build -q -f server/Dockerfile -t "$API" . >/dev/null
docker build -q -f server/Dockerfile --target migrate -t "$MIGRATE" . >/dev/null
docker network create "$NET" >/dev/null
docker run -d --name "$PG" --network "$NET" -e POSTGRES_USER=clouddrive -e POSTGRES_PASSWORD="$DB_PASS" \
  -e POSTGRES_DB=clouddrive -v "$(host_path "$WORK/pg"):/certs:ro" --entrypoint sh postgres:17-alpine -c \
  'cp /certs/* /tmp/ && chown postgres /tmp/server.* /tmp/pg_hba.conf && chmod 600 /tmp/server.key &&
   exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/tmp/server.crt -c ssl_key_file=/tmp/server.key -c hba_file=/tmp/pg_hba.conf' >/dev/null
for _ in $(seq 1 30); do docker exec "$PG" pg_isready -U clouddrive -q 2>/dev/null && break; sleep 1; done
# The entrypoint restarts the server once after init: wait until TCP connections work.
for _ in $(seq 1 30); do docker exec "$PG" psql -h 127.0.0.1 -U clouddrive -tAc 'select 1' >/dev/null 2>&1 && break; sleep 1; done
PG_IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$PG")
pass "running ($PG_IP), ssl=$(docker exec "$PG" psql -U clouddrive -tAc 'show ssl')"

migrate() { docker run --rm "${RO[@]}" --network "$NET" "$@" "$MIGRATE" 2>&1 | grep -vE 'prisma:warn|Please manually install'; }
# Connects with the app's pg driver inside the API image; prints OK or FAIL <code>.
pg_connect() {
  docker run --rm "${RO[@]}" --network "$NET" "$@" --entrypoint node "$API" -e '
    const pg = require("/app/node_modules/pg");
    const c = new pg.Client({ connectionString: process.env.URL });
    c.connect()
      .then(() => c.query("select ssl from pg_stat_ssl where pid = pg_backend_pid()"))
      .then((r) => { console.log(r.rows[0].ssl ? "OK" : "NO-TLS"); return c.end(); })
      .catch((e) => { console.log("FAIL", e.code || e.message); process.exit(1); });' 2>&1 | tail -1 || true
}

echo "▶ migrations (Prisma engine, read-only root)"
out=$(migrate "${GOOD[@]}" -e DATABASE_URL="$MIGRATE_URL_TLS") || { echo "$out"; fail "migrate deploy failed"; }
pass "verified TLS: $(grep -c '^Applying migration' <<<"$out") migrations applied"
out=$(migrate "${BAD[@]}" -e DATABASE_URL="$MIGRATE_URL_TLS" || true)
grep -q 'P1011' <<<"$out" || { echo "$out"; fail "migrations connected with an UNTRUSTED CA"; }
pass "untrusted CA → refused (P1011)"
out=$(migrate "${GOOD[@]}" -e DATABASE_URL="postgresql://clouddrive:$DB_PASS@$PG_IP:5432/clouddrive?sslmode=require&sslcert=/app/certs/rds-root-ca.pem&sslaccept=strict" || true)
grep -q 'P1011' <<<"$out" || { echo "$out"; fail "migrations accepted a certificate for another host name"; }
pass "wrong host name (connecting by IP) → refused (P1011)"
out=$(migrate "${BAD[@]}" -e DATABASE_URL="$BASE_URL?sslmode=verify-full&sslrootcert=/app/certs/rds-root-ca.pem" || true)
if grep -qE 'No pending|applied' <<<"$out"; then
  pass "known trap still present: verify-full/sslrootcert is ignored by this engine (connected with an untrusted CA)"
else
  printf '  \033[33m!\033[0m the engine now honours verify-full/sslrootcert: the migration URL could be simplified\n'
fi

echo "▶ app driver (pg, read-only root)"
[ "$(pg_connect "${GOOD[@]}" -e URL="$APP_URL_TLS")" = OK ] || fail "app could not connect with verified TLS"
pass "verified TLS (right CA is the 2nd certificate in the bundle)"
r=$(pg_connect "${BAD[@]}" -e URL="$APP_URL_TLS")
[[ $r == FAIL* ]] || fail "app connected with an UNTRUSTED CA ($r)"
pass "untrusted CA → refused (${r#FAIL })"
r=$(pg_connect "${GOOD[@]}" -e URL="postgresql://clouddrive:$DB_PASS@$PG_IP:5432/clouddrive?sslmode=verify-full&sslrootcert=/app/certs/rds-global-bundle.pem")
[[ $r == FAIL* ]] || fail "app accepted a certificate for another host name ($r)"
pass "wrong host name → refused (${r#FAIL })"
r=$(pg_connect "${GOOD[@]}" -e URL="$BASE_URL?sslmode=disable")
[[ $r == FAIL* ]] || fail "the server accepted a connection without TLS ($r)"
pass "no TLS → refused by the server (like rds.force_ssl=1)"

echo "▶ the API itself (read-only root, TLS database)"
random() { node -e 'console.log(require("node:crypto").randomBytes(32).toString("base64url"))'; }
docker run -d --name "$APP" "${RO[@]}" --tmpfs /app/server/tmp-uploads:rw,size=64m,uid=1000,gid=1000,mode=0700 \
  --tmpfs /app/server/storage-data:rw,size=64m,uid=1000,gid=1000,mode=0700 \
  --network "$NET" "${GOOD[@]}" -e NODE_ENV=test -e LOG_LEVEL=info -e DATABASE_URL="$APP_URL_TLS" \
  -e JWT_ACCESS_SECRET="$(random)" -e STORAGE_SIGNING_SECRET="$(random)" "$API" >/dev/null
for _ in $(seq 1 60); do
  status=$(docker inspect "$APP" --format '{{.State.Health.Status}}')
  [ "$status" = healthy ] && break
  [ "$(docker inspect "$APP" --format '{{.State.Running}}')" = true ] || { docker logs "$APP"; fail "API exited"; }
  sleep 1
done
[ "$status" = healthy ] || { docker logs "$APP"; fail "API never became healthy"; }
code=$(docker exec "$APP" node -e 'fetch("http://127.0.0.1:4000/api/health/ready").then((r) => console.log(r.status))')
[ "$code" = 200 ] || { docker logs "$APP"; fail "/api/health/ready answered $code"; }
pass "healthy, /api/health/ready 200 (database over verified TLS)"

echo "✔ all TLS checks passed"
