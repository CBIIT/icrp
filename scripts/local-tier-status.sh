#!/usr/bin/env bash
# Is all of epic NCIATWP-11791 on an ICRP branch and tier? Read-only. Needs gh signed in, and the NIH VPN for part 3.
#
#   1. CODE in the tier's branch (origin/dev, origin/qa, ...): for each ticket, markers that only its code has
#      (files, tagged comments, the review fixes, the rebuilt Search and Project Details bundles and their versions).
#      Content, not commit IDs, so it works whatever way the PRs were merged and after the feature branches are deleted.
#   2. DEPLOYED: the tier's last GitHub deploys, and the same markers in the commit the tier runs now.
#   3. LIVE probes of the tier's site that answer this way only with our code AND our database changes in place
#      (e.g. Project Details fails if the tier's SQL Server lacks Project.IsActive or vwActiveProjects).
#
# Exit 0 when everything is there, 1 when something is missing, 2 on an error.
#
# Usage: scripts/local-tier-status.sh [dev|qa|stage|prod] [--code-only] [--ref REF] | tee /dev/tty | pbcopy
#   --code-only  only part 1        --ref REF  check REF in part 1 instead of the tier's branch (e.g. a commit)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
REPO=CBIIT/icrp
die() { printf 'ERROR: %s\n' "$*" >&2; exit 2; }

TIER=dev CODE_ONLY=0 REF=""
while [ $# -gt 0 ]; do
  case "$1" in
    dev|qa|stage|prod) TIER="$1" ;;
    --code-only) CODE_ONLY=1 ;;
    --ref) REF="${2:?--ref needs a branch or commit}"; shift ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) die "Unknown argument $1 (see --help)" ;;
  esac
  shift
done
case "$TIER" in
  dev) SITE=https://icrpartnership-dev.org; BRANCH=dev ;;
  qa) SITE=https://icrpartnership-test.org; BRANCH=qa ;;
  stage) SITE=https://icrpartnership-stage.org; BRANCH=stage ;;
  prod) SITE=https://icrpartnership.org; BRANCH=main ;;
esac

git fetch -q --prune origin 2>/dev/null || echo "WARN  git fetch failed; using the last fetched branches"
fails=0
PV_JS=modules/custom/db_project_view/src/assets/js/main.projectview.js
SEARCH_JS=modules/custom/db_search/assets/main.js
PROCS=database/MSSQL/Schema/ICRP_StoredProcedures.sql

has_file() { git cat-file -e "$1:$2" 2>/dev/null; }
has_text() { git grep -q -F -e "$2" "$1" -- database modules 2>/dev/null; }
# These read their whole input (no grep -q / awk exit): stopping early cuts the pipe, which pipefail counts as failure.
file_has() { git show "$1:$2" 2>/dev/null | grep -F -e "$3" >/dev/null; }
proc_has() {   # ref, procedure, text: the procedure's CREATE batch in ICRP_StoredProcedures.sql contains text
  git show "$1:$PROCS" 2>/dev/null |
    awk -v c="CREATE PROCEDURE [dbo].[$2]" 'index($0, c) { f = 1 } f { print } f && /^GO/ { f = 0 }' |
    grep -F -e "$3" >/dev/null
}
lib_version() { git show "$1:$2" 2>/dev/null | awk -v k="$3:" '$0 == k && !done { getline; sub(/^ *version: */, ""); print; done = 1 }'; }
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -1)" = "$2" ]; }

# ticket | title | checks (ref is $1): every check must pass for IN
check_ticket() {   # ref, ticket -> sets WHY to the first missing marker, returns 0 if all there
  local r="$1" t="$2"
  WHY=""
  case "$t" in
    11922) has_file "$r" database/MSSQL/Schema/Release/ICRP_Schema_Update_ProjectStatus.sql || WHY="status columns script"
           [ -n "$WHY" ] || has_file "$r" modules/custom/db_search_api/src/Controller/ProjectStatusController.php || WHY="status service" ;;
    11793) proc_has "$r" GetMapRegionsBySearchID vwActiveProjects || WHY="map procedures (GetMapRegionsBySearchID without vwActiveProjects)" ;;
    11796) has_text "$r" NCIATWP-11796 || WHY="its code"
           [ -n "$WHY" ] || has_text "$r" downloadPrivateExport || WHY="review fix: Manager-only export download" ;;
    11892) has_text "$r" NCIATWP-11892 || WHY="its code"
           [ -n "$WHY" ] || has_text "$r" MatchedFundingIDs || WHY="option A: matched Funding IDs"
           [ -n "$WHY" ] || file_has "$r" "$SEARCH_JS" "Funding ID of the sub-project shown in this row" || WHY="rebuilt Search bundle (tooltip)" ;;
    11797) has_text "$r" NCIATWP-11797 || WHY="its code"
           [ -n "$WHY" ] || has_text "$r" "inactivate the Project, so" || WHY="AC 5: inactivate the whole project"
           [ -n "$WHY" ] || has_text "$r" "showInactive: false" || WHY='"Show inactive sub-projects" unticked'
           [ -n "$WHY" ] || file_has "$r" "$PV_JS" "showInactive:!1" || WHY="rebuilt Project Details bundle" ;;
    *) has_text "$r" "NCIATWP-$t" || WHY="its code" ;;
  esac
  [ -z "$WHY" ]
}

