#!/usr/bin/env bash
# Build the Project Details React bundle (modules/custom/db_project_view/src/assets/js/main.projectview.js) on this Mac.
#
# The workspace (modules/custom/db_project_view/src/project-view-component: Create React App 0.8.5, React 15) has no
# lockfile and no pinned Node version. This pins Node 10 (react-scripts 0.8.5 needs Node >= 4, and Node 12+ breaks the
# old graceful-fs in its dependency tree) and adds this Mac's CA certificates so npm works behind NIH's HTTPS
# inspection. Only main.projectview.js is copied back; the CSS isn't changed by this work. The package-lock.json that
# npm resolved is saved to scripts/local-site/build-projectview/out/ for reference.
#
# Usage: scripts/local-build-projectview.sh        (override the image with PROJECTVIEW_NODE_IMAGE=...)
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

require_docker
NODE_IMAGE="${PROJECTVIEW_NODE_IMAGE:-node:10.24.1-buster-slim}"
SRC="$REPO_ROOT/modules/custom/db_project_view/src/project-view-component"
OUT_JS="$REPO_ROOT/modules/custom/db_project_view/src/assets/js/main.projectview.js"
B="$SCRIPT_DIR/local-site/build-projectview"     # git-excluded (scripts/local-site/)

step "Preparing the build context ($NODE_IMAGE)"
rm -rf "$B/context" "$B/out"
mkdir -p "$B/context" "$B/out"
collect_ca_certs "$B/context/certs"
cp -R "$SRC/package.json" "$SRC/public" "$SRC/src" "$B/context/"
{
  echo "FROM $NODE_IMAGE"
  echo "COPY certs/ /usr/local/share/local-ca/"
  echo "RUN cat /usr/local/share/local-ca/*.crt > /usr/local/share/local-ca/bundle.pem 2>/dev/null || true"
  echo "ENV NODE_EXTRA_CA_CERTS=/usr/local/share/local-ca/bundle.pem"
  echo "WORKDIR /app"
  echo "COPY package.json ./"
  echo "RUN npm install --no-audit --no-fund --loglevel=error"
  echo "COPY public ./public"
  echo "COPY src ./src"
  echo "RUN npm run build && ls -l build/static/js"
  echo 'CMD ["sh", "-c", "cp build/static/js/main.*.js /out/main.projectview.js && cp package-lock.json /out/package-lock.json"]'
} >"$B/context/Dockerfile"

step "Building (npm install + react-scripts build; a few minutes under emulation)"
docker build --platform linux/amd64 -t icrp-local/projectview-build --progress plain "$B/context"

step "Copying the bundle into modules/custom/db_project_view/src/assets/js"
docker run --platform linux/amd64 --rm -v "$B/out:/out" icrp-local/projectview-build
[ -s "$B/out/main.projectview.js" ] || die "The build produced no main.projectview.js."
cp "$B/out/main.projectview.js" "$OUT_JS"
git -C "$REPO_ROOT" diff --stat -- "$OUT_JS" || true

# Drupal serves an aggregated copy of the JS and only rebuilds it on a cache clear
if docker ps --format '{{.Names}}' | grep -qx icrp-local-site; then
  step "Clearing Drupal's caches so the site serves the new bundle"
  docker exec --user icrp icrp-local-site /var/www/html/vendor/bin/drush --uri=http://localhost:8000 cr 2>&1 | grep -v '^ \[notice\]' || true
fi
