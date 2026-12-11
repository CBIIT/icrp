#!/usr/bin/env bash
# NCIATWP-11797 AC 5 as Luba wrote it in Jira (2026-12-04): the confirmation says "inactivate the Project" (capital P).
# Applies scripts/local-db/patches/11797-capital-p.patch on dev_11797, commits it, rebuilds the Project Details bundle
# (project_view_resources 1.0.4) and replays dev_11798 onto it. Saves the old tips for scripts/local-push-stack.sh and
# prints a one-line undo. Pushes nothing. Ends on dev_11798.
#
# Usage: scripts/local-commit-11797-text.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
cd "$REPO_ROOT"
PATCH="$DB_DIR/patches/11797-capital-p.patch"
PV_LIB=modules/custom/db_project_view/db_project_view.libraries.yml
PV_JS=modules/custom/db_project_view/src/assets/js/main.projectview.js

step "Checking"
rm -f .git/index.lock 2>/dev/null || true
[ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] && die "A rebase is in progress; finish or abort it first."
dirty="$(git status --porcelain=v1 | grep -v '^??' | grep -v '3rdpartylicenses.txt' || true)"
[ -z "$dirty" ] || die "Uncommitted changes (other than the unrelated license files):
$dirty"
[ -f "$PATCH" ] || die "Missing $PATCH"
git show dev_11797:modules/custom/db_project_view/src/project-view-component/src/ProjectViewComponent.js |
  grep -q 'inactivate the Project, so' && die "dev_11797 already has the capital P. Nothing to do."
git merge-base --is-ancestor dev_11797 dev_11798 || die "dev_11798 doesn't sit on dev_11797. Stopping."

SAVE="$DB_DIR/import/rebase-stack-$(date +%Y%m%d-%H%M).txt"
OLD_11797="$(git rev-parse dev_11797)"; OLD_11798="$(git rev-parse dev_11798)"
{
  echo "# Old tips before scripts/local-commit-11797-text.sh"
  for b in dev_11797 dev_11798; do echo "$b $(git rev-parse "$b") $(git rev-parse --verify --quiet "refs/remotes/origin/$b" || echo none)"; done
} >"$SAVE"
undo="git checkout --detach -q && git branch -f dev_11797 ${OLD_11797:0:12} && git branch -f dev_11798 ${OLD_11798:0:12} && git checkout dev_11798"
echo "Saved old tips: ${SAVE#"$REPO_ROOT"/}"
echo "Undo (restores both branches exactly): $undo"
trap 'echo; echo "STOPPED. To put both branches back: git rebase --abort 2>/dev/null; $undo"' ERR

step "[1/3] dev_11797: the confirmation text as in Jira"
git checkout -q dev_11797
git apply --index "$PATCH"
git commit -q -F - <<'EOF'
NCIATWP-11797: word the confirmation exactly as acceptance criterion 5

Luba added the rule to the ticket as acceptance criterion 5, with
"inactivate the Project" capitalized; the page now asks exactly that.
EOF
echo "  committed $(git log -1 --format='%h %s')"

step "[2/3] dev_11797: rebuilding the Project Details bundle"
"$SCRIPT_DIR/local-build-projectview.sh"
python3 - "$PV_LIB" 1.0.4 <<'PY'
import re, sys
path, version = sys.argv[1], sys.argv[2]
text = open(path).read()
new, n = re.subn(r'(project_view_resources:\n  version: )[^\n]+', r'\g<1>' + version, text, count=1)
assert n == 1, 'project_view_resources version line not found'
open(path, 'w').write(new)
PY
git add -- "$PV_JS" "$PV_LIB"
git diff --cached --quiet && die "dev_11797: the Project Details build produced no change."
git commit -q -F - <<'EOF'
NCIATWP-11797: rebuild the Project Details bundle

Compiled from this branch's source with react-scripts 0.8.5 on Node 10
(scripts/local-build-projectview.sh). The project_view_resources library
version is bumped to 1.0.4 so Drupal serves the new file instead of a
cached JS aggregate on every tier.
EOF
echo "  committed $(git log -1 --format='%h %s')"

step "[3/3] dev_11798: replaying onto dev_11797"
git rebase -q --onto dev_11797 "$OLD_11797" dev_11798
trap - ERR
rm -f .git/index.lock 2>/dev/null || true

step "Done"
git log --oneline -5 dev_11798
echo
echo "COMMITTED; nothing pushed. Push later with: scripts/local-push-stack.sh ${SAVE#"$REPO_ROOT"/}"
