#!/usr/bin/env bash
# Commit a small change to dev_11797 (Project Details) and keep the stack in order:
#   apply PATCH on dev_11797 -> commit it (message from PATCH.msg: first line subject, then body)
#   -> rebuild the Project Details bundle with project_view_resources VERSION -> commit -> replay dev_11798 onto it.
# Saves the old tips for scripts/local-push-stack.sh and prints a one-line undo. Pushes nothing. Ends on dev_11798.
#
# Usage: scripts/local-commit-11797-patch.sh scripts/local-db/patches/<name>.patch <version, e.g. 1.0.5>
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
cd "$REPO_ROOT"
PATCH="${1:?Usage: scripts/local-commit-11797-patch.sh PATCH VERSION}"
VERSION="${2:?Usage: scripts/local-commit-11797-patch.sh PATCH VERSION}"
PATCH="$(cd "$(dirname "$PATCH")" && pwd)/$(basename "$PATCH")"
PV_LIB=modules/custom/db_project_view/db_project_view.libraries.yml
PV_JS=modules/custom/db_project_view/src/assets/js/main.projectview.js

step "Checking"
rm -f .git/index.lock 2>/dev/null || true
[ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] && die "A rebase is in progress; finish or abort it first."
dirty="$(git status --porcelain=v1 | grep -v '^??' | grep -v '3rdpartylicenses.txt' || true)"
[ -z "$dirty" ] || die "Uncommitted changes (other than the unrelated license files):
$dirty"
[ -f "$PATCH" ] && [ -f "$PATCH.msg" ] || die "Need $PATCH and its commit message in $PATCH.msg"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Version should look like 1.0.5"
git merge-base --is-ancestor dev_11797 dev_11798 || die "dev_11798 doesn't sit on dev_11797. Stopping."
current="$(git show dev_11797:$PV_LIB | sed -n '/project_view_resources:/{n;s/^  version: *//p;}')"
[ "$current" != "$VERSION" ] || die "dev_11797 already has project_view_resources $VERSION. Pick the next version."

SAVE="$DB_DIR/import/rebase-stack-$(date +%Y%m%d-%H%M).txt"
OLD_11797="$(git rev-parse dev_11797)"; OLD_11798="$(git rev-parse dev_11798)"
{
  echo "# Old tips before scripts/local-commit-11797-patch.sh $(basename "$PATCH")"
  for b in dev_11797 dev_11798; do echo "$b $(git rev-parse "$b") $(git rev-parse --verify --quiet "refs/remotes/origin/$b" || echo none)"; done
} >"$SAVE"
undo="git checkout --detach -q && git branch -f dev_11797 ${OLD_11797:0:12} && git branch -f dev_11798 ${OLD_11798:0:12} && git checkout dev_11798"
echo "Saved old tips: ${SAVE#"$REPO_ROOT"/}"
echo "Undo (restores both branches exactly): $undo"
trap 'echo; echo "STOPPED. To put both branches back: git rebase --abort 2>/dev/null; $undo"' ERR

step "[1/3] dev_11797: applying $(basename "$PATCH")"
git checkout -q dev_11797
if ! git apply --check "$PATCH" 2>/dev/null; then
  git apply --check -R "$PATCH" 2>/dev/null && die "dev_11797 already has this change. Nothing to do."
  die "The patch doesn't apply to dev_11797 as it is now."
fi
git apply --index "$PATCH"
git commit -q -F "$PATCH.msg"
echo "  committed $(git log -1 --format='%h %s')"

step "[2/3] dev_11797: rebuilding the Project Details bundle ($current -> $VERSION)"
"$SCRIPT_DIR/local-build-projectview.sh"
python3 - "$PV_LIB" "$VERSION" <<'PY'
import re, sys
path, version = sys.argv[1], sys.argv[2]
text = open(path).read()
new, n = re.subn(r'(project_view_resources:\n  version: )[^\n]+', r'\g<1>' + version, text, count=1)
assert n == 1, 'project_view_resources version line not found'
open(path, 'w').write(new)
PY
git add -- "$PV_JS" "$PV_LIB"
git diff --cached --quiet && die "dev_11797: the Project Details build produced no change."
git commit -q -F - <<EOF
NCIATWP-11797: rebuild the Project Details bundle

Compiled from this branch's source with react-scripts 0.8.5 on Node 10
(scripts/local-build-projectview.sh). The project_view_resources library
version is bumped to $VERSION so Drupal serves the new file instead of a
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
