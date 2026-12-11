#!/usr/bin/env bash
# Open an ICRP page in a NAMED Chrome window for a role: "ICRP Manager", "ICRP Partner" or "ICRP Logged out".
#
# Each name has its own permanent Chrome profile (~/.icrp-browser/<name>), so each window keeps its own login.
#   - If that window is already open, the page opens in a NEW TAB in it.
#   - If not, Chrome opens a new window with that name.
# The script remembers which account each window is logged in as (~/.icrp-browser/<name>/.icrp-account):
#   - same account as last time: it just opens the page (no login link, so no bastion needed);
#   - first time, another account, or --relogin: it closes that window, clears its profile, and opens a one-time login
#     link (from drush on the dev server, via the bastion) that logs it in and lands on the page.
# A login lasts until the site ends the session; if a page shows you logged out, run the same command with --relogin.
#
# Usage:
#   scripts/local-dev-login.sh --step S12             the demo PDF's step S12: its window, its account, its first page
#   scripts/local-dev-login.sh --ac 11797-5           acceptance criterion 5 of NCIATWP-11797: its first step's window/page
#   scripts/local-dev-login.sh --ticket 11797         NCIATWP-11797: the first step of its first criterion
#   scripts/local-dev-login.sh manager                the Manager window, Search page (also: partner, administrator, ...)
#   scripts/local-dev-login.sh partner --go /project/343
#   scripts/local-dev-login.sh --logged-out [--go P]  the Logged-out window
#   scripts/local-dev-login.sh --name NAME            log the window for NAME's role in as that account
#   scripts/local-dev-login.sh --local manager        the local site (http://localhost:8000; also: partner, admin)
#   scripts/local-dev-login.sh --open-link URL [ROLE] a login link you already have (e.g. drush in the AWS console when the
#                                                     bastion is down): into ROLE's window, or a throwaway window
#   --go PATH      page to land on (default /search-database), e.g. --go /project/343
#   --relogin      log that window in again (fresh profile), even if it should still be logged in
#   --no-open      don't open a browser: print the login link and copy it to the clipboard
#   --no-report    leave the HTML test report out. Otherwise the newest report (~/Documents/AT/icrp-demo) is the FIRST
#                  tab of a window when it (re)opens (e.g. --relogin), and each later --step/--ac/--ticket scrolls that same
#                  tab to the step, criterion or ticket instead of opening another (through the window's local DevTools
#                  port, 127.0.0.1:9231-9233; a window opened before this version gets a new report tab until --relogin).
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

DEV_SITE=https://icrpartnership-dev.org
DEV_HOST="${DEMO_DEV_HOST:-icrp-dev}"
DRUSH="sudo docker exec --user icrp --workdir /var/www/html icrp /var/www/html/vendor/bin/drush --uri=$DEV_SITE"
DEMO_ENV="$DB_DIR/demo/demo.env"
UI_JSON="$DB_DIR/demo/ui_steps.json"
CHROME_APP="${ICRP_CHROME_APP:-/Applications/Google Chrome.app}"   # override only for testing
CHROME_BIN="$CHROME_APP/Contents/MacOS/Google Chrome"
PROFILES="$HOME/.icrp-browser"

LOCAL=0 ROLE="" NAME="" GO="" STEP="" OPEN=1 ANON=0 LINK="" RELOGIN=0 AC="" TICKET="" REPORT=1
REPORT_DIR="$HOME/Documents/AT/icrp-demo"
ACS_JSON="$DB_DIR/demo/acs.json"
while [ $# -gt 0 ]; do
  case "$1" in
    --local) LOCAL=1 ;;
    --name) NAME="${2:?--name needs an account name}"; shift ;;
    --go) GO="${2:?--go needs a page path, e.g. /project/343}"; shift ;;
    --step) STEP="${2:?--step needs a step ID, e.g. S12}"; shift ;;
    --logged-out) ANON=1 ;;
    --open-link) LINK="${2:?--open-link needs the login link}"; shift ;;
    --relogin) RELOGIN=1 ;;
    --ac) AC="${2:?--ac needs a criterion, e.g. 11797-5}"; shift ;;
    --ticket) TICKET="${2:?--ticket needs a ticket, e.g. 11797}"; shift ;;
    --no-report) REPORT=0 ;;
    --no-open) OPEN=0 ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    -*) die "Unknown option $1 (see --help)" ;;
    *) ROLE="$1" ;;
  esac
  shift
done
SITE="$DEV_SITE"; [ "$LOCAL" = 1 ] && SITE="http://localhost:${ICRP_SITE_PORT:-8000}"

