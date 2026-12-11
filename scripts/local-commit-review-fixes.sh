#!/usr/bin/env bash
# Apply the 2026-12-03 review fixes to the NCIATWP-11791 stack, build the bundles, commit, and replay the branches above.
#
#   dev_11796  Judy P1: a Manager's Inactive-search exports are kept outside the web root and served only to Managers
#   dev_11892  Option A (Luba): a search by Funding IDs shows the matched Funding ID(s); tooltip and placeholder text
#              -> Search page bundle rebuilt (db_search 1.0.15), then dev_11800 (1.0.16) and dev_11795 (1.0.17) are
#              replayed with their own bundles rebuilt
#   dev_11797  Luba: unchecking every sub-project and clicking Update inactivates the whole project (her confirm text)
#              -> Project Details bundle rebuilt (project_view_resources 1.0.3)
#   dev_11799, dev_11798 replayed; dev_11793 is untouched (it sits on dev_11792).
#
# The code changes are in scripts/local-db/patches/<ticket>-review-fixes.patch. It refuses to run unless every branch
# is still where the patches were made, saves the old tips first (scripts/local-db/import/rebase-stack-<time>.txt, the
# file scripts/local-push-stack.sh takes) and prints a one-line undo. Pushes nothing. Ends on dev_11798.
# Takes a while: three Angular builds and one React build.
#
# Usage: scripts/local-commit-review-fixes.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
cd "$REPO_ROOT"
PATCHES="$DB_DIR/patches"
SEARCH_LIB=modules/custom/db_search/db_search.libraries.yml
SEARCH_ASSETS=modules/custom/db_search/assets
PV_LIB=modules/custom/db_project_view/db_project_view.libraries.yml
PV_JS=modules/custom/db_project_view/src/assets/js/main.projectview.js

# branch | expected tip (where the patches were made)
EXPECTED="dev_11796 79c657573
dev_11892 8c746e190
dev_11800 bd147c156
dev_11795 51e7090f3
dev_11799 9400ca727
dev_11797 32292a799
dev_11798 7a41e5994"

step "Checking"
rm -f .git/index.lock 2>/dev/null || true
[ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] && die "A rebase is in progress; finish or abort it first."
dirty="$(git status --porcelain=v1 | grep -v '^??' | grep -v '3rdpartylicenses.txt' || true)"
[ -z "$dirty" ] || die "Uncommitted changes (other than the unrelated license files):
$dirty"
for t in 11796 11892 11797; do [ -f "$PATCHES/$t-review-fixes.patch" ] || die "Missing $PATCHES/$t-review-fixes.patch"; done
while read -r b tip; do
  now="$(git rev-parse --short=9 "refs/heads/$b")"
  [ "$now" = "$tip" ] || die "$b is at $now, not $tip where the patches were made. Nothing changed."
done <<<"$EXPECTED"
git log --format=%s dev_11792..dev_11798 | grep -q 'show the matched Funding IDs' && die "The fixes are already committed."

SAVE="$DB_DIR/import/rebase-stack-$(date +%Y%m%d-%H%M).txt"
{
  echo "# Old tips before scripts/local-commit-review-fixes.sh"
  while read -r b tip; do echo "$b $(git rev-parse "$b") $(git rev-parse --verify --quiet "refs/remotes/origin/$b" || echo none)"; done <<<"$EXPECTED"
} >"$SAVE"
old() { awk -v b="$1" '$1 == b { print $2 }' "$SAVE"; }
undo="git checkout --detach -q && $(while read -r b tip; do printf 'git branch -f %s %s && ' "$b" "$(old "$b" | cut -c1-12)"; done <<<"$EXPECTED")git checkout dev_11798"
echo "Saved old tips: ${SAVE#"$REPO_ROOT"/}"
echo "Undo (restores every branch exactly): $undo"
trap 'echo; echo "STOPPED. To put every branch back: git rebase --abort 2>/dev/null; git cherry-pick --abort 2>/dev/null; $undo"' ERR

commit_msg() { git commit -q -F -; echo "  committed $(git log -1 --format='%h %s')"; }

search_bundle() {  # ticket, version
  "$SCRIPT_DIR/local-build-search.sh"
  perl -pi -e "s/^  version: .*/  version: $2/" "$SEARCH_LIB"
  git add -- "$SEARCH_ASSETS" "$SEARCH_LIB"
  git diff --cached --quiet && die "dev_$1: the Search build produced no change."
  commit_msg <<EOF
NCIATWP-$1: rebuild the Search page bundle

Compiled from this branch's Angular source with the pinned Node 12 toolchain
(same steps as modules/custom/db_search/src/build.sh). The db_search library
version is bumped to $2 so Drupal serves the new files instead of a
cached JS aggregate on every tier.
EOF
}

