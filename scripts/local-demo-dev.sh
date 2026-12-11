#!/usr/bin/env bash
# Demo of epic NCIATWP-11791 on the ICRP dev tier: a headless browser walks through every ticket as an ICRP Manager,
# an ICRP Partner and a logged-out visitor, takes screenshots, and builds a PDF organized by ticket and acceptance
# criterion (table of contents with links, PDF bookmarks, a screenshot for each step).
#
# It changes dev data for a few minutes, through the Manager's own screens, and puts it back:
#   base project 343 (CA186752): inactivated from Search, re-activated from Search;
#   funding record 353 of project 347 (CA165518): unchecked on Project Details, re-checked.
# It first checks they're all Active and stops without changing anything if not. A safety net re-activates them
# through the status API if a step fails midway.
#
# Before anything else it runs scripts/local-dev-tier-status.sh and stops if dev is missing any of the 10 tickets.
#
# Logins: one-time links from drush on the dev server (via the bastion; settings in scripts/local-db/remote.env).
# It lists the dev accounts with the manager role as a numbered menu, then those with the partner role; you type a
# number for each (Enter keeps the last-used account, remembered in scripts/local-db/demo/demo.env). Accounts with
# both roles are marked: they can't show what a non-manager sees. No passwords are used.
#
# Output: scripts/local-db/import/demo-<time>/ (screenshots, steps.json, run.log), and the report as a PDF and as a
#         self-contained HTML page with Copy buttons, both copied to
#         ~/Documents/AT/icrp-demo/ICRP-11791-dev-demo-<time>.pdf and .html
# Acceptance criteria per ticket, and which steps show each: scripts/local-db/demo/acs.json
#
# Usage:
#   scripts/local-demo-dev.sh                                  status check, pick the accounts from menus, run
#   scripts/local-demo-dev.sh --manager NAME --partner NAME    same, without the menus
#   scripts/local-demo-dev.sh --list-users                     only list dev accounts with the manager / partner role
#   scripts/local-demo-dev.sh --pdf-only DIR                   rebuild the PDF and HTML from an earlier run's folder
#   --skip-status                                              don't run the dev-tier status check first
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
# shellcheck source=local-db/remote.sh
. "$DB_DIR/remote.sh"

SITE=https://icrpartnership-dev.org
DEV_HOST="${DEMO_DEV_HOST:-icrp-dev}"          # SSH name of the dev server, defined on the bastion
BASE_IMAGE=icrp-local/playwright:1.40.0
IMAGE=icrp-local/demo:1.40.0
DEMO_DIR="$DB_DIR/demo"
DEMO_ENV="$DEMO_DIR/demo.env"
OUT_DIR="$HOME/Documents/AT/icrp-demo"
DRUSH="sudo docker exec --user icrp --workdir /var/www/html icrp /var/www/html/vendor/bin/drush --uri=$SITE"

MANAGER="" PARTNER="" LIST=0 PDF_ONLY="" SKIP_STATUS=0
DEMO_MANAGER="" DEMO_PARTNER=""
[ -f "$DEMO_ENV" ] && . "$DEMO_ENV"      # last-used accounts, the menus' defaults
while [ $# -gt 0 ]; do
  case "$1" in
    --list-users) LIST=1 ;;
    --skip-status) SKIP_STATUS=1 ;;
    --manager) MANAGER="${2:?--manager needs a name}"; shift ;;
    --partner) PARTNER="${2:?--partner needs a name}"; shift ;;
    --pdf-only) PDF_ONLY="${2:?--pdf-only needs a folder}"; shift ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    *) die "Unknown option $1 (see --help)" ;;
  esac
  shift
done

# shellcheck source=local-db/dev-accounts.sh
. "$DB_DIR/dev-accounts.sh"      # on_dev, uli, dev_accounts, has_role, pick_account (shared with local-dev-login.sh)

build_image() {
  docker image inspect "$IMAGE" >/dev/null 2>&1 && return
  docker image inspect "$BASE_IMAGE" >/dev/null 2>&1 ||
    die "$BASE_IMAGE is missing. Build it once with scripts/local-test-browser.sh (it builds the image first)."
  step "Building $IMAGE (adds reportlab for the PDF; once)"
  local b; b="$(mktemp -d)"
  printf 'FROM %s\nRUN pip install --no-cache-dir --cert /usr/local/share/local-ca/bundle.pem reportlab==4.2.5 && python3 -c "import reportlab; print(\\"reportlab\\", reportlab.Version)"\n' \
    "$BASE_IMAGE" >"$b/Dockerfile"
  docker build -t "$IMAGE" --progress plain "$b"
  rm -rf "$b"
}

build_pdf() {  # evidence dir -> PDF and HTML report in OUT_DIR
  local evid="$1" name base v=2
  base="ICRP-11791-dev-demo-$(basename "$evid" | sed 's/^demo-//')"
  name="$base"
  # never overwrite an earlier report of the same run: rebuilding gives -v2, -v3, ...
  while [ -e "$OUT_DIR/$name.pdf" ] || [ -e "$OUT_DIR/$name.html" ]; do name="$base-v$v"; v=$((v + 1)); done
  step "Building the PDF and the HTML report"
  python3 -I "$DEMO_DIR/ui_steps.py" >"$DEMO_DIR/ui_steps.json"   # the "Do this" instructions for every step
  docker run --rm -v "$evid:/evidence" -v "$DEMO_DIR:/demo:ro" -v "$DB_DIR/import/jira:/jira:ro" "$IMAGE" \
    sh -c "python3 /demo/build_pdf.py /evidence /demo/acs.json '/evidence/$name.pdf' /jira &&
           python3 /demo/build_html.py /evidence /demo/acs.json '/evidence/$name.html' /jira"
  mkdir -p "$OUT_DIR"
  cp "$evid/$name.pdf" "$evid/$name.html" "$OUT_DIR/"
  echo
  echo "PDF:  $OUT_DIR/$name.pdf"
  echo "HTML: $OUT_DIR/$name.html   (same report, with Copy buttons)"
  echo "Open the PDF:  open \"$OUT_DIR/$name.pdf\""
  echo "Open the HTML: open \"$OUT_DIR/$name.html\""
}

