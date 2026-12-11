#!/usr/bin/env bash
# Stop the local ICRP database containers. Data volumes are always kept.
#
# Usage: scripts/local-db-stop.sh            stop the containers
#        scripts/local-db-stop.sh --remove   remove the containers too (data volumes still kept)
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

require_docker
load_env

case "${1:-}" in
  "")       dc stop ;;
  --remove) dc down ;;
  *)        die "Unknown option '$1'. Use no option, or --remove." ;;
esac

cat <<EOF

Stopped. Data is kept in Docker volumes ${PROJECT}_mssql-data and ${PROJECT}_mysql-data.
Start again with: scripts/local-db-setup.sh
EOF