TICKETS="11922|Add Active/Inactive status to projects and sub-projects
11792|Exclude Inactive Projects from the public Search page
11793|Exclude Inactive Projects from the Map page
11796|Manager: Search Active/Inactive Projects
11892|Manager: Search Projects by ProjectFundingIDs
11800|Manager: Inactivate parent/base Projects
11795|Manager: Reactivate inactive projects
11799|Manager: View Inactive Base/Parent Project Details
11797|Manager: Active Base/Parent Project Details management
11798|Manager: View sub-project status"

report_code() {   # ref, label, deployed(0/1)
  local r="$1" t title v
  while IFS='|' read -r t title; do
    if [ "$3" = 1 ] && [ "$t" = 11793 ]; then
      printf 'INFO  NCIATWP-%s  %-58s (database only: not carried by a deploy)\n' "$t" "$title"; continue
    fi
    if check_ticket "$r" "$t"; then printf 'IN    NCIATWP-%s  %s\n' "$t" "$title"
    else printf 'OUT   NCIATWP-%s  %-58s missing: %s\n' "$t" "$title" "$WHY"; fails=$((fails + 1)); fi
  done <<<"$TICKETS"
  v="$(lib_version "$r" modules/custom/db_search/db_search.libraries.yml default)"
  if version_ge "${v:-0}" 1.0.17; then echo "IN    Search page bundle, library version $v (needs 1.0.17 or later)"
  else echo "OUT   Search page bundle, library version ${v:-?} (needs 1.0.17 or later)"; fails=$((fails + 1)); fi
  v="$(lib_version "$r" modules/custom/db_project_view/db_project_view.libraries.yml project_view_resources)"
  if version_ge "${v:-0}" 1.0.5; then echo "IN    Project Details bundle, library version $v (needs 1.0.5 or later)"
  else echo "OUT   Project Details bundle, library version ${v:-?} (needs 1.0.5 or later)"; fails=$((fails + 1)); fi
}

# ---------------------------------------------------------------- 1. code in the branch
target="${REF:-origin/$BRANCH}"
git rev-parse --verify --quiet "$target^{commit}" >/dev/null || die "No such branch or commit: $target"
echo "==> 1. Code in $target ($(git log -1 --format='%h %cd %an' --date=format:'%Y-%m-%d %H:%M' "$target"))"
report_code "$target" "$target" 0
if [ -z "$REF" ] && [ "$BRANCH" != dev ] && git rev-parse --verify --quiet origin/dev >/dev/null; then
  if git merge-base --is-ancestor origin/dev "origin/$BRANCH"; then echo "INFO  origin/$BRANCH contains everything on origin/dev"
  else echo "INFO  origin/dev has $(git rev-list --count "origin/$BRANCH..origin/dev") commit(s) not in origin/$BRANCH (fine if they aren't ours)"; fi
fi
[ "$CODE_ONLY" = 1 ] && { echo; [ "$fails" = 0 ] && echo "ALL OF NCIATWP-11791 IS IN $target" || echo "SOMETHING IS MISSING FROM $target ($fails)"; [ "$fails" = 0 ]; exit; }

# ---------------------------------------------------------------- 2. deployed
login="$(gh api user -q .login 2>/dev/null || true)"
[ -n "$login" ] || die "gh isn't signed in (gh auth status)."
echo
echo "==> 2. Last deploys to the $TIER tier (newest first)"
deploys="$(gh api "repos/$REPO/deployments?environment=$TIER&per_page=6" \
  --jq '.[] | [.id, .created_at, .ref, .sha, .creator.login] | @tsv')" || die "Couldn't read GitHub deployments."
