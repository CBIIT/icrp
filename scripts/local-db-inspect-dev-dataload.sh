#!/usr/bin/env bash
# Read-only look at dev's icrp_dataload (the partner-upload staging database), signed in as
# icrp_app: no master password needed, and nothing on dev is changed.
#
# It reports what icrp_app is allowed to see there, then saves the database's design as far as
# it's visible to scripts/local-db/import/dataload-schema/ (git-ignored):
#   permissions.txt  what icrp_app may do in icrp_dataload
#   columns.tsv      every table's columns: type, size, nullability, identity, default
#   indexes.tsv      primary keys and indexes
#   rows.tsv         row count per table (to know whether dev's staging copy holds data)
#   modules.tsv      procedures, views, functions, triggers, and whether their code is readable
#   modules/*.sql    the code of each readable module
#   compare.txt      differences from the local icrp_data
# Those files are what's needed to build an empty local icrp_dataload.
#
# Usage: scripts/local-db-inspect-dev-dataload.sh
# Needs the same setup as local-db-copy-dev.sh (remote.env; icrp_app's password in the Keychain
# entry icrp-dev-mssql / icrp_app, or typed at the prompt).
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
# shellcheck source=local-db/remote.sh
. "$DB_DIR/remote.sh"

DB=icrp_dataload
OUT="$DB_DIR/import/dataload-schema"

# Unlimited-width output for module code (remote_sql trims to the column width)
remote_raw() { docker exec -e SQLQ_SERVER -e SQLQ_USER -e SQLQ_PASSWORD "$CID" sqlq -l 15 -h -1 -y 0 -b -d "$2" -Q "SET NOCOUNT ON; $1"; }

T="CHAR(9)"
COLUMNS_SQL="SELECT CAST(CONCAT(t.name COLLATE DATABASE_DEFAULT, $T, c.column_id, $T, c.name COLLATE DATABASE_DEFAULT, $T, TYPE_NAME(c.user_type_id) COLLATE DATABASE_DEFAULT, $T, c.max_length, $T,
  c.precision, $T, c.scale, $T, c.is_nullable, $T, c.is_identity, $T, ISNULL(CAST(ic.seed_value AS varchar(40)), ''), $T,
  ISNULL(CAST(ic.increment_value AS varchar(40)), ''), $T, ISNULL(dc.definition COLLATE DATABASE_DEFAULT, ''), $T, ISNULL(c.collation_name COLLATE DATABASE_DEFAULT, '')) AS nvarchar(4000))
FROM sys.tables t
JOIN sys.columns c ON c.object_id = t.object_id
LEFT JOIN sys.identity_columns ic ON ic.object_id = c.object_id AND ic.column_id = c.column_id
LEFT JOIN sys.default_constraints dc ON dc.parent_object_id = c.object_id AND dc.parent_column_id = c.column_id
WHERE SCHEMA_NAME(t.schema_id) = 'dbo'
ORDER BY t.name, c.column_id"

INDEXES_SQL="SELECT CAST(CONCAT(t.name COLLATE DATABASE_DEFAULT, $T, i.name COLLATE DATABASE_DEFAULT, $T, i.is_primary_key, $T, i.is_unique, $T, i.type_desc COLLATE DATABASE_DEFAULT, $T,
  ic.key_ordinal, $T, c.name COLLATE DATABASE_DEFAULT, $T, ic.is_descending_key, $T, ic.is_included_column) AS nvarchar(4000))
FROM sys.tables t
JOIN sys.indexes i ON i.object_id = t.object_id AND i.index_id > 0
JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
WHERE SCHEMA_NAME(t.schema_id) = 'dbo'
ORDER BY t.name, i.name, ic.key_ordinal, ic.index_column_id"

ROWS_SQL="SELECT CAST(CONCAT(t.name COLLATE DATABASE_DEFAULT, $T, SUM(p.rows)) AS nvarchar(4000))
FROM sys.tables t JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1)
WHERE SCHEMA_NAME(t.schema_id) = 'dbo' GROUP BY t.name ORDER BY t.name"

MODULES_SQL="SELECT CAST(CONCAT(o.name COLLATE DATABASE_DEFAULT, $T, o.type_desc COLLATE DATABASE_DEFAULT, $T,
  CASE WHEN OBJECT_DEFINITION(o.object_id) IS NULL THEN 0 ELSE 1 END) AS nvarchar(4000))
FROM sys.objects o
WHERE o.type IN ('P', 'V', 'FN', 'IF', 'TF', 'TR') AND o.is_ms_shipped = 0 AND SCHEMA_NAME(o.schema_id) = 'dbo'
ORDER BY o.name"

