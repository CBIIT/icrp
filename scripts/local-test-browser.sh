#!/usr/bin/env bash
# Step 6 of the NCIATWP-11796 / 11892 / 11800 / 11795 local test, in a headless browser, with evidence.
# Runs scripts/local-db/browser/step6.py in the Playwright image, sharing the site container's network, as
# local.manager, local.partner and a logged-out user. Saves screenshots, the API calls, the dialog texts, the database
# status of the test projects before and after, and report.md to scripts/local-db/import/evidence-<timestamp>/.
# Always restores the test set to Active at the end.
#
# Usage: scripts/local-test-browser.sh      (first run downloads the Playwright image, about 2 GB)
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
SITE=icrp-local-site
BASE_IMAGE=mcr.microsoft.com/playwright/python:v1.40.0-jammy   # browsers only; the playwright package is added below
IMAGE=icrp-local/playwright:1.40.0
docker ps --format '{{.Names}}' | grep -qx "$SITE" || die "The site container isn't running (scripts/local-site-up.sh)."

# The base image has the browsers but not the Python package, so add it once (cached afterwards). This Mac's CA
# certificates are included because NIH inspects HTTPS, which pip would otherwise reject.
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  step "Building $IMAGE (one time: adds the playwright Python package)"
  B="$SCRIPT_DIR/local-site/build-playwright"     # git-excluded (scripts/local-site/)
  mkdir -p "$B"
  collect_ca_certs "$B/certs"
  {
    echo "FROM $BASE_IMAGE"
    echo "COPY certs/ /usr/local/share/local-ca/"
    echo "RUN cat /etc/ssl/certs/ca-certificates.crt /usr/local/share/local-ca/*.crt > /usr/local/share/local-ca/bundle.pem 2>/dev/null; pip install --no-cache-dir --cert /usr/local/share/local-ca/bundle.pem playwright==1.40.0 && python3 -c \"import playwright.sync_api; print('playwright ok')\""
  } >"$B/Dockerfile"
  docker build -t "$IMAGE" --progress plain "$B"
fi

EVID="$DB_DIR/import/evidence-$(date +%Y%m%d-%H%M)"
mkdir -p "$EVID"
restore() {
  "$SCRIPT_DIR/local-db-apply-sql.sh" icrp_data "$DB_DIR/queries/11792-restore-test-set.sql" >/dev/null 2>&1 || true
  "$SCRIPT_DIR/local-db-status.sh" 340 343 347 >"$EVID/db-status-after.txt" 2>&1 || true
}
trap restore EXIT

step "Database status of the test projects before the run"
"$SCRIPT_DIR/local-db-status.sh" 340 343 347 | tee "$EVID/db-status-before.txt"

step "Clearing Drupal's caches (Drupal serves aggregated JS, so a rebuilt bundle isn't used until then)"
docker exec --user icrp "$SITE" /var/www/html/vendor/bin/drush --uri=http://localhost cr 2>&1 | grep -v '^ \[notice\]' || true

step "One-time login links (for http://localhost inside the browser container)"
uli() {
  docker exec --user icrp "$SITE" /var/www/html/vendor/bin/drush --uri=http://localhost uli --no-browser --name="$1" | tr -d '\r' | tail -1
}
MANAGER_URL="$(uli local.manager)"
PARTNER_URL="$(uli local.partner)"
[ -n "$MANAGER_URL" ] && [ -n "$PARTNER_URL" ] || die "Couldn't create login links."
echo "  links created for local.manager and local.partner"

step "Running the browser checks (several minutes under emulation)"
set +e
docker run --rm --init --ipc=host --network "container:$SITE" \
  -v "$EVID:/evidence" -v "$DB_DIR/browser:/test:ro" \
  -e MANAGER_URL="$MANAGER_URL" -e PARTNER_URL="$PARTNER_URL" \
  "$IMAGE" python3 /test/step6.py 2>&1 | tee "$EVID/run.log"
status=${PIPESTATUS[0]}
set -e

step "Evidence saved to scripts/local-db/import/$(basename "$EVID")/ (report.md, screenshots, api-log.jsonl, dialogs.txt)"
exit "$status"
