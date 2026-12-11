#!/usr/bin/env bash
# NCIATWP-11799 / 11797 / 11798: what an anonymous user can reach on the Project Details pages, LOCAL only.
# Inactivates base project 343 (CA186752) and sub-project 353 (1F30CA165518-01A1 of project 347) in the local database,
# calls the pages and data endpoints without logging in, and checks that no inactive data comes back. Always
# restores the test set (all Active) at the end. Prints PASS/FAIL per check.
#
# Usage: scripts/local-test-details-access.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
load_env
URL="http://localhost:${ICRP_SITE_PORT:-8000}"
q() { dc exec -T mssql sqlq -d icrp_data -h -1 -W -b -Q "SET NOCOUNT ON; $1" </dev/null | tr -d '\r'; }

restore() {
  "$SCRIPT_DIR/local-db-apply-sql.sh" icrp_data "$DB_DIR/queries/11792-restore-test-set.sql" >/dev/null 2>&1 || true
}
trap restore EXIT

# Without this, a stopped site made the first curl fail and set -e ended the script with no message.
code="$(curl -s -o /dev/null -w '%{http_code}' "$URL/" || true)"
case "$code" in 2*|3*) ;; *) die "The local site at $URL isn't answering (HTTP '$code'). Start it: scripts/local-site-up.sh" ;; esac

step "Inactivating base project 343 and sub-project 353 (local database)"
q "EXEC dbo.SetProjectStatus @ProjectIDs = '343', @IsActive = 0, @ChangedBy = N'validation';" >/dev/null
q "EXEC dbo.SetProjectFundingStatus @ProjectFundingIDs = '353', @IsActive = 0, @ChangedBy = N'validation';" >/dev/null
SUB343="$(q "SELECT TOP 1 ProjectFundingID FROM ProjectFunding WHERE ProjectID = 343 ORDER BY ProjectFundingID" | grep -E '^[0-9]+$' | head -1)"
ACTIVE_SUB="$(q "SELECT TOP 1 ProjectFundingID FROM ProjectFunding WHERE ProjectID = 347 AND IsActive = 1 ORDER BY ProjectFundingID" | grep -E '^[0-9]+$' | head -1)"
ACTIVE_CODE="$(q "SELECT AltAwardCode FROM ProjectFunding WHERE ProjectFundingID = $ACTIVE_SUB" | grep -v '^$' | head -1)"
echo "  a sub-project of 343: $SUB343; an active sub-project of 347: $ACTIVE_SUB ($ACTIVE_CODE)"
[ -n "$SUB343" ] && [ -n "$ACTIVE_SUB" ] || die "Couldn't find the test sub-projects."

pass=0; fail=0
result() { if [ "$2" = ok ]; then pass=$((pass + 1)); printf 'PASS  %s\n' "$1"; else fail=$((fail + 1)); printf 'FAIL  %s  (%s)\n' "$1" "$3"; fi; }
get() { curl -s "$URL$1" || echo "(curl failed: exit $?)"; }
has() { printf '%s' "$1" | grep -Eq "$2"; }
hasF() { printf '%s' "$1" | grep -Fq -- "$2"; }   # fixed text, for award codes

step "Project Details data (/project/get)"
b="$(get /project/get/343)"
if has "$b" '"project_inactive": ?true' && ! has "$b" 'CA186752'; then result "inactive project 343: only {project_inactive: true}, no data" ok
else result "inactive project 343: only {project_inactive: true}, no data" bad "${b:0:150}"; fi
b="$(get /project/get/347)"
if has "$b" 'CA165518' && ! hasF "$b" '1F30CA165518-01A1' && hasF "$b" "$ACTIVE_CODE"; then result "project 347: active sub-projects listed, inactive 353 left out" ok
else result "project 347: active sub-projects listed, inactive 353 left out" bad "353 present or data missing"; fi
if ! has "$b" '"is_active"|"project_status"|status_updated' && has "$b" '"is_manager": ?false'; then result "project 347: no status data for anonymous users" ok
else result "project 347: no status data for anonymous users" bad "status fields present"; fi
b="$(get /project/get/340)"
if has "$b" 'CA153784' && ! has "$b" 'project_inactive'; then result "active project 340: full data (control)" ok
else result "active project 340: full data (control)" bad "${b:0:150}"; fi

step "Project Funding Details pages (/project/funding-details)"
b="$(get /project/funding-details/353)"
if has "$b" 'This project is no longer active' && ! has "$b" '1F30CA165518-01A1'; then result "inactive sub-project 353: message only" ok
else result "inactive sub-project 353: message only" bad "page content leaked"; fi
b="$(get /project/funding-details/$SUB343)"
if has "$b" 'This project is no longer active'; then result "sub-project $SUB343 of inactive project 343: message only" ok
else result "sub-project $SUB343 of inactive project 343: message only" bad "page content leaked"; fi
b="$(get /project/funding-details/$ACTIVE_SUB)"
if hasF "$b" "$ACTIVE_CODE" && ! hasF "$b" 'id="funding-status"'; then result "active sub-project $ACTIVE_SUB: page shown, no status" ok
else result "active sub-project $ACTIVE_SUB: page shown, no status" bad "missing content or status shown"; fi

# A data upload can add a new sub-project (active by default) to an inactive project; simulate that
q "UPDATE ProjectFunding SET IsActive = 1 WHERE ProjectFundingID = $SUB343;" >/dev/null
b="$(get /project/funding-details/$SUB343)"
if has "$b" 'This project is no longer active'; then result "active sub-project $SUB343 under inactive project 343 (as after an upload): message only" ok
else result "active sub-project $SUB343 under inactive project 343 (as after an upload): message only" bad "page content leaked"; fi
b="$(get /project/get/343)"
if has "$b" '"project_inactive": ?true'; then result "project 343 with that active sub-project: still hidden" ok
else result "project 343 with that active sub-project: still hidden" bad "${b:0:150}"; fi

step "Other pages that show a project or sub-project"
b="$(get /map/people/353)"
if has "$b" 'This project is no longer active'; then result "People Map of inactive sub-project 353: message only" ok
else result "People Map of inactive sub-project 353: message only" bad "map rendered"; fi
code="$(curl -s -o /tmp/viewproject.html -w '%{http_code}' "$URL/ViewProject/343" || true)"
if ! grep -q 'CA186752' /tmp/viewproject.html; then result "legacy /ViewProject/343: no project data (HTTP $code)" ok
else result "legacy /ViewProject/343: no project data" bad "HTTP $code, data present"; fi

step "Information only (not part of these tickets)"
b="$(get /review/project/get/343)"
if has "$b" 'CA186752'; then
  echo "INFO  /review/project/get/343 (data-review endpoint, reads icrp_dataload) returns the project to anonymous users."
  echo "      Its HTML page requires login but this JSON route doesn't (_permission 'access content' only)."
else
  echo "INFO  /review/project/get/343 doesn't return the project."
fi

echo
if [ $fail -eq 0 ]; then echo "ALL $pass DETAILS ACCESS CHECKS PASSED"; else echo "$fail OF $((pass + fail)) DETAILS ACCESS CHECKS FAILED"; exit 1; fi
