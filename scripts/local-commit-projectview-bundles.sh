#!/usr/bin/env bash
# Commit the compiled Project Details bundle on each branch that changes it, in order:
#   dev_11799 -> dev_11797, then replay dev_11798 (no front-end change) onto dev_11797.
# For each: build main.projectview.js from that branch's own source (scripts/local-build-projectview.sh), bump the
# project_view_resources library version (Drupal serves aggregated JS keyed by it; deploy.yml clears caches on dev
# only), and commit both. Ends with dev_11798 checked out.
#
# Usage: scripts/local-commit-projectview-bundles.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
cd "$REPO_ROOT"

BRANCHES=(dev_11799 dev_11797)
TICKETS=(11799 11797)
VERSIONS=(1.0.1 1.0.2)
LIB=modules/custom/db_project_view/db_project_view.libraries.yml
JS=modules/custom/db_project_view/src/assets/js/main.projectview.js

dirty="$(git status --porcelain=v1 | grep -v '^??' | grep -v '3rdpartylicenses.txt' | grep -v " $JS" || true)"
[ -z "$dirty" ] || die "Uncommitted changes other than the bundle and the unrelated license files:
$dirty"
for b in "${BRANCHES[@]}"; do
  if git log --format=%s "dev_11795..$b" | grep -q 'rebuild the Project Details bundle'; then
    die "$b already has a Project Details bundle commit; nothing to do."
  fi
done
git checkout -q -- "$JS"

OLD_11799="$(git rev-parse dev_11799)"
OLD_11798_PARENT="$(git rev-parse dev_11798^)"   # = dev_11797 before this script

for i in 0 1; do
  b="${BRANCHES[$i]}"
  if [ "$i" -eq 0 ]; then
    step "[1/3] $b: checking out"
    git checkout -q "$b"
  else
    step "[2/3] $b: replaying onto dev_11799's bundle commit"
    git rebase -q --autostash --onto dev_11799 "$OLD_11799" "$b"
  fi
  "$SCRIPT_DIR/local-build-projectview.sh"
  python3 - "$LIB" "${VERSIONS[$i]}" <<'PY'
import re, sys
path, version = sys.argv[1], sys.argv[2]
text = open(path).read()
new, n = re.subn(r'(project_view_resources:\n  version: )[^\n]+', r'\g<1>' + version, text, count=1)
assert n == 1, 'project_view_resources version line not found'
open(path, 'w').write(new)
PY
  git add -- "$JS" "$LIB"
  git diff --cached --quiet && die "$b: the build produced no change."
  git commit -q -F - <<EOF
NCIATWP-${TICKETS[$i]}: rebuild the Project Details bundle

Compiled from this branch's source with react-scripts 0.8.5 on Node 10
(scripts/local-build-projectview.sh). The project_view_resources library
version is bumped to ${VERSIONS[$i]} so Drupal serves the new file instead of a
cached JS aggregate on every tier.
EOF
  echo "  committed $(git log -1 --format='%h %s')"
done

step "[3/3] dev_11798: replaying onto dev_11797's bundle commit"
git rebase -q --autostash --onto dev_11797 "$OLD_11798_PARENT" dev_11798

step "Done. Stack:"
git log --oneline -6 dev_11798
