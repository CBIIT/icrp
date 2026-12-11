#!/usr/bin/env bash
# Browser checks for NCIATWP-11799 / 11797 / 11798 (Project Details pages), headless, with evidence.
# Makes base project 343 inactive in the local database, runs scripts/local-db/browser/details.py in the local
# Playwright image (built by scripts/local-test-browser.sh) as local.manager, local.partner and a logged-out user,
# and always restores the test set (all Active) at the end.
# Evidence: scripts/local-db/import/evidence-details-<timestamp>/ (report.md, screenshots, api-log.jsonl, ...).
#
# Usage: scripts/local-test-details-browser.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
load_env
SITE=icrp-local-site
IMAGE=icrp-local/playwright:1.40.0
docker ps --format '{{.Names}}' | grep -qx "$SITE" || die "The site container isn't running (scripts/local-site-up.sh)."
docker image inspect "$IMAGE" >/dev/null 2>&1 || die "$IMAGE is missing; run scripts/local-test-browser.sh once to build it."
q() { dc exec -T mssql sqlq -d icrp_data -h -1 -W -b -Q "SET NOCOUNT ON; $1" </dev/null | tr -d '\r'; }

EVID="$DB_DIR/import/evidence-details-$(date +%Y%m%d-%H%M)"
mkdir -p "$EVID"
restore() {
  "$SCRIPT_DIR/local-db-apply-sql.sh" icrp_data "$DB_DIR/queries/11792-restore-test-set.sql" >/dev/null 2>&1 || true
  "$SCRIPT_DIR/local-db-status.sh" 340 343 347 >"$EVID/db-status-after.txt" 2>&1 || true
}
trap restore EXIT

step "Test data: base project 343 inactive (local database); sub-project 353 is changed through the page"
"$SCRIPT_DIR/local-db-apply-sql.sh" icrp_data "$DB_DIR/queries/11792-restore-test-set.sql" >/dev/null
q "EXEC dbo.SetProjectStatus @ProjectIDs = '343', @IsActive = 0, @ChangedBy = N'validation';" >/dev/null
SUB343="$(q "SELECT TOP 1 ProjectFundingID FROM ProjectFunding WHERE ProjectID = 343 ORDER BY ProjectFundingID" | grep -E '^[0-9]+$' | head -1)"
ACTIVE_SUB="$(q "SELECT TOP 1 ProjectFundingID FROM ProjectFunding WHERE ProjectID = 347 AND ProjectFundingID <> 353 ORDER BY ProjectFundingID" | grep -E '^[0-9]+$' | head -1)"
ACTIVE_CODE="$(q "SELECT AltAwardCode FROM ProjectFunding WHERE ProjectFundingID = $ACTIVE_SUB" | grep -v '^$' | head -1)"
echo "  sub-project of 343: $SUB343; other sub-project of 347: $ACTIVE_SUB ($ACTIVE_CODE)"
[ -n "$SUB343" ] && [ -n "$ACTIVE_SUB" ] && [ -n "$ACTIVE_CODE" ] || die "Couldn't find the test sub-projects."
"$SCRIPT_DIR/local-db-status.sh" 340 343 347 >"$EVID/db-status-before.txt"

step "Clearing Drupal's caches (serves the current bundles)"
docker exec --user icrp "$SITE" /var/www/html/vendor/bin/drush --uri=http://localhost cr 2>&1 | grep -v '^ \[notice\]' || true

uli() {
  docker exec --user icrp "$SITE" /var/www/html/vendor/bin/drush --uri=http://localhost uli --no-browser --name="$1" | tr -d '\r' | tail -1
}
MANAGER_URL="$(uli local.manager)"
PARTNER_URL="$(uli local.partner)"

step "Running the browser checks (a few minutes under emulation)"
set +e
docker run --rm --init --ipc=host --network "container:$SITE" \
  -v "$EVID:/evidence" -v "$DB_DIR/browser:/test:ro" \
  -e MANAGER_URL="$MANAGER_URL" -e PARTNER_URL="$PARTNER_URL" \
  -e SUB343="$SUB343" -e ACTIVE_SUB="$ACTIVE_SUB" -e ACTIVE_CODE="$ACTIVE_CODE" \
  "$IMAGE" python3 /test/details.py 2>&1 | tee "$EVID/run.log"
status=${PIPESTATUS[0]}
set -e

step "Evidence saved to scripts/local-db/import/$(basename "$EVID")/"
exit "$status"