# --ac / --ticket: the report anchor, and (unless --step is given) the criterion's first step
ANCHOR=""
if [ -n "$AC" ] || [ -n "$TICKET" ]; then
  num="$(printf '%s' "${AC:-$TICKET}" | sed -E 's/^NCIATWP-//; s/^([0-9]+).*/\1/')"
  acn=""; [ -n "$AC" ] && acn="$(printf '%s' "$AC" | sed -E 's/^(NCIATWP-)?[0-9]+[^0-9A-Za-z]*(AC)?//')"
  [[ "$num" =~ ^[0-9]+$ ]] || die "Not a ticket number: ${AC:-$TICKET} (e.g. 11797, or 11797-5 for a criterion)"
  [ -z "$AC" ] || [ -n "$acn" ] || die "Which criterion of NCIATWP-$num? e.g. --ac $num-5"
  found="$(python3 -I - "$ACS_JSON" "NCIATWP-$num" "$acn" <<'PY'
import json, sys
acs, key, n = json.load(open(sys.argv[1])), sys.argv[2], sys.argv[3]
t = next((t for t in acs['tickets'] if t['key'] == key), None)
if not t:
    sys.exit(f'{key} is not in the demo report')
items = [a for a in t['acs'] if not n or a.get('n') == n]
if not items:
    sys.exit(f'{key} has no criterion {n}; it has ' + ', '.join(a['n'] for a in t['acs']))
first = next((s for a in items for s in a.get('steps', [])), '')
print((f'{key}-AC{n}' if n else key) + ' ' + first)
PY
)" || die "Couldn't find ${AC:-$TICKET} in $ACS_JSON."
  ANCHOR="${found%% *}"; first_step="${found#* }"
  [ -z "$STEP" ] && STEP="$first_step"
  [ -n "$STEP" ] || die "$ANCHOR has no demo step (it isn't shown in the demo), so there's no page to open."
  echo "${ANCHOR}: first step $STEP"
fi

# --step: the role of the step's first window and the step's first page (or the last page an earlier step opened)
if [ -n "$STEP" ]; then
  python3 -I "$DB_DIR/demo/ui_steps.py" >"$UI_JSON"   # always current
  helper="$(mktemp)"
  cat >"$helper" <<'PY'
import json, re, sys
data, sid = json.load(open(sys.argv[1])), sys.argv[2]
steps = data['steps']
if sid not in steps:
    sys.exit(f'unknown step {sid}; steps are ' + ', '.join(steps))
def first_page(s):
    for a in s['do']:
        text = a if isinstance(a, str) else a[0]
        m = re.search(r'(?:Open|Paste) `(https?://[^/`]+)?(/[^`]*)`', text)
        if m:
            return m.group(2)
    return None
ids = list(steps)
page = None
for k in reversed(ids[:ids.index(sid) + 1]):   # this step page, else the last page an earlier step opened
    page = first_page(steps[k])
    if page:
        break
who = steps[sid]['who'].lower()
order = sorted((who.find(k), r) for k, r in (('manager window', 'manager'), ('partner window', 'partner'),
                                              ('logged-out window', 'anon')) if who.find(k) >= 0)
print(order[0][1] if order else 'manager', page or '/search-database')
PY
  info="$(python3 -I "$helper" "$UI_JSON" "$STEP")" || { rm -f "$helper"; die "Couldn't read step $STEP from $UI_JSON."; }
  rm -f "$helper"
  step_role="${info%% *}"; step_page="${info#* }"
  if [ -z "$ROLE" ] && [ -z "$NAME" ] && [ "$ANON" = 0 ]; then
    if [ "$step_role" = anon ]; then ANON=1; else ROLE="$step_role"; fi
  fi
  [ -z "$GO" ] && GO="$step_page"
  echo "Step $STEP: $([ "$ANON" = 1 ] && echo 'Logged-out window' || echo "${ROLE:-$NAME} window"), page $GO"
fi
GO="${GO:-/search-database}"
[[ "$GO" =~ ^/[A-Za-z0-9/_.?=\&%-]*$ ]] || die "Not a page path: $GO"

# The newest HTML test report: the FIRST tab of a window that is (re)opened; afterwards that same tab is scrolled to
# the criterion / ticket / step of each command instead of opening another one (see report_tab)
REPORT_URL="" REPORT_PREFIX="file://$(printf '%s' "$REPORT_DIR" | sed 's/ /%20/g')/ICRP-11791-dev-demo-"
WANT_ANCHOR="${ANCHOR:-${STEP:+step-$STEP}}"
if [ "$REPORT" = 1 ]; then
  latest="$(ls -t "$REPORT_DIR"/ICRP-11791-dev-demo-*.html 2>/dev/null | head -1 || true)"
  if [ -n "$latest" ]; then
    REPORT_URL="file://$(printf '%s' "$latest" | sed 's/ /%20/g')${WANT_ANCHOR:+#$WANT_ANCHOR}"
  else
    echo "(No HTML test report in $REPORT_DIR yet; build one with scripts/local-demo-dev.sh --pdf-only <run folder>.)"
  fi
