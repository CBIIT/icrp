#!/usr/bin/env bash
# Build the Search and Analyze Angular bundle (modules/custom/db_search/assets) on this Mac.
# Same pinned Node 12 image and steps as modules/custom/db_search/src/build.sh, plus this Mac's CA certificates
# (NODE_EXTRA_CA_CERTS) so `npm ci` works behind NIH's HTTPS inspection. Output overwrites the committed bundle files;
# check them with `git diff --stat -- modules/custom/db_search/assets` afterwards.
#
# Usage: scripts/local-build-search.sh
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

require_docker
ORIG="$REPO_ROOT/modules/custom/db_search/src/Dockerfile"
B="$SCRIPT_DIR/local-site/build-search"     # git-excluded (scripts/local-site/)
mkdir -p "$B"

step "Collecting CA certificates"
collect_ca_certs "$B/certs"

step "Writing the build wrapper (the repo's Dockerfile with the certificates added after FROM)"
{
  sed -n '1p' "$ORIG"
  echo "COPY scripts/local-site/build-search/certs/ /usr/local/share/local-ca/"
  echo "RUN cat /usr/local/share/local-ca/*.crt > /usr/local/share/local-ca/bundle.pem 2>/dev/null || true"
  echo "ENV NODE_EXTRA_CA_CERTS=/usr/local/share/local-ca/bundle.pem"
  sed '1d' "$ORIG"
} >"$B/Dockerfile"
cat >"$B/Dockerfile.dockerignore" <<'EOF'
*
!tools/check-frontend-toolchain.cjs
!modules/custom/db_search/src/angular
modules/custom/db_search/src/angular/node_modules
modules/custom/db_search/src/angular/.angular
!scripts/local-site/build-search/certs
EOF

step "Building (npm ci + ng build --prod under Node 12; several minutes under emulation)"
docker build --platform linux/amd64 -t icrp-search-local -f "$B/Dockerfile" --progress plain "$REPO_ROOT"

step "Copying the bundle into modules/custom/db_search/assets"
docker run --platform linux/amd64 --rm -v "$REPO_ROOT/modules/custom/db_search/assets:/tmp/output" icrp-search-local

step "Changed bundle files (expect main.js; polyfills/runtime/styles unchanged means the toolchain reproduces)"
git -C "$REPO_ROOT" diff --stat -- modules/custom/db_search/assets || true

# Drupal serves an aggregated copy of the JS (sites/default/files/js) and only rebuilds it on a cache clear
if docker ps --format '{{.Names}}' | grep -qx icrp-local-site; then
  step "Clearing Drupal's caches so the site serves the new bundle"
  docker exec --user icrp icrp-local-site /var/www/html/vendor/bin/drush --uri=http://localhost:8000 cr 2>&1 | grep -v '^ \[notice\]' || true
fi
