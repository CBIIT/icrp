#!/usr/bin/env bash
# Rebase the NCIATWP-11791 branch stack onto a new base (default origin/dev, after `git fetch`).
# Local only: it moves our feature branches, never dev/qa/main, and pushes nothing (push: scripts/local-push-stack.sh).
#
#   origin/dev ─ dev_11792 ─┬─ dev_11793
#                           └─ dev_11796 ─ dev_11892 ─ dev_11800 ─ dev_11795 ─ dev_11799 ─ dev_11797 ─ dev_11798
#
# Before moving anything it saves every branch's old tip to scripts/local-db/import/rebase-stack-<time>.txt and prints
# the one-line undo. After rebasing it checks that each branch's own changes (diff against its parent) are identical
# to before, so a PR shows exactly what it showed before. Ends with dev_11798 checked out.
#
# Usage: scripts/local-rebase-stack.sh [NEWBASE]        (default origin/dev)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
NEWBASE="${1:-origin/dev}"
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# branch|parent   (parent "BASE" = the new base)
STACK="dev_11792|BASE
dev_11793|dev_11792
dev_11796|dev_11792
dev_11892|dev_11796
dev_11800|dev_11892
dev_11795|dev_11800
dev_11799|dev_11795
dev_11797|dev_11799
dev_11798|dev_11797"

[ -d .git/rebase-merge ] || [ -d .git/rebase-apply ] && die "A rebase is already in progress. Finish or abort it first (git rebase --abort)."
rm -f .git/index.lock 2>/dev/null || true

echo "==> Fetching origin"
git fetch origin --prune
newbase_sha="$(git rev-parse --verify --quiet "$NEWBASE^{commit}")" || die "Unknown base $NEWBASE"
oldbase_sha="$(git merge-base dev_11792 "$newbase_sha")"
echo "New base: $NEWBASE = $(git log -1 --format='%h %cd %an: %s' --date=short "$newbase_sha")"
echo "Old base:              $(git log -1 --format='%h %cd %an: %s' --date=short "$oldbase_sha")"
[ "$oldbase_sha" = "$newbase_sha" ] && { echo "dev_11792 already sits on $NEWBASE. Nothing to rebase."; exit 0; }
git merge-base --is-ancestor "$oldbase_sha" "$newbase_sha" ||
  die "$NEWBASE doesn't contain the old base (dev was reset/rewritten). Stopping so you can decide; nothing changed."

# Old tips (bash 3.2 on macOS has no associative arrays, so they live in a temp file), and a check that the stack is
# shaped as expected.
TIPS="$(mktemp)"; trap 'rm -f "$TIPS"' EXIT
while IFS='|' read -r b p; do
  sha="$(git rev-parse --verify --quiet "refs/heads/$b")" || die "Missing local branch $b"
  echo "$b $sha" >>"$TIPS"
done <<<"$STACK"
old() { awk -v b="$1" '$1 == b { print $2 }' "$TIPS"; }
while IFS='|' read -r b p; do
  [ "$p" = BASE ] && continue
  git merge-base --is-ancestor "$(old "$p")" "$(old "$b")" || die "$b doesn't sit on $p. Stopping; nothing changed."
done <<<"$STACK"

SAVE="$ROOT/scripts/local-db/import/rebase-stack-$(date +%Y%m%d-%H%M).txt"
{
  echo "# Old tips before rebasing onto $NEWBASE ($newbase_sha); old base $oldbase_sha"
  while IFS='|' read -r b p; do echo "$b $(old "$b") $(git rev-parse --verify --quiet "refs/remotes/origin/$b" || echo none)"; done <<<"$STACK"
} >"$SAVE"
undo="git checkout --detach -q && $(while IFS='|' read -r b p; do printf 'git branch -f %s %s && ' "$b" "$(old "$b" | cut -c1-12)"; done <<<"$STACK")git checkout dev_11798"
echo "Saved old tips: ${SAVE#"$ROOT"/}"
echo "Undo (restores every branch exactly): $undo"

echo "==> Rebasing"
while IFS='|' read -r b p; do
  if [ "$p" = BASE ]; then oldp="$oldbase_sha"; newp="$newbase_sha"; else oldp="$(old "$p")"; newp="$(git rev-parse "refs/heads/$p")"; fi
  n="$(git rev-list --count "$oldp..$(old "$b")")"
  printf '%-10s %2s commits onto %-10s ' "$b" "$n" "${p/BASE/$NEWBASE}"
  if ! git rebase -q --autostash --onto "$newp" "$oldp" "$b" >/tmp/rebase-$b.log 2>&1; then
    echo "CONFLICT"; cat /tmp/rebase-$b.log
    die "Rebase of $b stopped. To give up and restore everything: git rebase --abort && $undo"
  fi
  echo "-> $(git rev-parse --short HEAD)"
done <<<"$STACK"

echo "==> Checking each branch's own changes are unchanged"
bad=0
pid() { git diff "$1" "$2" | git patch-id --stable | cut -d' ' -f1; }
while IFS='|' read -r b p; do
  if [ "$p" = BASE ]; then oldp="$oldbase_sha"; newp="$newbase_sha"; else oldp="$(old "$p")"; newp="$(git rev-parse "refs/heads/$p")"; fi
  if [ "$(pid "$oldp" "$(old "$b")")" = "$(pid "$newp" "refs/heads/$b")" ]; then echo "ok    $b"; else echo "DIFF  $b"; bad=1; fi
done <<<"$STACK"

git checkout -q dev_11798
rm -f .git/index.lock 2>/dev/null || true
echo
[ "$bad" = 0 ] || die "Some branches' changes differ from before (see DIFF). Check them, or undo: $undo"
echo "ALL 9 BRANCHES REBASED ONTO $NEWBASE; every branch's own changes are unchanged. Nothing pushed."
echo "Next: scripts/local-push-stack.sh ${SAVE#"$ROOT"/}"
