#!/usr/bin/env bash
# Run a .sql file against a database on the LOCAL SQL Server container (never dev), as sa.
#
# Usage: scripts/local-db-apply-sql.sh DATABASE FILE.sql
#   e.g. scripts/local-db-apply-sql.sh icrp_data database/MSSQL/Schema/Release/ICRP_Schema_Update_ProjectStatus.sql
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

[ $# -eq 2 ] || die "Usage: scripts/local-db-apply-sql.sh DATABASE FILE.sql"
db=$1
file=$2
[ -f "$file" ] || die "File not found: $file"

require_docker
load_env
[ -n "$(dc ps --status running -q mssql 2>/dev/null)" ] || die "The local SQL Server isn't running. Start it with scripts/local-db-setup.sh."
exists="$(dc exec -T mssql sqlq -h -1 -W -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases WHERE name = N'$db'")"
[ "$exists" = "1" ] || die "There's no local database named '$db'."

echo "==> Running $(basename "$file") on the LOCAL $db"
dc exec -T mssql sqlq -d "$db" -b -i /dev/stdin <"$file"
echo "==> Done."
