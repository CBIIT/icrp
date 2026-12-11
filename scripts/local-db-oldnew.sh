#!/usr/bin/env bash
# NCIATWP-11792 parity follow-up, LOCAL only: run the committed (origin/dev) and new versions of the procedures whose
# parity steps differed, side by side on the same searches, and save each output (sorted, like local-db-parity.sh) to
# scripts/local-db/import/oldnew-*.txt for comparison. Also saves the unrounded relevance totals for the Cancer Type
# statistics. Creates *__dev / *__diag procedures from scripts/local-db/queries/oldnew-create.sql and drops them at the end.
#
# Run it BEFORE inactivating the test set (while every project is still Active), so both versions should agree.
# Usage: scripts/local-db-oldnew.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

require_docker
load_env
[ -n "$(dc ps --status running -q mssql 2>/dev/null)" ] || die "The local SQL Server isn't running. Start it with scripts/local-db-setup.sh."

OUT="$DB_DIR/import"
q() { dc exec -T mssql sqlq -d icrp_data -h -1 -W -b -Q "SET NOCOUNT ON; $1" </dev/null; }

cleanup() {
  q "DROP PROCEDURE IF EXISTS dbo.GetProjectsByInstitutions__dev, dbo.GetProjectCSOandCancerTypeExportsBySearchID__dev,
     dbo.GetProjectCancerTypeStatsBySearchID__dev, dbo.GetProjectCancerTypeStatsBySearchID__diag;" >/dev/null 2>&1 || true
}
trap cleanup EXIT

step "Creating the comparison procedures (local icrp_data)"
"$SCRIPT_DIR/local-db-apply-sql.sh" icrp_data "$DB_DIR/queries/oldnew-create.sql" </dev/null | grep -v '^==> '

new_search() {
  q "DECLARE @sid INT, @n INT; EXEC dbo.GetProjectsByCriteria ${1}, @searchCriteriaID = @sid OUTPUT, @ResultCount = @n OUTPUT; SELECT CONCAT('SID=', @sid);" |
    grep '^SID=' | cut -d= -f2
}

# save FILE SQL: run and save sorted output
save() {
  printf '  %s\n' "$(basename "$1")"
  q "$2" 2>&1 | LC_ALL=C sort >"$1" || die "Query failed; see $1"
}

step "Creating the two searches (same criteria as the parity run)"
S_YEAR="$(new_search "@yearList = '2015'")"
S_COUNTRY="$(new_search "@countryList = 'CA'")"
echo "  year 2015 = $S_YEAR, country CA = $S_COUNTRY"
[ -n "$S_YEAR" ] && [ -n "$S_COUNTRY" ] || die "Couldn't create the searches."

STATS_ARGS="@Year = @y, @Type = 'Count', @ResultCount = @c OUTPUT, @ResultAmount = @a OUTPUT; SELECT CONCAT('ResultCount=', @c, ' ResultAmount=', STR(@a, 25, 2));"
STATS_DECL="DECLARE @c INT, @a FLOAT, @y INT = (SELECT MAX(Year) FROM CurrencyRate);"

step "Running dev and new versions"
for v in dev new; do
  suffix=""; [ "$v" = dev ] && suffix="__dev"
  save "$OUT/oldnew-publicapi-$v.txt" "EXEC dbo.GetProjectsByInstitutions$suffix;"
  save "$OUT/oldnew-csocancer-$v.txt" "EXEC dbo.GetProjectCSOandCancerTypeExportsBySearchID$suffix @SearchID = $S_COUNTRY, @Type = 'Count';"
  save "$OUT/oldnew-cancertype-year-$v.txt" "$STATS_DECL EXEC dbo.GetProjectCancerTypeStatsBySearchID$suffix @SearchID = $S_YEAR, $STATS_ARGS"
done
save "$OUT/oldnew-cancertype-year-diag.txt" "$STATS_DECL EXEC dbo.GetProjectCancerTypeStatsBySearchID__diag @SearchID = $S_YEAR, $STATS_ARGS"

step "Exact comparison (ordering and last-digit rounding differences are expected; compare the files with a tolerance)"
for name in publicapi csocancer cancertype-year; do
  a="$OUT/oldnew-$name-dev.txt" b="$OUT/oldnew-$name-new.txt"
  if cmp -s "$a" "$b"; then r=IDENTICAL; else r=DIFFERENT; fi
  printf '  %-16s dev %6s lines, new %6s lines: %s\n' "$name" "$(wc -l <"$a" | tr -d ' ')" "$(wc -l <"$b" | tr -d ' ')" "$r"
done
step "Done. Outputs: scripts/local-db/import/oldnew-*.txt (comparison procedures dropped)"
