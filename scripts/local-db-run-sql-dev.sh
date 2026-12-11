#!/usr/bin/env bash
# Run a .sql file on dev's SQL Server, through the same bastion tunnel as local-db-copy-dev.sh,
# using sqlcmd inside the local SQL Server container. For one-off admin scripts such as
# scripts/local-db/grant-export-login.sql, run as the RDS master user.
#
# Usage: scripts/local-db-run-sql-dev.sh --user LOGIN FILE.sql
#   --user LOGIN   SQL login to run as. For grant-export-login.sql that's the RDS master user,
#                  and whoever has its password types it at the prompt.
#                  Default: REMOTE_MSSQL_USER from remote.env.
#
# If the file uses $(EXPORT_PASSWORD), as grant-export-login.sql does, this script generates a
# strong password for the new login, hands it to sqlcmd as a variable, and saves it in this Mac's
# Keychain (service icrp-dev-mssql, account icrp_export). local-db-copy-dev.sh reads it from there,
# so nobody has to see or send it.
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
# shellcheck source=local-db/remote.sh
. "$DB_DIR/remote.sh"

FILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --user) [ $# -ge 2 ] || die "--user needs a login name."; export REMOTE_MSSQL_USER="$2"; shift ;;
    -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    -*) die "Unknown option '$1'. See: scripts/local-db-run-sql-dev.sh --help" ;;
    *) [ -z "$FILE" ] || die "Give one .sql file."; FILE="$1" ;;
  esac
  shift
done
[ -n "$FILE" ] || die "Usage: scripts/local-db-run-sql-dev.sh --user LOGIN FILE.sql"
[ -f "$FILE" ] || die "File not found: $FILE"

load_remote_env
ensure_local_mssql
open_dev_tunnel
sign_in_dev

NEW_LOGIN_PASSWORD=0
if grep -q '\$(EXPORT_PASSWORD)' "$FILE"; then
  NEW_LOGIN_PASSWORD=1
  # 32 hex characters plus a suffix that covers SQL Server's complexity rules
  EXPORT_PASSWORD="$(openssl rand -hex 16)Aa1-"
else
  EXPORT_PASSWORD=""
fi
export EXPORT_PASSWORD

step "Ready to run $(basename "$FILE") on DEV ($REMOTE_MSSQL_HOST) as $REMOTE_MSSQL_USER"
[ "$NEW_LOGIN_PASSWORD" = 1 ] && echo "A new password for icrp_export has been generated; it will be saved to your Keychain."
read -r -p "Type yes to run it: " answer
[ "$answer" = "yes" ] || die "Cancelled. Nothing was run."

if docker exec -i -e SQLQ_SERVER -e SQLQ_USER -e SQLQ_PASSWORD -e EXPORT_PASSWORD "$CID" \
  sqlq -l 15 -b -i /dev/stdin <"$FILE"; then
  echo
  echo "Ran $(basename "$FILE") on dev successfully."
else
  die "$(basename "$FILE") stopped with an error (see above). Batches before the error may already have run."
fi

if [ "$NEW_LOGIN_PASSWORD" = 1 ]; then
  # 'security' takes the password as an argument; it's a short-lived process on this Mac only.
  security add-generic-password -U -s "$KEYCHAIN_SERVICE" -a icrp_export \
    -l "ICRP dev SQL Server: icrp_export" -w "$EXPORT_PASSWORD"
  cat <<EOF
Saved icrp_export's password in your Keychain (service $KEYCHAIN_SERVICE, account icrp_export).
Copy the dev database with:
  REMOTE_MSSQL_USER=icrp_export scripts/local-db-copy-dev.sh
EOF
fi
