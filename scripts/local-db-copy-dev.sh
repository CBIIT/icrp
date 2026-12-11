#!/usr/bin/env bash
# Copy ICRP's SQL Server databases from the dev tier into the local SQL Server container.
# Always use --via-server (see docs/replicate-dev-to-local.local.md):
#
#   scripts/local-db-copy-dev.sh --via-server
#
# How it works with --via-server (nothing on dev is changed):
#   1. Connects through the bastion and signs in to dev's SQL Server over a small SSH tunnel,
#      only to check the password, the versions and dev's table counts.
#   2. Runs SqlPackage ON the dev server (JUMP_HOST), which reaches the database directly, as a
#      background job, and exports to a .bacpac there.
#   3. Copies the .bacpac to scripts/local-db/import/ in 64 MB checksummed chunks.
#   4. Imports it into the local SQL Server (removing dev's database users first if the import
#      refuses them) and compares table and row counts.
# Without --via-server the whole export streams through the bastion; that dropped mid-way and
# overloaded the shared bastion, so don't use it.
#
# Usage: scripts/local-db-copy-dev.sh [options] [database ...]
#   database    icrp_data (the default) and/or icrp_dataload
#   --via-server   export on the dev server and copy the file back in chunks (recommended)
#   --replace      drop and re-create a LOCAL database that already exists
#   --reuse        import the newest complete .bacpac already in import/ instead of exporting again
#   --schema-only  copy the design only (tables, procedures, ...) into an EMPTY local database:
#                  SqlPackage Extract (.dacpac) on the dev server, then Publish locally. Implies --via-server.
#                  Needs VIEW DEFINITION on the database (icrp_app is db_owner on dev's icrp_dataload).
#
# Needs: scripts/local-db-setup.sh run once, and scripts/local-db/remote.env (see remote.env.example).
# Password for REMOTE_MSSQL_USER (default icrp_app): read from the macOS Keychain entry
# service "icrp-dev-mssql", account = the login name, if present; else ICRP_REMOTE_MSSQL_PASSWORD;
# else asked each run and not stored.
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

REPLACE=0
REUSE=0
VIA_SERVER=0
SCHEMA_ONLY=0
WANT_DATA=0
WANT_LOAD=0
while [ $# -gt 0 ]; do
  case "$1" in
    --replace) REPLACE=1 ;;
    --reuse) REUSE=1 ;;
    --via-server) VIA_SERVER=1 ;;
    --schema-only) SCHEMA_ONLY=1; VIA_SERVER=1 ;;
    -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    icrp_data) WANT_DATA=1 ;;
    icrp_dataload) WANT_LOAD=1 ;;
    *) die "Unknown argument '$1'. See: scripts/local-db-copy-dev.sh --help" ;;
  esac
  shift
done
# icrp_data always goes first: icrp_dataload's procedures refer to it
[ "$WANT_LOAD" = 1 ] || WANT_DATA=1
DBS=""
[ "$WANT_DATA" = 1 ] && DBS="icrp_data"
[ "$WANT_LOAD" = 1 ] && DBS="$DBS icrp_dataload"

# shellcheck source=local-db/remote.sh
. "$DB_DIR/remote.sh"

# export_bacpac DATABASE FILE_NAME [EXTRA_PROPERTY]: SqlPackage export from dev into import/
export_bacpac() {
  # shellcheck disable=SC2016
  docker exec -e SQLQ_PASSWORD "$CID" bash -c 'exec sqlpackage /Action:Export \
      "/SourceServerName:$1" "/SourceDatabaseName:$2" "/SourceUser:$3" "/SourcePassword:$SQLQ_PASSWORD" \
      /SourceEncryptConnection:True /SourceTrustServerCertificate:True \
      "/TargetFile:$4" /p:VerifyFullTextDocumentTypesSupported=False ${5:+"$5"}' \
    _ "host.docker.internal,$TUNNEL_PORT" "$1" "$REMOTE_MSSQL_USER" "/import/$2" "${3:-}"
}
TABLE_STATS="SELECT CONCAT(COUNT(DISTINCT t.object_id), ' tables, about ', ISNULL(SUM(p.rows), 0), ' rows') FROM sys.tables t JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)"