running=""
while IFS=$'\t' read -r id when ref sha who; do
  [ -n "$id" ] || continue
  state="$(gh api "repos/$REPO/deployments/$id/statuses?per_page=1" --jq '.[0].state // "none"' 2>/dev/null || echo '?')"
  printf '%s  %-22s %s  %-20s %s\n' "$when" "$ref" "${sha:0:9}" "$who" "$state"
  if [ -z "$running" ] && [ "$state" = success ]; then running="$sha|$ref|$when|$who"; fi
done <<<"$deploys"
if [ -z "$running" ]; then
  echo "OUT   no successful deploy to $TIER found in the last 6"; fails=$((fails + 1))
else
  IFS='|' read -r sha ref when who <<<"$running"
  echo
  echo "The $TIER tier runs: $ref ${sha:0:9} (deployed $when by $who)"
  git cat-file -e "$sha^{commit}" 2>/dev/null || git fetch -q origin "$sha" 2>/dev/null || true
  if git cat-file -e "$sha^{commit}" 2>/dev/null; then
    report_code "$sha" "deployed" 1
    if [ -z "$REF" ] && [ "$sha" != "$(git rev-parse "origin/$BRANCH")" ]; then
      if git merge-base --is-ancestor "origin/$BRANCH" "$sha"; then echo "INFO  the deployed commit contains all of origin/$BRANCH"
      else echo "NOTE  origin/$BRANCH has $(git rev-list --count "$sha..origin/$BRANCH") commit(s) the $TIER tier doesn't run yet: deploy $BRANCH to $TIER"; fi
    fi
  else
    echo "OUT   commit ${sha:0:9} isn't available locally, so its code can't be checked"; fails=$((fails + 1))
  fi
fi

# ---------------------------------------------------------------- 3. live probes
echo
echo "==> 3. Live $TIER site probes ($SITE; NIH VPN)"
fetch() {   # path -> sets CODE and BODY
  local out
  out="$(curl -s -m 60 -w '\n%{http_code}' "$SITE$1" 2>/dev/null || true)"
  CODE="$(tail -1 <<<"$out")"; BODY="$(sed '$d' <<<"$out")"
}
probe() {   # name, path, expected-codes regex, optional body regex
  fetch "$2"
  if [ -z "$CODE" ] || [ "$CODE" = 000 ]; then echo "FAIL  $1  (site unreachable: NIH VPN?)"; fails=$((fails + 1)); return 1; fi
  if [[ "$CODE" =~ ^($3)$ ]] && { [ -z "${4:-}" ] || grep -Eq "$4" <<<"$BODY"; }; then echo "PASS  $1  (HTTP $CODE)"; return 0; fi
  echo "FAIL  $1  (HTTP $CODE)"; fails=$((fails + 1)); return 1
}
probe "site answers"                                              / 200 || true
probe "11922: Manager status service exists (not 404)"            /api/database/project_status '401|403|405' || true
probe "11800: Manager inactivate preview exists (not 404)"        "/api/database/project_status/preview?project_ids=1" '401|403' || true
probe "11796: Manager-only export download exists (not 404)"      "/api/database/export/download/ICRP_Search_Results_Export_1_00000000000000000000000000000000.xlsx" '401|403' || true
pid=""
if probe "default search lists projects (database reachable)"   "/api/database/sort_paginate?search_id=0&page_size=1&page_number=1" 200 '"project_id"'; then
  pid="$(grep -oE '"project_id" *: *"?[0-9]+' <<<"$BODY" | head -1 | grep -oE '[0-9]+$' || true)"
fi
if [ -n "$pid" ]; then
  # ProjectViewController reads Project.IsActive and vwActiveProjects: a 500 here means the tier's database lacks 11922/11792
  probe "11799 + database: Project Details of project $pid has is_manager (needs Project.IsActive, vwActiveProjects)" \
    "/project/get/$pid" 200 '"is_manager"' ||
    echo "      A 500 here usually means the $TIER SQL Server doesn't have the epic's database changes yet."
fi
probe "11793: map data answers"                                   "/map/getLocations?searchId=0&type=regions&region=1" 200 '"counts"' || true

echo
if [ "$fails" -eq 0 ]; then echo "THE $(printf '%s' "$TIER" | tr '[:lower:]' '[:upper:]') TIER HAS ALL OF NCIATWP-11791"
else echo "SOMETHING IS MISSING ON $TIER: $fails OUT/FAIL line(s) above"; exit 1; fi
