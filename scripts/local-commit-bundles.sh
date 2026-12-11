#!/usr/bin/env bash
# Commit the compiled Search page bundle on each branch of the stack, in order:
#   dev_11796 -> dev_11892 -> dev_11800 -> dev_11795
# For each branch: replay it onto its parent's new bundle commit, build modules/custom/db_search/assets from that
# branch's own Angular source (scripts/local-build-search.sh: pinned Node 12 toolchain), bump the db_search library
# version (Drupal serves aggregated JS keyed by it; deploy.yml clears caches on dev only), and commit both.
# Builds take several minutes each under emulation. Ends with dev_11795 checked out.
#
# Usage: scripts/local-commit-bundles.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
require_docker
cd "$REPO_ROOT"

BRANCHES=(dev_11796 dev_11892 dev_11800 dev_11795)
TICKETS=(11796 11892 11800 11795)
LIB=modules/custom/db_search/db_search.libraries.yml
ASSETS=modules/custom/db_search/assets

dirty="$(git status --porcelain=v1 | grep -v '^??' | grep -v '3rdpartylicenses.txt' | grep -v " $ASSETS/" || true)"
[ -z "$dirty" ] || die "Uncommitted changes other than the bundle and the unrelated license files:
$dirty"
for b in "${BRANCHES[@]}"; do
  if git log --format=%s "dev_11792..$b" | grep -q 'rebuild the Search page bundle'; then
    die "$b already has a bundle commit; nothing to do (or undo it first)."
  fi
done

git checkout -q -- "$ASSETS"   # discard the local test build; each branch gets its own
OLD=()
for b in "${BRANCHES[@]}"; do OLD+=("$(git rev-parse "$b")"); done
base="$(sed -n 's/^  version: *//p' "$LIB" | head -1)"   # e.g. 1.0.10
minor="${base##*.}"
prefix="${base%.*}"

for i in 0 1 2 3; do
  b="${BRANCHES[$i]}"
  if [ "$i" -eq 0 ]; then
    step "[$((i + 1))/4] $b: checking out"
    git checkout -q "$b"
  else
    parent="${BRANCHES[$((i - 1))]}"
    step "[$((i + 1))/4] $b: replaying onto $parent's bundle commit"
    git rebase -q --autostash --onto "$parent" "${OLD[$((i - 1))]}" "$b"
  fi
  "$SCRIPT_DIR/local-build-search.sh"
  version="$prefix.$((minor + i + 1))"
  perl -pi -e "s/^  version: .*/  version: $version/" "$LIB"
  git add -- "$ASSETS" "$LIB"
  git diff --cached --quiet && die "$b: the build produced no change."
  git commit -q -F - <<EOF
NCIATWP-${TICKETS[$i]}: rebuild the Search page bundle

Compiled from this branch's Angular source with the pinned Node 12 toolchain
(same steps as modules/custom/db_search/src/build.sh). The db_search library
version is bumped to $version so Drupal serves the new files instead of a
cached JS aggregate on every tier.
EOF
  echo "  committed $(git log -1 --format='%h %s')"
done

step "Done. Stack:"
git log --oneline -9 dev_11795
