#!/usr/bin/env bash
# Deploy work from this branch to the LOCAL databases and site (never dev), following a manifest in
# scripts/local-db/deploy/NAME.txt. Each manifest line is one of:
#   sql DATABASE FILE          run a .sql file (path relative to the repo root)
#   procs DATABASE NAME...     (re)create stored procedures from the repo's schema files (local-db/extract-procs.py)
#   drush ARGS...              run drush in the local site container (e.g. "drush cr")
# Blank lines and lines starting with # are ignored. Stops at the first error.
#
# Usage: scripts/local-deploy.sh NAME        e.g. scripts/local-deploy.sh 11792
#        scripts/local-deploy.sh --list
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

MANIFESTS="$DB_DIR/deploy"
if [ "${1:-}" = "--list" ]; then ls "$MANIFESTS" | sed 's/\.txt$//'; exit 0; fi
[ $# -eq 1 ] || die "Usage: scripts/local-deploy.sh NAME   (scripts/local-deploy.sh --list shows the names)"
MANIFEST="$MANIFESTS/$1.txt"
[ -f "$MANIFEST" ] || die "No manifest $MANIFEST"

require_docker
load_env
[ -n "$(dc ps --status running -q mssql 2>/dev/null)" ] || die "The local SQL Server isn't running. Start it with scripts/local-db-setup.sh."

NAME=$1
branch="$(git -C "$REPO_ROOT" branch --show-current 2>/dev/null || echo '?')"
step "Deploying '$NAME' from branch $branch to the LOCAL databases and site"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
n=0
# The manifest is read on fd 3 and every step gets </dev/null: docker (compose) exec reads stdin and would otherwise
# swallow the rest of the manifest.
while IFS= read -r line <&3 || [ -n "$line" ]; do
  line="${line%%$'\r'}"
  case "$line" in '' | \#*) continue ;; esac
  n=$((n + 1))
  # shellcheck disable=SC2086
  set -- $line
  kind=$1; shift
  case "$kind" in
    sql)
      [ $# -eq 2 ] || die "Manifest line $n: sql DATABASE FILE"
      echo "--- [$n] $2 → $1"
      "$SCRIPT_DIR/local-db-apply-sql.sh" "$1" "$REPO_ROOT/$2" </dev/null | { grep -v '^==> ' || true; } || die "Step $n failed: $line"
      ;;
    procs)
      [ $# -ge 2 ] || die "Manifest line $n: procs DATABASE NAME..."
      db=$1; shift
      echo "--- [$n] procedures → $db: $*"
      python3 -I "$DB_DIR/extract-procs.py" "$@" >"$WORK/procs-$n.sql"
      "$SCRIPT_DIR/local-db-apply-sql.sh" "$db" "$WORK/procs-$n.sql" </dev/null | { grep -v '^==> ' || true; } || die "Step $n failed: $line"
      ;;
    drush)
      echo "--- [$n] drush $*"
      docker exec --user icrp --workdir /var/www/html icrp-local-site /var/www/html/vendor/bin/drush \
        --uri="http://localhost:${ICRP_SITE_PORT:-8000}" "$@" </dev/null ||
        die "Step $n failed (is the site running? scripts/local-site-up.sh): $line"
      ;;
    *) die "Manifest line $n: unknown step '$kind'" ;;
  esac
done 3<"$MANIFEST"
step "Deployed '$NAME' ($n steps)"