# import_bacpac FILE DATABASE: SqlPackage import of a local .bacpac into the local SQL Server
import_bacpac() {
  # shellcheck disable=SC2016
  docker exec "$CID" bash -c 'exec sqlpackage /Action:Import "/SourceFile:$1" \
      /TargetServerName:localhost "/TargetDatabaseName:$2" /TargetUser:sa "/TargetPassword:$MSSQL_SA_PASSWORD" \
      /TargetTrustServerCertificate:True' _ "/import/$(basename "$1")" "$2"
}

# publish_dacpac FILE DATABASE: create an empty local database from a design-only .dacpac.
# dev's users, logins and permissions are left out (they're tied to RDS logins; locally you use sa).
publish_dacpac() {
  # shellcheck disable=SC2016
  docker exec "$CID" bash -c 'exec sqlpackage /Action:Publish "/SourceFile:$1" \
      /TargetServerName:localhost "/TargetDatabaseName:$2" /TargetUser:sa "/TargetPassword:$MSSQL_SA_PASSWORD" \
      /TargetTrustServerCertificate:True /p:CreateNewDatabase=True \
      "/p:ExcludeObjectTypes=Users;Logins;RoleMembership;Permissions;ServerRoleMembership"' _ "/import/$(basename "$1")" "$2"
}

# drop_local_db DATABASE: drop the LOCAL copy if it exists (never touches dev)
drop_local_db() {
  if [ "$(local_sql "SELECT COUNT(*) FROM sys.databases WHERE name = N'$1'")" != "0" ]; then
    echo "Dropping the existing LOCAL $1 (dev isn't touched)."
    local_sql "ALTER DATABASE [$1] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE [$1];"
  fi
}

load_remote_env
ensure_local_mssql
open_dev_tunnel
sign_in_dev
if [ "${remote_ver%% *}" -gt "${local_ver%% *}" ]; then
  die "Dev runs a newer SQL Server than the local one, and an export only imports into the same or a newer version. Set MSSQL_VERSION in scripts/local-db/.env to dev's version (16 = 2022, 17 = 2025), then re-run local-db-setup.sh."
fi

