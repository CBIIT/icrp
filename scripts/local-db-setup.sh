#!/usr/bin/env bash
# Build and start local databases for ICRP development:
#   - SQL Server 2022 Developer Edition with Full-Text Search (for icrp_data / icrp_dataload) and SqlPackage
#   - MySQL 8.0 (for the Drupal database)
#
# Safe to re-run: it reuses the existing settings, image and data volumes.
# This only sets up empty servers. Loading data is a separate step.
#
# Usage: scripts/local-db-setup.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

step "Checking prerequisites"
require_docker
echo "Docker: $(docker version --format '{{.Server.Platform.Name}} {{.Server.Version}}')"
ARCH="$(uname -m)"
if [ "$ARCH" = "arm64" ]; then
  echo "Apple Silicon Mac: SQL Server runs as an Intel (amd64) image under emulation."
  echo "In Docker Desktop Settings (General, or Virtual Machine Options in newer versions),"
  echo "make sure 'Use Rosetta for x86_64/amd64 emulation on Apple Silicon' is on."
fi

if [ ! -f "$ENV_FILE" ]; then
  step "Creating scripts/local-db/.env with random local-only passwords"
  # SQL Server requires 3 of 4 character classes; the suffix guarantees that.
  (
    umask 077
    cat >"$ENV_FILE" <<EOF
# Local-only settings for scripts/local-db. Git-ignored. Don't reuse these passwords anywhere.
MSSQL_VERSION=2022
MSSQL_PORT=1433
MSSQL_SA_PASSWORD=$(openssl rand -hex 12)Aa1-
MYSQL_VERSION=8.0
MYSQL_PORT=3306
MYSQL_DATABASE=icrp
MYSQL_USER=icrp
MYSQL_PASSWORD=$(openssl rand -hex 12)
MYSQL_ROOT_PASSWORD=$(openssl rand -hex 12)
EOF
  )
else
  step "Using existing scripts/local-db/.env"
fi
load_env

if [ -z "$(dc ps --status running -q 2>/dev/null)" ]; then
  step "Checking ports $MSSQL_PORT (SQL Server) and $MYSQL_PORT (MySQL) are free"
  for port in "$MSSQL_PORT" "$MYSQL_PORT"; do
    if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
      lsof -nP -iTCP:"$port" -sTCP:LISTEN | sed -n '1,3p'
      die "Port $port is in use (maybe the repo's docker-compose mysql/mssql). Stop it, or change the port in scripts/local-db/.env."
    fi
  done
fi

step "Collecting CA certificates for the image build (needed behind NIH HTTPS inspection)"
mkdir -p "$DB_DIR/import"
collect_ca_certs "$DB_DIR/certs"

step "Building the SQL Server image with full-text search (the first build takes several minutes)"
dc build mssql

step "Starting containers"
dc up -d

wait_healthy() {
  local svc=$1 id status=starting
  id="$(dc ps -q "$svc")"
  [ -n "$id" ] || die "$svc container did not start."
  for _ in $(seq 1 120); do
    status="$(docker inspect -f '{{.State.Health.Status}}' "$id" 2>/dev/null || echo missing)"
    case "$status" in
      healthy) echo "$svc: healthy"; return 0 ;;
      unhealthy | missing) break ;;
    esac
    sleep 5
  done
  printf '%s did not become healthy (status: %s). Last log lines:\n' "$svc" "$status" >&2
  dc logs --tail 40 "$svc" >&2
  return 1
}

step "Waiting for the databases to be ready (SQL Server's first start can take a few minutes)"
wait_healthy mysql
if ! wait_healthy mssql; then
  [ "$ARCH" = "arm64" ] && echo "On Apple Silicon this usually means Rosetta emulation is off (see the note at the top)." >&2
  exit 1
fi

step "Verifying SQL Server"
dc exec -T mssql sqlq -h -1 -W -Q "SET NOCOUNT ON; SELECT CONCAT('Version: ', CAST(SERVERPROPERTY('ProductVersion') AS varchar(30)), ' (', CAST(SERVERPROPERTY('Edition') AS varchar(60)), ')')"
fts="$(dc exec -T mssql sqlq -h -1 -W -Q "SET NOCOUNT ON; SELECT FULLTEXTSERVICEPROPERTY('IsFullTextInstalled')" | tr -d '[:space:]')"
[ "$fts" = "1" ] || die "Full-text search is NOT installed in the SQL Server container (got '$fts')."
echo "Full-text search: installed"

step "Verifying MySQL"
echo "Version: $(dc exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot -N -e "SELECT VERSION()"')"

cat <<EOF

Done. Both databases are running and empty.

  SQL Server  localhost,$MSSQL_PORT    user sa
  MySQL       127.0.0.1:$MYSQL_PORT    database $MYSQL_DATABASE, user $MYSQL_USER (root also available)
  Passwords   scripts/local-db/.env
  From other containers (e.g. the Drupal site): host.docker.internal instead of localhost

  SQL prompt  scripts/local-db-shell.sh mssql   |   scripts/local-db-shell.sh mysql
  Stop        scripts/local-db-stop.sh          (data is kept; re-run this script to start again)
  Data files  put dumps/exports in scripts/local-db/import/ (mounted at /import in both containers)
EOF
