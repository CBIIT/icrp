#!/usr/bin/env bash
# Run a .sql file on any ICRP tier's SQL Server, through the bastion, using sqlcmd inside the
# local SQL Server container. The tier-specific details live in scripts/local-db/remote-<tier>.env.
#
# Usage: scripts/local-db-run-sql-tier.sh --tier <dev|qa|stage|prod> [--user LOGIN] FILE.sql
#
#   --tier TIER    which tier to run against. Reads scripts/local-db/remote-<tier>.env
#                  (for dev it falls back to the older scripts/local-db/remote.env).
#   --user LOGIN   SQL login to run as. Default: REMOTE_MSSQL_USER from the env file.
#
# The password is asked for once and may be kept in the Keychain under service icrp-<tier>-mssql,
# so dev and qa passwords never mix. It is never shown, logged or put on a command line.
#
# Everything the run prints is saved to scripts/local-db/run-logs/, so the output can be read
# afterwards without copying it out of the terminal.
#
# Guard rails: the target tier is printed in full before anything runs and has to be confirmed by
# typing it; stage and prod additionally require typing the tier name. The env file must be
# git-ignored, because it holds host names and the repo is public.
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
# shellcheck source=local-db/remote.sh
. "$DB_DIR/remote.sh"

TIER=""
FILE=""
USER_OVERRIDE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tier) [ $# -ge 2 ] || die "--tier needs one of: dev qa stage prod"; TIER="$2"; shift ;;
    --user) [ $# -ge 2 ] || die "--user needs a login name."; USER_OVERRIDE="$2"; shift ;;
    -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    -*) die "Unknown option '$1'. See: scripts/local-db-run-sql-tier.sh --help" ;;
    *) [ -z "$FILE" ] || die "Give one .sql file."; FILE="$1" ;;
  esac
  shift
done

case "$TIER" in
  dev | qa | stage | prod) ;;
  "") die "Which tier? Use --tier dev|qa|stage|prod" ;;
  *) die "Unknown tier '$TIER'. Use dev, qa, stage or prod." ;;
esac
[ -n "$FILE" ] || die "Usage: scripts/local-db-run-sql-tier.sh --tier $TIER FILE.sql"
[ -f "$FILE" ] || die "File not found: $FILE"

# ---- the tier's target details -------------------------------------------------------------
REMOTE_ENV="$DB_DIR/remote-$TIER.env"
if [ ! -f "$REMOTE_ENV" ] && [ "$TIER" = dev ] && [ -f "$DB_DIR/remote.env" ]; then
  REMOTE_ENV="$DB_DIR/remote.env"
fi
[ -f "$REMOTE_ENV" ] || die "No target file for $TIER. Create ${REMOTE_ENV#"$REPO_ROOT"/} from remote.env.example."

# The repo is public and these files name hosts: refuse to use one git would commit.
if ! git -C "$REPO_ROOT" check-ignore -q "$REMOTE_ENV" 2>/dev/null; then
  die "${REMOTE_ENV#"$REPO_ROOT"/} is not git-ignored, and it names hosts in a public repo.
     Add it first:  echo '/${REMOTE_ENV#"$REPO_ROOT"/}' >> .git/info/exclude"
fi

# Both exclude checks happen here, before any connection: being stopped after typing a password
# and opening a tunnel wastes the operator's time for no reason.
LOG_DIR="$DB_DIR/run-logs"
# The log header names the server, so the log directory must be git-ignored too.
# Test a path INSIDE it, not the directory: the usual exclude pattern ends in a slash, which
# matches directories only, and git cannot match that against a directory that does not exist yet.
if ! git -C "$REPO_ROOT" check-ignore -q "$LOG_DIR/probe.log" 2>/dev/null; then
  die "${LOG_DIR#"$REPO_ROOT"/} is not git-ignored, and run logs name the server in a public repo.
     Add it first:  echo '/${LOG_DIR#"$REPO_ROOT"/}/' >> .git/info/exclude"
fi

# shellcheck disable=SC1090
. "$REMOTE_ENV"
if [ -n "$USER_OVERRIDE" ]; then REMOTE_MSSQL_USER="$USER_OVERRIDE"; fi
export REMOTE_MSSQL_USER
for v in BASTION REMOTE_MSSQL_HOST REMOTE_MSSQL_PORT REMOTE_MSSQL_USER TUNNEL_PORT; do
  [ -n "${!v:-}" ] || die "$v is not set in ${REMOTE_ENV#"$REPO_ROOT"/}"
done

# Keep each tier's saved password separate (remote.sh defaults this to dev).
KEYCHAIN_SERVICE="icrp-$TIER-mssql"

# ---- confirm the target --------------------------------------------------------------------
UPPER_TIER="$(printf '%s' "$TIER" | tr '[:lower:]' '[:upper:]')"
cat <<BANNER

################################################################################
#  TIER:      $UPPER_TIER
#  SERVER:    $REMOTE_MSSQL_HOST
#  LOGIN:     $REMOTE_MSSQL_USER
#  SCRIPT:    $FILE
#  VIA:       $BASTION${JUMP_HOST:+ -> $JUMP_HOST}
################################################################################
BANNER
case "$TIER" in
  stage | prod)
    echo "This is a protected tier. Type the tier name exactly to go on."
    read -r -p "Tier name: " answer
    [ "$answer" = "$TIER" ] || die "Cancelled. Nothing was run." ;;
  *)
    read -r -p "Type yes to run $(basename "$FILE") on $UPPER_TIER: " answer
    [ "$answer" = "yes" ] || die "Cancelled. Nothing was run." ;;
esac

# ---- connect and run -----------------------------------------------------------------------
ensure_local_mssql
open_dev_tunnel   # tries the bastion directly, then hops through JUMP_HOST
# The shared sign-in helper's prompts say "dev" whatever the tier is. Say the real target first,
# so nobody reads the wrong tier's settings.php for the password — on stage or prod that matters.
cat <<TIERNOTE

>>> Signing in to the $UPPER_TIER SQL Server as $REMOTE_MSSQL_USER.
>>> The next few lines say "dev"; ignore that wording. The target is $UPPER_TIER.
>>> The password is the one in settings.php on the $UPPER_TIER server${JUMP_HOST:+ ($JUMP_HOST)}.
TIERNOTE
sign_in_dev       # its wording says "dev"; the tier is the one in the banner above

# Both exclude checks already ran, before any connection was opened; just make the directory.
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/$TIER-$(basename "${FILE%.sql}")-$(date -u '+%Y%m%d-%H%M%S').log"

step "Running $(basename "$FILE") on $UPPER_TIER ($REMOTE_MSSQL_HOST)"
echo "A long script can take several minutes; leave this window open."
{
  echo "# $(date -u '+%Y-%m-%d %H:%M:%S UTC')  tier=$TIER  server=$REMOTE_MSSQL_HOST  login=$REMOTE_MSSQL_USER"
  echo "# script=$FILE"
} >"$LOG"

set +e
docker exec -i -e SQLQ_SERVER -e SQLQ_USER -e SQLQ_PASSWORD "$CID" \
  sqlq -l 30 -b -i /dev/stdin <"$FILE" 2>&1 | tee -a "$LOG"
rc=${PIPESTATUS[0]}
set -e

echo
echo "Full output saved to: ${LOG#"$REPO_ROOT"/}"
if [ "$rc" -ne 0 ]; then
  die "$(basename "$FILE") stopped with an error on $UPPER_TIER (see above). Batches before the error may already have run."
fi
echo "Ran $(basename "$FILE") on $UPPER_TIER successfully."