copied=""
for db in $DBS; do
  step "Copying $db"
  if [ "$(local_sql "SELECT COUNT(*) FROM sys.databases WHERE name = N'$db'")" != "0" ] && [ "$REPLACE" != 1 ]; then
    echo "A local $db already exists, so it was skipped. Re-run with --replace to overwrite the LOCAL copy."
    continue
  fi

  dev_stats="$(remote_sql "$TABLE_STATS" "$db" 2>/dev/null)" || dev_stats="unknown"
  dev_mb="$(remote_sql "SELECT CAST(SUM(CAST(size AS bigint)) * 8 / 1024 AS int) FROM sys.database_files" "$db" 2>/dev/null)" || dev_mb="?"
  echo "Dev $db: $dev_stats, ${dev_mb} MB on disk"

  bacpac=""
  ext=bacpac
  [ "$SCHEMA_ONLY" = 1 ] && ext=dacpac
  if [ "$REUSE" = 1 ]; then
    # newest first, skipping any file an interrupted export left half-written
    while IFS= read -r f; do
      if python3 -I -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).close()' "$f" 2>/dev/null; then
        bacpac="$f"
        break
      fi
      echo "Skipping $(basename "$f"): it's incomplete (left by an interrupted export). You can move it to the Trash."
    done < <(ls -t "$DB_DIR/import/$db"-dev-*."$ext" 2>/dev/null || true)
    [ -n "$bacpac" ] && echo "Reusing $(basename "$bacpac")"
  fi
  if [ -z "$bacpac" ]; then
    name="$db-dev-$(date +%Y%m%d-%H%M).$ext"
    if [ "$SCHEMA_ONLY" = 1 ]; then
      echo "Copying the design only (no data) of dev's $db."
      if ! export_bacpac_via_server "$db" "$name" 0 Extract; then
        echo "Extract of $db FAILED (see the messages above). Nothing was changed locally." >&2
        continue
      fi
      bacpac="$DB_DIR/import/$name"
    elif [ "$VIA_SERVER" = 1 ]; then
      if ! export_bacpac_via_server "$db" "$name" "$dev_mb"; then
        echo "Export of $db FAILED (see the messages above). Nothing was changed locally." >&2
        continue
      fi
      bacpac="$DB_DIR/import/$name"
    fi
  fi
  if [ -z "$bacpac" ]; then
    echo "Exporting dev $db to scripts/local-db/import/$name (read-only on dev; large databases take a while)..."
    log="$(mktemp)"
    if ! export_bacpac "$db" "$name" "" 2>&1 | tee "$log"; then
      rm -f "$DB_DIR/import/$name"
      ok=0
      if grep -q "SQL71562" "$log"; then
        # Some ICRP procedures (e.g. DataUpload_SyncProd) name databases explicitly, as in
        # [icrp_data].[dbo].[ProjectFunding]. SqlPackage's schema check calls those "external
        # references" and refuses to export, even for the same database. Retry once without that check;
        # SQL Server itself accepts these procedures, so they still import.
        echo
        echo "==> The errors above are SqlPackage's schema check rejecting procedures that name a database"
        echo "    explicitly. Retrying the $db export without that check..."
        if export_bacpac "$db" "$name" "/p:VerifyExtraction=False"; then ok=1; else rm -f "$DB_DIR/import/$name"; fi
      fi
      rm -f "$log"
      if [ "$ok" != 1 ]; then
        echo "Export of $db FAILED (see the messages above). Nothing was changed locally." >&2
        continue
      fi
    fi
    rm -f "$log"
    bacpac="$DB_DIR/import/$name"
  fi

  drop_local_db "$db"
  log="$(mktemp)"
  if [ "$SCHEMA_ONLY" = 1 ]; then
    echo "Creating an empty local $db from the design..."
    if ! publish_dacpac "$bacpac" "$db" 2>&1 | tee "$log"; then
      ok=0
      if grep -q -i -E "SQL74502|login|user" "$log"; then
        echo
        echo "==> Retrying after removing dev's database users from the local .dacpac..."
        if python3 -I "$DB_DIR/strip-bacpac-users.py" "$bacpac"; then
          drop_local_db "$db"
          if publish_dacpac "$bacpac" "$db"; then ok=1; fi
        fi
      fi
      rm -f "$log"
      if [ "$ok" != 1 ]; then
        echo "Creating $db FAILED (see the messages above). The .dacpac is kept: retry with --schema-only --reuse --replace." >&2
        continue
      fi
    fi
  else
  echo "Importing into the local SQL Server..."
  if ! import_bacpac "$bacpac" "$db" 2>&1 | tee "$log"; then
    ok=0
    if grep -q "SQL74502" "$log"; then
      # dev's database users (dbadmin, icrp_app, ...) are tied to RDS logins and can't be recreated
      # here. You sign in locally as sa, so remove them from this local .bacpac and try again.
      echo
      echo "==> The import refused dev's database users (they're tied to RDS logins). Removing them from"
      echo "    the local .bacpac (table data untouched) and retrying..."
      if python3 -I "$DB_DIR/strip-bacpac-users.py" "$bacpac"; then
        drop_local_db "$db"
        if import_bacpac "$bacpac" "$db"; then ok=1; fi
      fi
    fi
    rm -f "$log"
    if [ "$ok" != 1 ]; then
      echo "Import of $db FAILED (see the messages above). The export is kept: retry with --reuse --replace." >&2
      continue
    fi
  fi
  fi
  rm -f "$log"

  echo
  echo "Dev   $db: $dev_stats"
  echo "Local $db: $(local_sql "$TABLE_STATS" "$db")"
  if [ "$SCHEMA_ONLY" = 1 ]; then
    echo "Local $db procedures, views and functions: $(local_sql "SELECT COUNT(*) FROM sys.objects WHERE type IN ('P','V','FN','IF','TF') AND is_ms_shipped = 0" "$db")"
  elif [ "$db" = "icrp_data" ]; then
    echo "Local projects: $(local_sql "SELECT COUNT(*) FROM dbo.Project" "$db")"
    echo "Full-text catalogs (they index in the background after an import):"
    local_sql "SELECT CONCAT('  ', name, CASE FULLTEXTCATALOGPROPERTY(name, 'PopulateStatus') WHEN 0 THEN ' (ready)' ELSE ' (still indexing)' END) FROM sys.fulltext_catalogs" "$db"
  fi
  copied="$copied $db"
done

cat <<EOF

Finished. Copied:${copied:- nothing}
The SSH tunnel is closed. The .bacpac files in scripts/local-db/import/ hold dev data (.dacpac files only the design):
they're git-ignored, but delete them when you no longer need them.
Query the local copy:  scripts/local-db-shell.sh mssql icrp_data
EOF
