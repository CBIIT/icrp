#!/usr/bin/env bash
# What of epic NCIATWP-11791 is on the ICRP dev tier right now?
#   1. The last dev deploys (GitHub deployment records for environment "dev", with their result).
#   2. For the code the dev tier runs now: which of our tickets' branches it contains (IN / OUT).
#   3. Live probes of the dev site (needs the NIH VPN) that only answer this way when our code is deployed.
# Read-only. Exit 0 when every ticket is IN and every probe passes, 1 otherwise (local-deploy-dev.sh uses that).
#
# Usage: scripts/local-dev-tier-status.sh | tee /dev/tty | pbcopy
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
REPO=CBIIT/icrp
SITE=https://icrpartnership-dev.org
die() { printf 'ERROR: %s\n' "$*" >&2; exit 2; }

# ticket|branch that first contains it|title
TICKETS="11922|dev_11792|Add project status (columns, status procedures, Manager endpoints)
11792|dev_11792|Hide inactive projects from the public Search page
11796|dev_11796|Managers search for Active or Inactive projects
11892|dev_11892|Managers search by ProjectFundingID
11800|dev_11800|Managers inactivate projects from Search
11795|dev_11795|Managers re-activate projects from Search
11799|dev_11799|Inactive project's Project Details page
11797|dev_11797|Managers manage sub-project statuses on Project Details
11798|dev_11798|Sub-project page status and message; People Map guard"

login="$(gh api user -q .login 2>/dev/null || true)"
[ -n "$login" ] || die "gh isn't signed in (gh auth status)."
git fetch -q --prune origin 2>/dev/null || echo "WARN  git fetch failed; using the last fetched branches"

echo "==> Last dev-tier deploys (newest first)"
deploys="$(gh api "repos/$REPO/deployments?environment=dev&per_page=6" \
  --jq '.[] | [.id, .created_at, .ref, .sha, .creator.login] | @tsv')" || die "Couldn't read GitHub deployments."
running=""
while IFS=$'\t' read -r id when ref sha who; do
  [ -n "$id" ] || continue
  state="$(gh api "repos/$REPO/deployments/$id/statuses?per_page=1" --jq '.[0].state // "none"' 2>/dev/null || echo '?')"
  printf '%s  %-22s %s  %-20s %s\n' "$when" "$ref" "${sha:0:9}" "$who" "$state"
  if [ -z "$running" ] && [ "$state" = success ]; then running="$sha|$ref|$when|$who"; fi
done <<<"$deploys"
if [ -z "$running" ]; then
  first="$(head -1 <<<"$deploys")"
  running="$(cut -f4 <<<"$first")|$(cut -f3 <<<"$first")|$(cut -f2 <<<"$first")|$(cut -f5 <<<"$first")"
  echo "WARN  none of these shows 'success'; assuming the newest one is live"
fi
IFS='|' read -r sha ref when who <<<"$running"
echo
echo "==> The dev tier runs: $ref ${sha:0:9} (deployed $when by $who)"
git cat-file -e "$sha^{commit}" 2>/dev/null || git fetch -q origin "$sha" 2>/dev/null || die "Commit ${sha:0:9} isn't available locally."

fails=0
echo
echo "==> Our tickets in that code"
while IFS='|' read -r t b title; do
  tip="$(git rev-parse --verify --quiet "refs/remotes/origin/$b" || git rev-parse --verify --quiet "refs/heads/$b" || true)"
  if [ -n "$tip" ] && git merge-base --is-ancestor "$tip" "$sha"; then
    printf 'IN    NCIATWP-%s  %-10s %s\n' "$t" "$b" "$title"
  else
    printf 'OUT   NCIATWP-%s  %-10s %s\n' "$t" "$b" "$title"; fails=$((fails + 1))
  fi
done <<<"$TICKETS"
echo "      NCIATWP-11793  (no site code) Map: its 4 procedures are on dev's SQL Server since 2026-11-19"
if ! git merge-base --is-ancestor origin/dev "$sha"; then
  echo "NOTE  this code lacks $(git rev-list --count "$sha..origin/dev") commit(s) that are on the dev branch (e.g. the 4.3.0 release)"
fi

echo
echo "==> Live dev site probes (NIH VPN)"
probe() {  # name, path, expected-codes regex, optional body regex
  local body code
  body="$(curl -s -m 20 -w '\n%{http_code}' "$SITE$2" 2>/dev/null || true)"
  code="$(tail -1 <<<"$body")"; body="$(sed '$d' <<<"$body")"
  if [ -z "$code" ] || [ "$code" = 000 ]; then echo "FAIL  $1  (site unreachable: NIH VPN?)"; fails=$((fails + 1)); return; fi
  if [[ "$code" =~ ^($3)$ ]] && { [ -z "${4:-}" ] || grep -Eq "$4" <<<"$body"; }; then echo "PASS  $1  (HTTP $code)"
  else echo "FAIL  $1  (HTTP $code)"; fails=$((fails + 1)); fi
}
probe "anonymous project 347 opens (control)"                     /project/get/347 200 'CA165518'
probe "11922: Manager status endpoint exists (not 404)"           /api/database/project_status '401|403|405'
probe "11800: Manager inactivate preview endpoint exists (not 404)" "/api/database/project_status/preview?project_ids=347" '401|403'
probe "11799: Project Details data carries is_manager"            /project/get/347 200 '"is_manager"'

echo
if [ "$fails" -eq 0 ]; then echo "DEV TIER HAS ALL 10 TICKETS OF NCIATWP-11791"; else echo "DEV TIER IS MISSING SOMETHING: $fails OUT/FAIL line(s) above"; exit 1; fi