fi

# ---------------------------------------------------------------- named windows

window_key() {   # role -> profile folder name
  if [ "$LOCAL" = 1 ]; then printf 'local-%s' "$1"; else printf '%s' "$1"; fi
}
window_label() {   # role -> window name
  case "$1" in
    manager) printf 'ICRP Manager' ;; partner) printf 'ICRP Partner' ;; anon) printf 'ICRP Logged out' ;;
    *) printf 'ICRP %s' "$1" ;;
  esac
  if [ "$LOCAL" = 1 ]; then printf ' (local)'; fi
}
window_port() {   # role -> its window's DevTools port (127.0.0.1 only), used to find and scroll the report tab
  local base=9231
  [ "$LOCAL" = 1 ] && base=9241
  case "$1" in
    manager) echo $base ;; partner) echo $((base + 1)) ;; anon) echo $((base + 2)) ;;
    *) echo $((base + 3 + $(printf '%s' "$1" | cksum | cut -d' ' -f1) % 5)) ;;
  esac
}

window_pid() {   # profile dir -> pid of the main Chrome process running it, if any (not its helper processes)
  pgrep -f -- "MacOS/Google Chrome --user-data-dir=$1( |$)" 2>/dev/null | head -1 || true
}

open_in_window() {   # role, URL...: new tab(s), in that order, in that named window if it's open, else a new named window
  local role="$1" dir label pid
  shift
  local urls=("$@") url="${!#}"
  dir="$PROFILES/$(window_key "$role")"; label="$(window_label "$role")"
  if [ "$OPEN" = 0 ]; then return; fi
  [ -x "$CHROME_BIN" ] || { echo "Google Chrome isn't installed; opening the default browser instead."; open "$url"; return; }
  mkdir -p "$dir"
  pid="$(window_pid "$dir")"
  # With the profile already running, Chrome hands the URL to that window as a new tab and this process exits.
  nohup "$CHROME_BIN" --user-data-dir="$dir" --window-name="$label" --no-first-run --no-default-browser-check \
    --disable-sync --remote-debugging-port="$(window_port "$role")" "${urls[@]}" >>"$dir/chrome.log" 2>&1 &
  disown $! 2>/dev/null || true
  sleep 2
  [ -n "$pid" ] || pid="$(window_pid "$dir")"
  if [ -z "$pid" ]; then
    echo "Chrome did not stay open with the '$label' profile (an NIH-managed Chrome may not allow separate profiles)."
    tail -10 "$dir/chrome.log" | sed 's/^/  /'
    return 1
  fi
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $pid) to true" \
    >/dev/null 2>&1 || true
  echo "Opened in the '$label' window (a new tab if it was already open)."
}

report_tab() {   # role -> 0: its report tab now shows REPORT_URL (scrolled); 1: open the report as a tab
  [ -n "$REPORT_URL" ] || return 0            # no report wanted or none built: nothing to open
  [ -n "$(window_pid "$PROFILES/$(window_key "$1")")" ] || return 1   # window not open: it opens with the report first
  python3 -I "$DB_DIR/cdp_report_tab.py" "$(window_port "$1")" "$REPORT_PREFIX" "$REPORT_URL" && {
    echo "Report tab: $(basename "${REPORT_URL%%#*}")${WANT_ANCHOR:+, scrolled to #$WANT_ANCHOR}"; return 0; }
  case $? in
    1) [ -n "$WANT_ANCHOR" ] && return 1 || return 0 ;;   # no report tab yet: open one only when there's a place to show
    *) echo "(Can't reach that window's tabs; it predates this script or Chrome blocks it. Opening the report as a new tab.)"
       [ -n "$WANT_ANCHOR" ] && return 1 || return 0 ;;
  esac
}

reset_window() {   # role: close that window and clear its profile (it is logged out of everything afterwards)
  local dir pid i
  dir="$PROFILES/$(window_key "$1")"
  pid="$(window_pid "$dir")"
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.5; done
    kill -9 "$pid" 2>/dev/null || true
  fi
  rm -rf "$dir"
}

account_of() { cat "$PROFILES/$(window_key "$1")/.icrp-account" 2>/dev/null || true; }
remember() { mkdir -p "$PROFILES/$(window_key "$1")"; printf '%s\n' "$2" >"$PROFILES/$(window_key "$1")/.icrp-account"; }