step "[1/7] dev_11796: Inactive-search exports only for Managers (Judy P1)"
git checkout -q dev_11796
git apply --index "$PATCHES/11796-review-fixes.patch"
commit_msg <<'EOF'
NCIATWP-11796: serve a Manager's Inactive-search exports only to Managers

The workbooks were written under the web root (data/tmp/exports), so anyone
with the URL could download them; the random file name only made the URL
hard to guess. They are now written outside the web root and handed out by
GET /api/database/export/download/{file}, which requires the manager role,
sends no-store and deletes the file after the download. Leftovers older
than a day are removed. Public and Partner exports are unchanged.
EOF

step "[2/7] dev_11892: show the matched Funding IDs (option A) + wording"
git rebase -q --onto dev_11796 "$(old dev_11796)" dev_11892
git apply --index "$PATCHES/11892-review-fixes.patch"
commit_msg <<'EOF'
NCIATWP-11892: show the matched Funding IDs in the search results

A search by Funding IDs found the right base project but filled its row,
and the Funding ID column, from the project's lowest active sub-project.
GetProjectsByCriteria (first page) and GetProjectsBySearchID (paging,
sorting, re-opening a saved search) now fill the row from the lowest
matched sub-project and return every matched Funding ID of the project
(MatchedFundingIDs, e.g. "354, 180521"), which the column shows to
Managers. A matched sub-project that is no longer eligible is not
replaced by another one. Searches without Funding IDs are unchanged.

Wording (Luba): the column tooltip is "Funding ID of the sub-project
shown in this row (ICRP Managers only)", and the field's example is
"e.g. 353, 207431" to show that IDs run from 3 to 6 digits.
EOF
search_bundle 11892 1.0.15

i=2; ver=16; parent=dev_11892
for b in dev_11800 dev_11795; do
  i=$((i + 1))
  step "[$i/7] $b: replaying its source onto $parent, rebuilding its bundle"
  srcs="$(git log --reverse --format='%H %s' "$(old "$parent")..$(old "$b")" | grep -v 'rebuild the Search page bundle' | cut -d' ' -f1)"
  git checkout -q -B "$b" "$parent"
  for c in $srcs; do git cherry-pick "$c" >/dev/null; done
  search_bundle "${b#dev_}" "1.0.$ver"
  ver=$((ver + 1)); parent="$b"
done

step "[5/7] dev_11799: replaying onto dev_11795"
git rebase -q --onto dev_11795 "$(old dev_11795)" dev_11799

step "[6/7] dev_11797: unchecking all sub-projects inactivates the project"
git rebase -q --onto dev_11799 "$(old dev_11799)" dev_11797
git apply --index "$PATCHES/11797-review-fixes.patch"
commit_msg <<'EOF'
NCIATWP-11797: inactivate the project when all its sub-projects are unchecked

Luba (2026-12-03): if a Manager unchecks every sub-project on Project
Details and clicks Update, the page asks "By inactivating all award
funding, you also inactivate the project, so it will not display in the
search results. click OK to Continue or Cancel to exit the change." On OK
it saves the sub-project statuses, then inactivates the base project
through the Manager-only status service (records who and when) and shows
what happened; the project comes back through Re-activate on the Search
page. Cancel saves nothing. This replaces the earlier warning that the
project would stay Active but disappear from the public site.
EOF
"$SCRIPT_DIR/local-build-projectview.sh"
python3 - "$PV_LIB" 1.0.3 <<'PY'
import re, sys
path, version = sys.argv[1], sys.argv[2]
text = open(path).read()
new, n = re.subn(r'(project_view_resources:\n  version: )[^\n]+', r'\g<1>' + version, text, count=1)
assert n == 1, 'project_view_resources version line not found'
open(path, 'w').write(new)
PY
git add -- "$PV_JS" "$PV_LIB"
git diff --cached --quiet && die "dev_11797: the Project Details build produced no change."
commit_msg <<'EOF'
NCIATWP-11797: rebuild the Project Details bundle

Compiled from this branch's source with react-scripts 0.8.5 on Node 10
(scripts/local-build-projectview.sh). The project_view_resources library
version is bumped to 1.0.3 so Drupal serves the new file instead of a
cached JS aggregate on every tier.
EOF

step "[7/7] dev_11798: replaying onto dev_11797"
git rebase -q --onto dev_11797 "$(old dev_11797)" dev_11798
trap - ERR
rm -f .git/index.lock 2>/dev/null || true

step "Done. Stack:"
git log --oneline -20 dev_11798
echo
echo "ALL REVIEW FIXES COMMITTED; nothing pushed."
echo "Push later with: scripts/local-push-stack.sh ${SAVE#"$REPO_ROOT"/}"
