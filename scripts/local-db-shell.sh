#!/usr/bin/env bash
# Open a SQL prompt in a local ICRP database container.
#
# Usage: scripts/local-db-shell.sh mssql [database]   sqlcmd as sa   (type GO after each statement)
#        scripts/local-db-shell.sh mysql [database]   mysql as root
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

require_docker
load_env

case "${1:-}" in
  mssql)
    echo "sqlcmd: end each statement with a line containing only GO. Type exit to quit."
    if [ -n "${2:-}" ]; then dc exec mssql sqlq -d "$2"; else dc exec mssql sqlq; fi
    ;;
  mysql)
    # shellcheck disable=SC2016
    dc exec mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot ${1:+"$1"}' sh "${2:-}"
    ;;
  *)
    die "Usage: scripts/local-db-shell.sh mssql|mysql [database]"
    ;;
esac