show_link() {  # link, who
  echo
  echo "One-time login link for $2 (works once; copied to the clipboard):"
  echo "$1"
  command -v pbcopy >/dev/null 2>&1 && printf '%s' "$1" | pbcopy
}

# ---------------------------------------------------------------- what to open

if [ -n "$LINK" ]; then
  [[ "$LINK" =~ ^https://icrpartnership-dev\.org/user/reset/ ]] || [[ "$LINK" =~ ^http://localhost ]] ||
    die "That doesn't look like a dev login link (https://icrpartnership-dev.org/user/reset/...)."
  if [ -n "$ROLE" ]; then
    reset_window "$ROLE"; open_in_window "$ROLE" "$LINK"; remember "$ROLE" "(login link)"
  else
    dir="$(mktemp -d /tmp/icrp-browser.XXXXXX)"
    nohup "$CHROME_BIN" --user-data-dir="$dir" --no-first-run --no-default-browser-check --new-window "$LINK" \
      >"$dir/chrome.log" 2>&1 & disown $! 2>/dev/null || true
    echo "Opened the link in a throwaway window (profile $dir)."
  fi
  exit 0
fi

if [ "$ANON" = 1 ]; then
  [ "$RELOGIN" = 1 ] && reset_window anon
  [ "$OPEN" = 1 ] || echo "$SITE$GO"
  if report_tab anon; then open_in_window anon "$SITE$GO"; else open_in_window anon "$REPORT_URL" "$SITE$GO"; fi
  exit 0
fi

# Which account: --name, else the one this role's window already uses, else (menus) the demo's default
[ -n "$ROLE" ] || [ -n "$NAME" ] || ROLE="manager"
if [ "$LOCAL" = 1 ]; then
  case "${ROLE:-manager}" in
    manager) want=local.manager; args=(--name=local.manager) ;;
    partner) want=local.partner; args=(--name=local.partner) ;;
    admin|administrator) ROLE=admin; want=admin; args=(--uid=1) ;;
    *) die "Local accounts: manager, partner or admin." ;;
  esac
else
  want="$NAME"
  [ -z "$want" ] && [ "$RELOGIN" = 0 ] && want="$(account_of "$ROLE")"
  [ "$want" = "(login link)" ] && want=""
fi

if [ -n "$ROLE" ] && [ -n "$want" ] && [ "$RELOGIN" = 0 ] && [ "$(account_of "$ROLE")" = "$want" ]; then
  echo "The '$(window_label "$ROLE")' window is logged in as $want: opening the page there."
  if report_tab "$ROLE"; then open_in_window "$ROLE" "$SITE$GO"; else open_in_window "$ROLE" "$REPORT_URL" "$SITE$GO"; fi
  exit 0
fi

# A login is needed
if [ "$LOCAL" = 1 ]; then
  site=icrp-local-site
  docker ps --format '{{.Names}}' | grep -qx "$site" || die "The local site isn't running. Start it: scripts/local-site-up.sh"
  link="$(docker exec --user icrp "$site" /var/www/html/vendor/bin/drush --uri="$SITE" \
    uli --no-browser "${args[@]}" "$GO" | tr -d '\r' | grep -E '^https?://' | tail -1)"
  [ -n "$link" ] || die "drush made no login link."
else
  # shellcheck source=local-db/remote.sh
  . "$DB_DIR/remote.sh"
  # shellcheck source=local-db/dev-accounts.sh
  . "$DB_DIR/dev-accounts.sh"
  DEMO_MANAGER="" DEMO_PARTNER=""
  [ -f "$DEMO_ENV" ] && . "$DEMO_ENV"
  load_remote_env
  open_bastion >/dev/null
  if [ -z "$want" ]; then
    ACCOUNTS="$(dev_accounts)"
    [ -n "$ACCOUNTS" ] || die "Couldn't list the dev accounts (drush on $DEV_HOST)."
    case "$ROLE" in manager) def="$DEMO_MANAGER" ;; partner) def="$DEMO_PARTNER" ;; *) def="" ;; esac
    label="$(printf '%s' "${ROLE:0:1}" | tr '[:lower:]' '[:upper:]')${ROLE:1}"
    pick_account "$ROLE" "$label" "$def"
    want="$PICKED"
  fi
  [ -n "$ROLE" ] || ROLE="$want"   # --name with no role: a window named after the account
  link="$(uli "$want" "$GO")"
fi
show_link "$link" "$want, landing on $GO"
if [ "$OPEN" = 1 ]; then
  reset_window "$ROLE"            # logged out of whoever it was before
  open_in_window "$ROLE" ${REPORT_URL:+"$REPORT_URL"} "$link"   # a fresh window: the report is its first tab
  remember "$ROLE" "$want"
else
  echo "Open it in a window that isn't logged in as someone else."
fi
