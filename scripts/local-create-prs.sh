#!/usr/bin/env bash
# Open (or update) the stacked PRs for epic NCIATWP-11791 in CBIIT/icrp, reviewer xiaoyao00, and print their URLs.
# Each PR's base is the previous branch, so it shows only its own ticket's changes; after a base PR is merged,
# switch the next PR's base to dev (gh pr edit <branch> --base dev). PR texts: docs/pr-<branch>.local.md.
# Safe to re-run: an existing PR gets its title and description refreshed instead of a duplicate.
#
# Usage: scripts/local-create-prs.sh | tee /dev/tty | pbcopy      (the URLs end up on the clipboard)
set -euo pipefail
REPO=CBIIT/icrp
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REVIEWER=xiaoyao00

# head|base|title
PRS="dev_11792|dev|NCIATWP-11922, NCIATWP-11792: Add project status; hide inactive projects from the public Search page
dev_11793|dev_11792|NCIATWP-11793: Hide inactive projects from the ICRP Map page
dev_11796|dev_11792|NCIATWP-11796: Let ICRP Managers search for Active or Inactive projects
dev_11892|dev_11796|NCIATWP-11892: Let ICRP Managers search by ProjectFundingID
dev_11800|dev_11892|NCIATWP-11800: Let ICRP Managers inactivate projects from the Search page
dev_11795|dev_11800|NCIATWP-11795: Let ICRP Managers re-activate inactive projects from the Search page"

login="$(gh api user -q .login 2>/dev/null || true)"
[ "$login" = "matthew-mariano-nih" ] || { echo "gh is signed in as '$login', expected matthew-mariano-nih. Stopping." >&2; exit 1; }

echo "$PRS" | while IFS='|' read -r head base title; do
  body="$ROOT/docs/pr-$head.local.md"
  [ -f "$body" ] || { echo "Missing $body" >&2; exit 1; }
  if url="$(gh pr view "$head" --repo "$REPO" --json url,state -q 'select(.state=="OPEN") | .url' 2>/dev/null)" && [ -n "$url" ]; then
    gh pr edit "$head" --repo "$REPO" --title "$title" --body-file "$body" >/dev/null
    gh pr edit "$head" --repo "$REPO" --add-reviewer "$REVIEWER" >/dev/null 2>&1 || true
    echo "$title  (updated)  $url"
  else
    url="$(gh pr create --repo "$REPO" --base "$base" --head "$head" --title "$title" --body-file "$body" --reviewer "$REVIEWER")"
    echo "$title  $url"
  fi
done

echo
echo "Reviewers:"
echo "$PRS" | while IFS='|' read -r head base title; do
  echo "  $head -> $(gh pr view "$head" --repo "$REPO" --json reviewRequests,baseRefName -q '"base " + .baseRefName + ", reviewers: " + ([.reviewRequests[].login] | join(","))')"
done
