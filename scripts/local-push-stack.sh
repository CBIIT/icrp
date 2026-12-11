#!/usr/bin/env bash
# Push the NCIATWP-11791 branch stack to GitHub after scripts/local-rebase-stack.sh.
# Branches already on GitHub are force-pushed with a lease: the push is refused if anyone pushed to that branch since
# the rebase saved its tips, so nobody's work is overwritten. Branches not yet on GitHub are pushed with -u.
# Only our dev_<ticket> feature branches; it refuses dev, qa, stage, main and master.
#
# Usage: scripts/local-push-stack.sh scripts/local-db/import/rebase-stack-<time>.txt
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
SAVE="${1:-}"
[ -f "$SAVE" ] || die "Usage: scripts/local-push-stack.sh scripts/local-db/import/rebase-stack-<time>.txt"

login="$(gh api user -q .login 2>/dev/null || true)"
[ "$login" = "matthew-mariano-nih" ] || die "gh is signed in as '$login', expected matthew-mariano-nih. Stopping."

git fetch -q --prune origin
args=() ; branches=()
printf '%-10s %-11s %-11s %s\n' BRANCH "ON GITHUB" "PUSHING" ACTION
while read -r b old remote; do
  case "$b" in ''|'#'*) continue ;; esac
  case "$b" in dev|qa|stage|main|master) die "Refusing to push shared branch $b" ;; esac
  [[ "$b" == dev_* ]] || die "Unexpected branch name $b"
  new="$(git rev-parse --short "refs/heads/$b")"
  now="$(git rev-parse --verify --quiet "refs/remotes/origin/$b" || echo none)"
  if [ "$now" = "$(git rev-parse "refs/heads/$b")" ]; then
    printf '%-10s %-11s %-11s %s\n' "$b" "${now:0:9}" "$new" "already pushed, skipped"
    continue
  fi
  if [ "$remote" = none ]; then
    [ "$now" = none ] || die "$b appeared on GitHub since the rebase ($now). Check it before pushing."
    action="new branch (-u)"
  else
    [ "$now" = "$remote" ] || die "$b changed on GitHub since the rebase (was ${remote:0:9}, now ${now:0:9}). Stopping."
    args+=("--force-with-lease=$b:$remote")
    action="force-with-lease (was ${remote:0:9})"
  fi
  printf '%-10s %-11s %-11s %s\n' "$b" "${now:0:9}" "$new" "$action"
  branches+=("$b")
done <"$SAVE"

[ "${#branches[@]}" -gt 0 ] || { echo "Nothing to push."; exit 0; }
echo
printf 'Push these %s branches to origin? Type yes: ' "${#branches[@]}"
read -r answer
[ "$answer" = yes ] || die "Not pushed."
git push -u ${args[@]+"${args[@]}"} origin "${branches[@]}"
rm -f .git/index.lock 2>/dev/null || true
echo
echo "PUSHED ${#branches[@]} BRANCHES. Open PRs (e.g. #75) update automatically."
