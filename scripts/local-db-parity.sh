#!/usr/bin/env bash
# Parity snapshot for NCIATWP-11792: records what the search, results-list, summary, statistics, export, drill-down and
# public-API procedures return on the LOCAL icrp_data, so a snapshot taken before deploying the change can be compared
# with one taken after (with every project still Active, the two must be identical).
#
# Usage: scripts/local-db-parity.sh LABEL            write scripts/local-db/import/parity-LABEL.txt
#        scripts/local-db-parity.sh --compare A B    compare two snapshots (prints IDENTICAL or the differences)
#
# Each step's output is sorted, so ties in ORDER BY can't cause false differences; very large outputs are recorded as
# a line count and checksum. New searches are created with fixed criteria (their SearchIDs differ between runs and are
# left out). It runs dozens of procedures; under emulation expect several minutes.
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

if [ "${1:-}" = "--compare" ]; then
  [ $# -eq 3 ] || die "Usage: scripts/local-db-parity.sh --compare LABEL_A LABEL_B"
  a="$DB_DIR/import/parity-$2.txt" b="$DB_DIR/import/parity-$3.txt"
  [ -f "$a" ] && [ -f "$b" ] || die "Missing $a or $b"
  if diff -u "$a" "$b" >"$DB_DIR/import/parity-$2-vs-$3.diff"; then
    echo "IDENTICAL: $(grep -c '^## ' "$a") steps match."
    rm -f "$DB_DIR/import/parity-$2-vs-$3.diff"
  else
    # Exact text differs. Compare step by step: query-plan changes alter float summation order, so amounts can differ
    # in the last digits; parity-compare.py separates that noise from real differences.
    echo "Not byte-identical; per-step comparison (relative tolerance 1e-9 for decimals):"
    python3 -I "$DB_DIR/parity-compare.py" "$a" "$b"
    echo "Full diff: scripts/local-db/import/parity-$2-vs-$3.diff"
    exit 1
  fi
  exit 0
fi

[ $# -eq 1 ] || die "Usage: scripts/local-db-parity.sh LABEL"
require_docker
load_env
OUT="$DB_DIR/import/parity-$1.txt"
: >"$OUT"

q() { dc exec -T mssql sqlq -d icrp_data -h -1 -W -b -Q "SET NOCOUNT ON; $1"; }

# record TITLE SQL [hash]
record() {
  local out
  printf '.'
  out="$(q "$2" 2>&1)" || { printf '\nFAILED: %s\n%s\n' "$1" "$(printf '%s\n' "$out" | tail -5)" >&2; exit 1; }
  {
    echo "## $1"
    if [ "${3:-}" = hash ]; then
      printf '%s lines, sha256 %s\n' "$(printf '%s\n' "$out" | grep -c . || true)" \
        "$(printf '%s\n' "$out" | LC_ALL=C sort | shasum -a 256 | cut -c1-16)"
    else
      printf '%s\n' "$out" | grep -v '^SID=' | LC_ALL=C sort
    fi
  } >>"$OUT"
}

# new_search TITLE "PARAMS" -> prints the new SearchID; records the search's own output
new_search() {
  local params="${2:+$2, }" out
  printf '.' >&2
  out="$(q "DECLARE @sid INT, @n INT; EXEC dbo.GetProjectsByCriteria ${params}@searchCriteriaID = @sid OUTPUT, @ResultCount = @n OUTPUT; SELECT CONCAT('SID=', @sid); SELECT CONCAT('ResultCount=', @n);" 2>&1)" ||
    { printf '\nFAILED: search %s\n%s\n' "$1" "$(printf '%s\n' "$out" | tail -5)" >&2; exit 1; }
  { echo "## search: $1"; printf '%s\n' "$out" | grep -v '^SID=' | LC_ALL=C sort; } >>"$OUT"
  printf '%s\n' "$out" | grep '^SID=' | cut -d= -f2
}

step "Creating fixed searches"
S_ALL="$(new_search "no filters" "")"
S_YEAR="$(new_search "year 2015" "@yearList = '2015'")"
S_COUNTRY="$(new_search "country CA" "@countryList = 'CA'")"
S_CSO="$(new_search "CSO 1.1" "@CSOList = '1.1'")"
S_TERMS="$(new_search "terms breast (Any)" "@termSearchType = 'Any', @terms = 'breast'")"
S_AWARD="$(new_search "award code CA1537" "@awardCode = 'CA1537'")"
echo " searches: all=$S_ALL year=$S_YEAR country=$S_COUNTRY cso=$S_CSO terms=$S_TERMS award=$S_AWARD"

STATS="GetProjectAwardStatsBySearchID GetProjectAwardStatsBySearchIDBase
GetProjectCancerTypeStatsBySearchID GetProjectCancerTypeStatsBySearchIDBase
GetProjectCountryStatsBySearchID GetProjectCountryStatsBySearchIDBase
GetProjectTypeStatsBySearchID GetProjectTypeStatsBySearchIDBase
GetProjectCSOStatsBySearchID GetProjectCSOStatsBySearchIDBase
GetProjectChildhoodCancerStatsBySearchID GetProjectChildhoodCancerStatsBySearchIDBase
GetProjectFundingOrgStatsBySearchID GetProjectFundingOrgStatsBySearchIDBase
GetProjectInstitutionStatsBySearchID GetProjectInstitutionStatsBySearchIDBase"

step "Results list, summary and statistics"
for pair in "all:0" "year:$S_YEAR" "country:$S_COUNTRY" "cso:$S_CSO" "terms:$S_TERMS" "award:$S_AWARD"; do
  label=${pair%%:*} sid=${pair#*:}
  record "list $label" "DECLARE @n INT; EXEC dbo.GetProjectsBySearchID @PageSize = 50, @PageNumber = 1, @SortCol = 'title', @SortDirection = 'ASC', @SearchID = $sid, @ResultCount = @n OUTPUT; SELECT CONCAT('ResultCount=', @n);"
  record "summary $label" "EXEC dbo.GetProjectSearchSummaryBySearchID @SearchID = $sid;"
  for p in $STATS; do
    for type in Count Amount; do
      # amounts for the unfiltered and year searches only, to keep the run short
      if [ "$type" = Amount ] && [ "$label" != all ] && [ "$label" != year ]; then continue; fi
      record "$p $label $type" "DECLARE @c INT, @a FLOAT, @y INT = (SELECT MAX(Year) FROM CurrencyRate); EXEC dbo.$p @SearchID = $sid, @Year = @y, @Type = '$type', @ResultCount = @c OUTPUT, @ResultAmount = @a OUTPUT; SELECT CONCAT('ResultCount=', @c, ' ResultAmount=', STR(@a, 25, 2));"
    done
  done
done

step "Exports"
for pair in "award:$S_AWARD" "country:$S_COUNTRY"; do
  label=${pair%%:*} sid=${pair#*:}
  mode=""; [ "$label" = country ] && mode=hash
  record "export $label" "EXEC dbo.GetProjectExportsBySearchID @SearchID = $sid, @IncludeAbstract = 0;" $mode
  record "export single $label" "EXEC dbo.GetProjectExportsSingleBySearchID @SearchID = $sid, @IncludeAbstract = 0;" $mode
  record "export CSO/cancer type $label" "EXEC dbo.GetProjectCSOandCancerTypeExportsBySearchID @SearchID = $sid, @Type = 'Count';" $mode
  record "export CSOs $label" "EXEC dbo.GetProjectCSOsBySearchID @SearchID = $sid;" $mode
  record "export cancer types $label" "EXEC dbo.GetProjectCancerTypesBySearchID @SearchID = $sid;" $mode
  record "export collaborators $label" "EXEC dbo.GetProjectCollaboratorsBysearchID @SearchID = $sid;" $mode
done

step "Map drill-down and public API"
record "drill-down award+US" "DECLARE @sid INT, @n INT; EXEC dbo.AddNewSearchBySearchID @SearchID = $S_AWARD, @Country = 'US', @searchCriteriaID = @sid OUTPUT, @ResultCount = @n OUTPUT; SELECT CONCAT('ResultCount=', @n);"
record "drill-down all+CA" "DECLARE @sid INT, @n INT; EXEC dbo.AddNewSearchBySearchID @SearchID = 0, @Country = 'CA', @searchCriteriaID = @sid OUTPUT, @ResultCount = @n OUTPUT; SELECT CONCAT('ResultCount=', @n);"
record "public API GetProjectsByInstitutions" "EXEC dbo.GetProjectsByInstitutions;" hash

if code="$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:${ICRP_SITE_PORT:-8000}/api/counts/projects")" && [ "$code" = 200 ]; then
  { echo "## home page counts"; curl -s "http://localhost:${ICRP_SITE_PORT:-8000}/api/counts/projects"; echo;
    curl -s "http://localhost:${ICRP_SITE_PORT:-8000}/api/counts/rounded-projects"; echo; } >>"$OUT"
else
  echo "(site not running: home page counts skipped)"
fi

echo
echo "Saved $(grep -c '^## ' "$OUT") steps to scripts/local-db/import/parity-$1.txt"
