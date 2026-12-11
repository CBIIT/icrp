#!/usr/bin/env bash
# Lint the PHP files changed on this branch (since NCIATWP-11792's commit) with the PHP inside the local site container.
# modules/custom is mounted live into the container, so this checks the working tree.
#
# Usage: scripts/local-lint-php.sh [BASE_COMMIT]      (default base: 50fc3ac98, the NCIATWP-11792 commit)
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
BASE="${1:-50fc3ac98}"
CONTAINER=icrp-local-site
docker ps --format '{{.Names}}' | grep -qx "$CONTAINER" || die "The site container isn't running (scripts/local-site-up.sh)."
files="$(git -C "$REPO_ROOT" diff --name-only "$BASE" -- 'modules/custom/*.php' 'modules/custom/**/*.php' | sort -u)"
[ -n "$files" ] || { echo "No PHP files changed since $BASE."; exit 0; }
fail=0
for f in $files; do
  [ -f "$REPO_ROOT/$f" ] || continue
  if out="$(docker exec "$CONTAINER" php -l "/var/www/html/$f" 2>&1)"; then
    echo "ok    $f"
  else
    echo "FAIL  $f"; echo "$out" | sed 's/^/      /'; fail=1
  fi
done
[ $fail -eq 0 ] && echo "All PHP files lint clean." || { echo "PHP lint FAILED."; exit 1; }
