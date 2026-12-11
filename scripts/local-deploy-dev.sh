#!/usr/bin/env bash
# Deploy everything finished for epic NCIATWP-11791 to the ICRP dev tier, then smoke test it.
# Default branch dev_11798 holds all the site code (11922, 11792, 11796, 11892, 11800, 11795, 11799, 11797, 11798;
# 11793 is database-only). The database changes are already on dev's SQL Server (11-19 and 12-01) and survive code
# deploys, so this deploys code only.
#
# Before deploying it checks, and stops on any problem:
#   - gh is signed in as matthew-mariano-nih;
#   - the branch on GitHub equals your local branch (push first: scripts/local-push-stack.sh);
#   - the branch contains everything on origin/dev (else rebase first: scripts/local-rebase-stack.sh), so the deploy
#     doesn't roll dev back (e.g. the 4.3.0 release's Drupal core);
#   - what the dev tier runs now: if that deploy has commits our branch lacks (someone else's work), it lists them
#     and asks before replacing it.
# Then: Deploy workflow (tier=dev) → watch it → wait for the site → scripts/local-dev-tier-status.sh as smoke test.
#
# Usage: scripts/local-deploy-dev.sh [BRANCH]          (default dev_11798)
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
REPO=CBIIT/icrp
SITE=https://icrpartnership-dev.org
BRANCH="${1:-dev_11798}"
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

[[ "$BRANCH" == dev_* ]] || die "Expected a dev_<ticket> feature branch, got '$BRANCH'."

step "Checking"
login="$(gh api user -q .login 2>/dev/null || true)"
[ "$login" = "matthew-mariano-nih" ] || die "gh is signed in as '$login', expected matthew-mariano-nih."
git fetch -q --prune origin
mine="$(git rev-parse --verify --quiet "refs/heads/$BRANCH")" || die "No local branch $BRANCH."
theirs="$(git rev-parse --verify --quiet "refs/remotes/origin/$BRANCH")" || die "$BRANCH isn't on GitHub. Push it first (scripts/local-push-stack.sh)."
[ "$mine" = "$theirs" ] || die "Local $BRANCH (${mine:0:9}) differs from GitHub (${theirs:0:9}). Push or reconcile first."
echo "OK    $BRANCH ${theirs:0:9} is on GitHub and matches your local branch"
if ! git merge-base --is-ancestor origin/dev "$theirs"; then
  echo "origin/dev has commits $BRANCH lacks:"; git log --oneline "$theirs..origin/dev" | head -15
  die "Rebase first (scripts/local-rebase-stack.sh, then scripts/local-push-stack.sh <save file>), so this deploy doesn't roll dev back."
fi
echo "OK    $BRANCH contains everything on origin/dev ($(git rev-parse --short origin/dev))"

cur="$(gh api "repos/$REPO/deployments?environment=dev&per_page=1" --jq '.[0] | [.sha, .ref, .created_at, .creator.login] | @tsv')"
IFS=$'\t' read -r csha cref cwhen cwho <<<"$cur"
echo "Now   the dev tier runs $cref ${csha:0:9} (deployed $cwhen by $cwho)"
git cat-file -e "$csha^{commit}" 2>/dev/null || git fetch -q origin "$csha" 2>/dev/null || true
if [ "$csha" = "$theirs" ]; then
  echo "NOTE  that's already this commit; redeploying restarts the site with the same code"
elif git cat-file -e "$csha^{commit}" 2>/dev/null && ! git merge-base --is-ancestor "$csha" "$theirs"; then
  echo
  echo "WARNING: the current dev deploy ($cref, by $cwho) has commits that $BRANCH doesn't. Deploying removes them from"
  echo "the dev tier (they stay in git). Check with $cwho first if they're testing on dev:"
  git log --oneline "$theirs..$csha" | head -20
fi

echo
printf 'Deploy %s (%s) to the DEV tier? Type yes: ' "$BRANCH" "${theirs:0:9}"
read -r answer
[ "$answer" = yes ] || die "Not deployed."

step "Starting the Deploy workflow"
since="$(date -u -v-60S +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '60 seconds ago' +%Y-%m-%dT%H:%M:%SZ)"
gh workflow run deploy.yml --repo "$REPO" --ref "$BRANCH" -f tier=dev
run=""
for _ in $(seq 1 20); do
  sleep 3
  run="$(gh run list --repo "$REPO" --workflow deploy.yml --branch "$BRANCH" --event workflow_dispatch --limit 5 \
    --json databaseId,createdAt --jq "[.[] | select(.createdAt >= \"$since\")][0].databaseId // empty")"
  [ -n "$run" ] && break
done
[ -n "$run" ] || die "Couldn't find the new run. Check https://github.com/$REPO/actions/workflows/deploy.yml"
echo "Run   https://github.com/$REPO/actions/runs/$run"

step "Watching the run"
# "gh run watch" also exits non-zero when the connection to GitHub drops, so the run's own result decides, not that.
gh run watch "$run" --repo "$REPO" --interval 15 || echo "(lost the live view; checking the run's result instead)"
result=""
for _ in $(seq 1 80); do   # up to about 20 minutes
  info="$(gh run view "$run" --repo "$REPO" --json status,conclusion -q '.status + " " + .conclusion' 2>/dev/null || true)"
  case "$info" in
    "completed success") result=success; break ;;
    completed*) result="${info#completed }"; break ;;
    "") echo "  (no answer from GitHub; retrying in 15 s)" ;;
    *) echo "  run is ${info% *}; checking again in 15 s" ;;
  esac
  sleep 15
done
case "$result" in
  success) echo "Deploy run succeeded: https://github.com/$REPO/actions/runs/$run" ;;
  "") die "Couldn't get the run's result from GitHub. Check it: https://github.com/$REPO/actions/runs/$run" ;;
  *) die "The Deploy run ended with '$result': https://github.com/$REPO/actions/runs/$run" ;;
esac

step "Waiting for the dev site to answer (up to 3 minutes)"
ok=0
for _ in $(seq 1 18); do
  code="$(curl -s -m 15 -o /dev/null -w '%{http_code}' "$SITE/project/get/347" || true)"
  [ "$code" = 200 ] && { ok=1; break; }
  echo "  HTTP ${code:-none}, retrying in 10 s"; sleep 10
done
[ "$ok" = 1 ] || die "The dev site isn't answering 200 on /project/get/347 (NIH VPN?). Deploy run: https://github.com/$REPO/actions/runs/$run"

step "Smoke test"
"$ROOT/scripts/local-dev-tier-status.sh"