PERMS_SQL="SELECT CAST(CONCAT('VIEW DEFINITION=', HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'VIEW DEFINITION'),
  '  SELECT=', HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'SELECT'),
  '  EXECUTE=', HAS_PERMS_BY_NAME(DB_NAME(), 'DATABASE', 'EXECUTE'),
  '  db_owner=', ISNULL(IS_ROLEMEMBER('db_owner'), 0),
  '  db_datareader=', ISNULL(IS_ROLEMEMBER('db_datareader'), 0),
  '  db_datawriter=', ISNULL(IS_ROLEMEMBER('db_datawriter'), 0)) AS nvarchar(4000))"

load_remote_env
ensure_local_mssql
[ "$(local_sql "SELECT COUNT(*) FROM sys.databases WHERE name = N'icrp_data'")" = "1" ] ||
  die "The local icrp_data is missing (it's used for the comparison). Run local-db-copy-dev.sh --via-server first."
open_dev_tunnel
sign_in_dev

step "What $REMOTE_MSSQL_USER may do in dev's $DB"
perms="$(remote_sql "$PERMS_SQL" "$DB" 2>&1)" ||
  die "$REMOTE_MSSQL_USER can't open dev's $DB: $perms"
echo "$perms"

rm -rf "$OUT"
mkdir -p "$OUT/modules"
printf '%s\n' "$perms" >"$OUT/permissions.txt"

step "Saving the visible design of dev's $DB (read-only)"
remote_sql "$COLUMNS_SQL" "$DB" >"$OUT/columns.tsv"
remote_sql "$INDEXES_SQL" "$DB" >"$OUT/indexes.tsv"
remote_sql "$ROWS_SQL" "$DB" >"$OUT/rows.tsv"
remote_sql "$MODULES_SQL" "$DB" >"$OUT/modules.tsv"

n_tables="$(cut -f1 "$OUT/columns.tsv" | sort -u | grep -c . || true)"
n_cols="$(grep -c . "$OUT/columns.tsv" || true)"
n_mod="$(grep -c . "$OUT/modules.tsv" || true)"
n_readable="$(awk -F'\t' '$3 == 1' "$OUT/modules.tsv" | grep -c . || true)"
n_rows="$(awk -F'\t' '{ s += $2 } END { print s + 0 }' "$OUT/rows.tsv")"
echo "Tables visible: $n_tables ($n_cols columns), about $n_rows rows in total"
echo "Procedures/views/functions/triggers visible: $n_mod, with readable code: $n_readable"

if [ "$n_readable" -gt 0 ]; then
  echo "Saving the code of the $n_readable readable modules..."
  awk -F'\t' '$3 == 1 { print $1 }' "$OUT/modules.tsv" | while IFS= read -r m; do
    remote_raw "SELECT OBJECT_DEFINITION(OBJECT_ID(N'dbo.$m'))" "$DB" >"$OUT/modules/$m.sql" </dev/null
  done
fi

step "Comparing with the local icrp_data"
export LC_ALL=C   # sort, comm and join must agree on ordering
local_sql "$COLUMNS_SQL" icrp_data >"$OUT/.local-columns.tsv"
local_sql "$MODULES_SQL" icrp_data >"$OUT/.local-modules.tsv"
# One signature line per table: column name, type, size, nullability, identity, in order
signature() { awk -F'\t' '{ s[$1] = s[$1] " " $3 ":" $4 ":" $5 ":" $8 ":" $9 } END { for (t in s) print t "\t" s[t] }' "$1" | sort; }
signature "$OUT/columns.tsv" >"$OUT/.dev-sig"
signature "$OUT/.local-columns.tsv" >"$OUT/.local-sig"
{
  echo "Tables only in dev's icrp_dataload:"
  comm -23 <(cut -f1 "$OUT/.dev-sig") <(cut -f1 "$OUT/.local-sig") | sed 's/^/  /'
  echo
  echo "Tables only in icrp_data:"
  comm -13 <(cut -f1 "$OUT/.dev-sig") <(cut -f1 "$OUT/.local-sig") | sed 's/^/  /'
  echo
  echo "Tables in both, with different columns:"
  join -t "$(printf '\t')" "$OUT/.dev-sig" "$OUT/.local-sig" | awk -F'\t' '$2 != $3 { print "  " $1 }'
  echo
  echo "Procedures/views/functions only in dev's icrp_dataload:"
  comm -23 <(cut -f1 "$OUT/modules.tsv" | sort) <(cut -f1 "$OUT/.local-modules.tsv" | sort) | sed 's/^/  /'
  echo
  echo "Procedures/views/functions only in icrp_data:"
  comm -13 <(cut -f1 "$OUT/modules.tsv" | sort) <(cut -f1 "$OUT/.local-modules.tsv" | sort) | sed 's/^/  /'
} >"$OUT/compare.txt"
rm -f "$OUT"/.local-columns.tsv "$OUT"/.local-modules.tsv "$OUT"/.dev-sig "$OUT"/.local-sig
cat "$OUT/compare.txt"

cat <<EOF

Saved to scripts/local-db/import/dataload-schema/ (git-ignored). Nothing on dev was changed.
EOF
