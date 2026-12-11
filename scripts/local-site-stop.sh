#!/usr/bin/env bash
# Stop the local ICRP site container. The databases keep running (stop them with local-db-stop.sh).
# Usage: scripts/local-site-stop.sh
set -euo pipefail
if docker rm -f icrp-local-site >/dev/null 2>&1; then
  echo "Stopped the local site. Start it again with: scripts/local-site-up.sh"
else
  echo "The local site wasn't running."
fi
