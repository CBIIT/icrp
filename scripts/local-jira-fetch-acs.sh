#!/usr/bin/env bash
# Fetch the epic NCIATWP-11791 stories from Jira (tracker.nci.nih.gov): summary, status, fix versions, description and
# any "Acceptance Criteria" field. Read-only. Needs the NIH network or VPN.
#
# Writes:
#   scripts/local-db/import/jira/NCIATWP-<n>.json     raw Jira responses
#   docs/nciatwp-11791-acs.local.md                   readable summary of every ticket (git-ignored, *.local.md)
#
# Sign-in, one of:
#   - a Jira Personal Access Token in the macOS Keychain (recommended). Create it in Jira: your avatar → Profile →
#     Personal Access Tokens → Create token. Save it once with:  scripts/local-jira-fetch-acs.sh --save-token
#   - --basic: asks for your NIH username and password (not stored).
# The token or password is never printed or put on a command line.
#
# Usage: scripts/local-jira-fetch-acs.sh [--save-token | --basic]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
JIRA=https://tracker.nci.nih.gov
KEYCHAIN_SERVICE=nci-jira-pat
TICKETS="11791 11922 11792 11793 11796 11892 11800 11795 11799 11797 11798"
OUT="$ROOT/scripts/local-db/import/jira"
MD="$ROOT/docs/nciatwp-11791-acs.local.md"
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

if [ "${1:-}" = "--save-token" ]; then
  echo "Paste your Jira Personal Access Token when asked (twice). It's saved in the Keychain as '$KEYCHAIN_SERVICE'."
  security add-generic-password -U -s "$KEYCHAIN_SERVICE" -a "$USER" -w
  echo "Saved. Now run: scripts/local-jira-fetch-acs.sh"
  exit 0
fi

TMP="$(mktemp -d)"; chmod 700 "$TMP"; trap 'rm -rf "$TMP"' EXIT
AUTH=()
if [ "${1:-}" = "--basic" ]; then
  read -r -p "NIH username [marianom2]: " u; u="${u:-marianom2}"
  read -r -s -p "Password for $u (not shown): " p; echo
  printf 'machine tracker.nci.nih.gov login %s password %s\n' "$u" "$p" >"$TMP/netrc"; unset p
  AUTH=(--netrc-file "$TMP/netrc")
else
  token="$(security find-generic-password -s "$KEYCHAIN_SERVICE" -w 2>/dev/null)" ||
    die "No Jira token in the Keychain. Run: scripts/local-jira-fetch-acs.sh --save-token   (or use --basic)"
  printf 'Authorization: Bearer %s\n' "$token" >"$TMP/auth-header"; unset token
  AUTH=(-H "@$TMP/auth-header")
fi

get() {  # path, output file → HTTP code
  local code
  code="$(curl -s -m 30 "${AUTH[@]}" -H 'Accept: application/json' -o "$2" -w '%{http_code}' "$JIRA$1" || true)"
  echo "${code:-000}"
}

mkdir -p "$OUT"
echo "==> Signing in to $JIRA"
code="$(get /rest/api/2/myself "$TMP/me.json")"
case "$code" in
  200) echo "Signed in as $(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("name"), "-", d.get("displayName"))' "$TMP/me.json")" ;;
  401|403) die "Jira refused the sign-in (HTTP $code). Check the token (--save-token) or try --basic." ;;
  000) die "Couldn't reach $JIRA. Are you on the NIH network or VPN?" ;;
  *) die "Unexpected HTTP $code from Jira." ;;
esac

echo "==> Finding the Acceptance Criteria field"
[ "$(get /rest/api/2/field "$OUT/fields.json")" = 200 ] || die "Couldn't read Jira's field list."
ACFIELDS="$(python3 -c '
import json, sys
fields = json.load(open(sys.argv[1]))
hits = [f["id"] for f in fields if "acceptance" in f.get("name", "").lower() or "criteria" in f.get("name", "").lower()]
print(",".join(hits))' "$OUT/fields.json")"
echo "Acceptance-criteria field(s): ${ACFIELDS:-none found (ACs are probably in the description)}"

echo "==> Fetching tickets"
FIELDS="summary,status,fixVersions,issuetype,description,priority,assignee,labels${ACFIELDS:+,$ACFIELDS}"
for t in $TICKETS; do
  code="$(get "/rest/api/2/issue/NCIATWP-$t?fields=$FIELDS&expand=renderedFields,names" "$OUT/NCIATWP-$t.json")"
  printf '%-16s HTTP %s\n' "NCIATWP-$t" "$code"
  [ "$code" = 200 ] || die "Couldn't fetch NCIATWP-$t (HTTP $code)."
done

echo "==> Writing ${MD#"$ROOT"/}"
python3 - "$OUT" "$MD" "$ACFIELDS" $TICKETS <<'PY'
import json, sys
out, md, acfields, tickets = sys.argv[1], sys.argv[2], [f for f in sys.argv[3].split(",") if f], sys.argv[4:]
lines = ["# NCIATWP-11791 stories from Jira", "",
         "Fetched by scripts/local-jira-fetch-acs.sh. Raw responses: scripts/local-db/import/jira/.", ""]
for t in tickets:
    d = json.load(open(f"{out}/NCIATWP-{t}.json"))
    f, names = d["fields"], d.get("names", {})
    lines += [f"## NCIATWP-{t}: {f.get('summary', '')}", "",
              f"- Type: {(f.get('issuetype') or {}).get('name', '')}",
              f"- Status: {(f.get('status') or {}).get('name', '')}",
              f"- Fix versions: {', '.join(v['name'] for v in f.get('fixVersions') or []) or '(none)'}",
              f"- Link: https://tracker.nci.nih.gov/browse/NCIATWP-{t}?filter=-1", ""]
    for af in acfields:
        val = f.get(af)
        if val:
            lines += [f"### {names.get(af, af)}", "", str(val).strip(), ""]
    lines += ["### Description", "", (f.get("description") or "(empty)").strip(), ""]
open(md, "w").write("\n".join(lines) + "\n")
print(f"{len(tickets)} tickets written")
PY
echo
echo "DONE: ${MD#"$ROOT"/}"
