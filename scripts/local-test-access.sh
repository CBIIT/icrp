#!/usr/bin/env bash
# NCIATWP-11796 / 11800 / 11795: what an anonymous user can and can't reach, LOCAL only.
# Creates a Manager's Inactive search (and an ordinary Active one) directly in the local database, then calls the
# site's endpoints without logging in. Every endpoint that takes the Inactive search ID must answer 403; the Active
# search and new searches must keep working, and the request parameters project_status / project_funding_ids must be
# ignored for anonymous users. Prints PASS/FAIL per check.
#
# Usage: scripts/local-test-access.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
load_env
URL="http://localhost:${ICRP_SITE_PORT:-8000}"
q() { dc exec -T mssql sqlq -d icrp_data -h -1 -W -b -Q "SET NOCOUNT ON; $1" </dev/null; }
newsid() {
  q "DECLARE @sid INT, @n INT; EXEC dbo.GetProjectsByCriteria @PageSize = 1, $1, @searchCriteriaID = @sid OUTPUT, @ResultCount = @n OUTPUT; SELECT CONCAT('SID=', @sid);" |
    grep '^SID=' | cut -d= -f2 | tr -d '\r'
}

step "Creating a Manager's Inactive search and an ordinary Active search (local database)"
SID_I="$(newsid "@ProjectStatus = 'Inactive'")"
SID_A="$(newsid "@awardCode = 'CA1655'")"
echo "  Inactive search = $SID_I, Active search = $SID_A"
[ -n "$SID_I" ] && [ -n "$SID_A" ] || die "Couldn't create the searches."

pass=0; fail=0
check() {  # check LABEL EXPECTED_CODE METHOD PATH
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' -X "$3" "$URL$4")"
  if [ "$code" = "$2" ]; then pass=$((pass + 1)); printf 'PASS  %-62s %s\n' "$1" "$code"
  else fail=$((fail + 1)); printf 'FAIL  %-62s got %s, expected %s\n' "$1" "$code" "$2"; fi
}
check_json() {  # check_json LABEL PATH GREP_PATTERN
  local body
  body="$(curl -s "$URL$2")"
  if printf '%s' "$body" | grep -Eq "$3"; then pass=$((pass + 1)); printf 'PASS  %-62s\n' "$1"
  else fail=$((fail + 1)); printf 'FAIL  %-62s (pattern %s not found)\n' "$1" "$3"; fi
}

step "Anonymous user and the Manager's Inactive search ($SID_I): all must be 403"
check "search API: sort_paginate"               403 GET "/api/database/sort_paginate?search_id=$SID_I&page_size=5&page_number=1&sort_column=project_title&sort_direction=asc"
check "search API: analytics"                   403 GET "/api/database/analytics?search_id=$SID_I&type=project_counts_by_country&year=2024"
check "search API: search_summary"              403 GET "/api/database/search_summary?search_id=$SID_I"
check "search API: search_parameters"           403 GET "/api/database/search_parameters?search_id=$SID_I"
check "search API: search_results_view"         403 GET "/api/database/search_results_view?search_id=$SID_I&search_view=institutions"
check "export: search results"                  403 GET "/api/database/export/search_results?search_id=$SID_I"
check "map: getLocations"                       403 GET "/map/getLocations?searchId=$SID_I&type=regions"
check "map: getSearchParameters"                403 GET "/map/getSearchParameters?searchId=$SID_I"
check "map: getNewSearchId"                     403 GET "/map/getNewSearchId?searchId=$SID_I&country=US"

step "Anonymous user and the Manager-only endpoints: must be 403"
check "status preview (NCIATWP-11800)"          403 GET  "/api/database/project_status/preview?project_ids=340"
check "status change"                           403 POST "/api/database/project_status"

step "Positive controls: ordinary searches keep working for everyone"
check "Active saved search ($SID_A): sort_paginate"  200 GET "/api/database/sort_paginate?search_id=$SID_A&page_size=5&page_number=1&sort_column=project_title&sort_direction=asc"
check "Active saved search ($SID_A): search_summary" 200 GET "/api/database/search_summary?search_id=$SID_A"
check "default search: analytics"               200 GET "/api/database/analytics?search_id=0&type=project_counts_by_country&year=2024"

check_absent() {  # check_absent LABEL PATH GREP_PATTERN
  local body
  body="$(curl -s "$URL$2")"
  if printf '%s' "$body" | grep -Eq "$3"; then fail=$((fail + 1)); printf 'FAIL  %-62s (pattern %s found)\n' "$1" "$3"
  else pass=$((pass + 1)); printf 'PASS  %-62s\n' "$1"; fi
}

step "NCIATWP-11892: the Funding ID column's data is sent to Managers only"
check_absent "search results carry no project_funding_id value"  "/api/database/search?page_size=5" '"project_funding_id": ?"?[0-9]'

step "Request parameters are ignored for anonymous users (expect the default Active search, ID 0)"
check_json "project_status=inactive is ignored"       "/api/database/search?project_status=inactive&page_size=5" '"search_id": ?0[^0-9]'
check_json "project_funding_ids=343 is ignored"       "/api/database/search?project_funding_ids=343&page_size=5" '"search_id": ?0[^0-9]'

echo
if [ $fail -eq 0 ]; then echo "ALL $pass ACCESS CHECKS PASSED"; else echo "$fail OF $((pass + fail)) ACCESS CHECKS FAILED"; exit 1; fi
