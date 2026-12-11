#!/usr/bin/env bash
# Map parity snapshot for NCIATWP-11793, LOCAL only. Runs the four Map procedures for fixed searches and saves sorted
# output to scripts/local-db/import/parity-map-LABEL.txt, so a "before" and "after" can be compared.
#
# Usage: scripts/local-db-parity-map.sh LABEL                e.g. before, after
#        scripts/local-db-parity-map.sh --compare A B        (step-by-step, decimals within a tolerance)
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

if [ "${1:-}" = "--compare" ]; then
  [ $# -eq 3 ] || die "Usage: scripts/local-db-parity-map.sh --compare LABEL_A LABEL_B"
  a="$DB_DIR/import/parity-map-$2.txt" b="$DB_DIR/import/parity-map-$3.txt"
  [ -f "$a" ] && [ -f "$b" ] || die "Missing $a or $b"
  if cmp -s "$a" "$b"; then echo "IDENTICAL: $(grep -c '^## ' "$a") steps match."; exit 0; fi
  echo "Not byte-identical; per-step comparison:"
  python3 -I "$DB_DIR/parity-compare.py" "$a" "$b"
  exit 1
fi

[ $# -eq 1 ] || die "Usage: scripts/local-db-parity-map.sh LABEL"
require_docker
load_env
OUT="$DB_DIR/import/parity-map-$1.txt"
: >"$OUT"
q() { dc exec -T mssql sqlq -d icrp_data -h -1 -W -b -Q "SET NOCOUNT ON; $1" </dev/null; }

# record TITLE SQL
record() {
  local out
  printf '.'
  out="$(q "$2" 2>&1)" || { printf '\nFAILED: %s\n%s\n' "$1" "$(printf '%s\n' "$out" | tail -5)" >&2; exit 1; }
  { echo "## $1"; printf '%s\n' "$out" | LC_ALL=C sort; } >>"$OUT"
}

new_search() {
  q "DECLARE @sid INT, @n INT; EXEC dbo.GetProjectsByCriteria $1, @searchCriteriaID = @sid OUTPUT, @ResultCount = @n OUTPUT; SELECT CONCAT('SID=', @sid);" |
    grep '^SID=' | cut -d= -f2
}

AGG="SELECT CONCAT('Aggregated projects=', @p, ' PIs=', @pi, ' collaborators=', @c);"
DECL="DECLARE @p INT, @pi INT, @c INT;"
OUTS="@AggregatedProjectCount = @p OUTPUT, @AggregatedPICount = @pi OUTPUT, @AggregatedCollabCount = @c OUTPUT"

step "Creating fixed searches"
S_YEAR="$(new_search "@yearList = '2015'")"
S_COUNTRY="$(new_search "@countryList = 'CA'")"
S_CSO="$(new_search "@CSOList = '1.1'")"
S_TERMS="$(new_search "@termSearchType = 'Any', @terms = 'breast'")"
S_AWARD="$(new_search "@awardCode = 'CA1537'")"
echo " searches: all=0 year=$S_YEAR country=$S_COUNTRY cso=$S_CSO terms=$S_TERMS award=$S_AWARD"
REGIONS="$(q "SELECT RegionID FROM lu_Region ORDER BY RegionID" | tr -d '\r' | grep -E '^[0-9]+$' | tr '\n' ' ')"
US_REGION="$(q "SELECT RegionID FROM Country WHERE Abbreviation = 'US'" | tr -d '\r' | grep -E '^[0-9]+$')"
CA_REGION="$(q "SELECT RegionID FROM Country WHERE Abbreviation = 'CA'" | tr -d '\r' | grep -E '^[0-9]+$')"
echo " regions: $REGIONS (US in $US_REGION, CA in $CA_REGION)"

step "Map procedures"
for pair in "all:0" "year:$S_YEAR" "country:$S_COUNTRY" "cso:$S_CSO" "terms:$S_TERMS" "award:$S_AWARD"; do
  label=${pair%%:*} sid=${pair#*:}
  record "regions $label" "$DECL EXEC dbo.GetMapRegionsBySearchID @SearchID = $sid, $OUTS; $AGG"
  for r in $REGIONS; do
    record "countries $label region $r" "$DECL EXEC dbo.GetMapCountriesBySearchID @SearchID = $sid, @RegionID = $r, $OUTS; $AGG"
  done
  record "cities $label US" "$DECL EXEC dbo.GetMapCitiesBySearchID @SearchID = $sid, @RegionID = $US_REGION, @Country = 'US', $OUTS; $AGG"
  record "cities $label CA" "$DECL EXEC dbo.GetMapCitiesBySearchID @SearchID = $sid, @RegionID = $CA_REGION, @Country = 'CA', $OUTS; $AGG"
  record "institutions $label US" "$DECL EXEC dbo.GetMapInstitutionsBySearchID @SearchID = $sid, @RegionID = $US_REGION, @Country = 'US', $OUTS; $AGG"
  record "institutions $label CA" "$DECL EXEC dbo.GetMapInstitutionsBySearchID @SearchID = $sid, @RegionID = $CA_REGION, @Country = 'CA', $OUTS; $AGG"
done
echo
echo "Saved $(grep -c '^## ' "$OUT") steps to scripts/local-db/import/parity-map-$1.txt"