require_docker
mkdir -p "$DB_DIR/import/jira"
build_image

if [ -n "$PDF_ONLY" ]; then
  [ -f "$PDF_ONLY/steps.json" ] || die "No steps.json in $PDF_ONLY"
  build_pdf "$(cd "$PDF_ONLY" && pwd)"
  exit 0
fi

if [ "$SKIP_STATUS" = 0 ] && [ "$LIST" = 0 ]; then
  step "Checking that the dev tier runs all 10 tickets (scripts/local-dev-tier-status.sh)"
  if ! "$SCRIPT_DIR/local-dev-tier-status.sh"; then
    echo
    echo "The dev tier isn't running everything the demo shows. Deploy first: scripts/local-deploy-dev.sh"
    printf 'Run the demo anyway? Type yes: '
    read -r answer
    [ "$answer" = yes ] || die "Not run."
  fi
fi

step "Checking the dev site"
code="$(curl -s -m 20 -o /dev/null -w '%{http_code}' "$SITE/" || true)"
[ "$code" = 200 ] || die "The dev site answered HTTP '${code:-none}'. Are you on the NIH VPN?"
echo "Dev site: HTTP 200"
LABEL="Run $(date '+%Y-%m-%d %H:%M')"
if command -v gh >/dev/null 2>&1; then
  dep="$(gh api "repos/CBIIT/icrp/deployments?environment=dev&per_page=1" --jq '.[0] | "\(.ref) \(.sha[0:9]) (deployed \(.created_at[0:10]) by \(.creator.login))"' 2>/dev/null || true)"
  if [ -n "$dep" ]; then LABEL="Dev tier code: $dep"; echo "$LABEL"; fi
fi

load_remote_env
open_bastion

ACCOUNTS="$(dev_accounts)"
[ -n "$ACCOUNTS" ] || die "Couldn't list the dev accounts (drush on $DEV_HOST)."

if [ "$LIST" = 1 ]; then
  step "Active dev accounts with the manager or partner role"
  printf '%s\n' "$ACCOUNTS"
  exit 0
fi

if [ -z "$MANAGER" ]; then pick_account manager "Manager" "$DEMO_MANAGER"; MANAGER="$PICKED"; fi
if [ -z "$PARTNER" ]; then pick_account partner "Partner" "$DEMO_PARTNER"; PARTNER="$PICKED"; fi
valid_name "$MANAGER" && valid_name "$PARTNER" || die "Account names may contain letters, digits, spaces and . _ @ - only."
has_role manager "$MANAGER" || die "'$MANAGER' isn't an active dev account with the manager role."
has_role partner "$PARTNER" || die "'$PARTNER' isn't an active dev account with the partner role."
has_role manager "$PARTNER" && die "'$PARTNER' also has the manager role, so it can't show what a Partner sees. Pick another."
printf 'DEMO_MANAGER=%q\nDEMO_PARTNER=%q\n' "$MANAGER" "$PARTNER" >"$DEMO_ENV"

echo
echo "The demo logs in to dev as '$MANAGER' (Manager) and '$PARTNER' (Partner). For a few minutes it makes base"
echo "project CA186752 and funding record 353 of CA165518 inactive on dev, then re-activates them."
printf 'Run the demo on the DEV tier? Type yes: '
read -r answer
[ "$answer" = yes ] || die "Not run."

step "Getting one-time login links from the dev server"
MANAGER_URL="$(uli "$MANAGER")"
PARTNER_URL="$(uli "$PARTNER")"
echo "Login links: ready (not shown)"

EVID="$DB_DIR/import/demo-$(date +%Y%m%d-%H%M)"
mkdir -p "$EVID"
step "Running the demo (several minutes; Chromium runs under emulation on Apple Silicon)"
set +e
docker run --rm --init --ipc=host -v "$EVID:/evidence" -v "$DB_DIR/browser:/test:ro" \
  -e SITE="$SITE" -e MANAGER_URL="$MANAGER_URL" -e PARTNER_URL="$PARTNER_URL" -e RUN_LABEL="$LABEL" \
  "$IMAGE" python3 /test/demo.py 2>&1 | tee "$EVID/run.log"
status=${PIPESTATUS[0]}
set -e
unset MANAGER_URL PARTNER_URL

case "$status" in
  2) die "The precheck stopped the demo before changing anything (see the PRECHECK line above). No PDF." ;;
  0) echo "All demo steps passed." ;;
  *) echo "Some demo steps failed; the PDF marks them. Evidence: scripts/local-db/import/$(basename "$EVID")/" ;;
esac
[ -f "$EVID/steps.json" ] || die "The demo wrote no steps; nothing to put in a PDF."
build_pdf "$EVID"
grep -q '"restore": "NOT' "$EVID/meta.json" 2>/dev/null &&
  die "The test data was NOT fully restored on dev. See meta.json in the evidence folder and fix it by hand."
exit "$status"
