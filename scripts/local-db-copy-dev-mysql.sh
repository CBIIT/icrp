#!/usr/bin/env bash
# Copy dev's Drupal database (MySQL icrp_dev on RDS) into the local MySQL container.
#
# How it works (nothing on dev is changed; the bastion only carries the compressed file):
#   1. On the dev server, asks the running site for its Drupal database settings (with drush;
#      the password is never shown), then runs mysqldump in a throwaway MySQL container there.
#      It dumps every table's structure, and the data of all tables except caches, sessions and
#      logs, which Drupal rebuilds on its own. The dump is gzip-compressed.
#   2. Copies the file back to scripts/local-db/import/ in checksummed chunks, like the
#      --via-server SQL Server copy, and deletes it from the dev server.
#   3. Loads it into the local MySQL database (MYSQL_DATABASE in local-db/.env, normally "icrp").
#
# Usage: scripts/local-db-copy-dev-mysql.sh [--replace] [--reuse]
#   --replace   overwrite the LOCAL Drupal database if it already has tables
#   --reuse     load the newest icrp_dev-*.sql.gz already in import/ instead of dumping again
#
# Needs: local-db-setup.sh run once, and scripts/local-db/remote.env (BASTION, BASTION_KEY, JUMP_HOST).
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
# shellcheck source=local-db/remote.sh
. "$DB_DIR/remote.sh"

REPLACE=0
REUSE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --replace) REPLACE=1 ;;
    --reuse) REUSE=1 ;;
    -h | --help) awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) die "Unknown argument '$1'. See: scripts/local-db-copy-dev-mysql.sh --help" ;;
  esac
  shift
done

IFS= read -r -d '' REMOTE_MYSQL_DUMP <<'REMOTE' || true
set -eu -o pipefail
DIR="$HOME/icrp-export"
mkdir -p "$DIR"
cd "$DIR"
echo "Reading the Drupal database settings from the running site (the password isn't shown)..."
# One marked line of base64 fields, so any PHP notices drush prints can't be mistaken for values.
php_code='$c = \Drupal\Core\Database\Database::getConnectionInfo("default")["default"];
$v = [$c["host"], !empty($c["port"]) ? (string) $c["port"] : "3306", $c["database"], $c["username"], $c["password"]];
echo "ICRPCONN ", implode(" ", array_map("base64_encode", $v)), "\n";'
conn="$(sudo docker exec --user icrp --workdir /var/www/html icrp /var/www/html/vendor/bin/drush php:eval "$php_code")"
read -r _ b1 b2 b3 b4 b5 <<<"$(grep '^ICRPCONN ' <<<"$conn" | head -1 || true)"
H="$(base64 -d <<<"${b1:-}")"
PT="$(base64 -d <<<"${b2:-}")"
DBN="$(base64 -d <<<"${b3:-}")"
U="$(base64 -d <<<"${b4:-}")"
MYSQL_PWD="$(base64 -d <<<"${b5:-}")"
export MYSQL_PWD
if [ -z "$H" ] || [ -z "$DBN" ] || [ -z "$U" ] || [ -z "$MYSQL_PWD" ]; then
  echo "ERROR: couldn't read the site's database settings."
  exit 6
fi
echo "Drupal database: $DBN"

IMG=public.ecr.aws/docker/library/mysql:8.0
sudo docker pull -q "$IMG" >/dev/null
# The password reaches the client as an environment variable, never on a command line.
client() { sudo --preserve-env=MYSQL_PWD docker run --rm -e MYSQL_PWD "$IMG" "$@"; }

skip="$(client mysql -h "$H" -P "$PT" -u "$U" -N -e "SELECT table_name FROM information_schema.tables
  WHERE table_schema = '$DBN' AND (table_name LIKE 'cache%' OR table_name IN ('sessions', 'watchdog', 'flood', 'semaphore'))")"
ignore=()
for t in $skip; do ignore+=("--ignore-table=$DBN.$t"); done
opts=(-h "$H" -P "$PT" -u "$U" --single-transaction --quick --no-tablespaces --set-gtid-purged=OFF --column-statistics=0)

echo "Dumping the structure of every table..."
client mysqldump "${opts[@]}" --no-data "$DBN" | gzip >"$NAME.part"
echo "Dumping the data (skipping $(wc -w <<<"$skip") cache, session and log tables)..."
client mysqldump "${opts[@]}" --no-create-info "${ignore[@]}" "$DBN" | gzip >>"$NAME.part"
mv "$NAME.part" "$NAME"
echo "Dump ready on the dev server: $(du -h "$NAME" | cut -f1) compressed."
REMOTE

load_remote_env
[ -n "${JUMP_HOST:-}" ] || die "Set JUMP_HOST (the dev server's SSH name on the bastion) in remote.env."
require_docker
load_env

step "Checking the local MySQL"
if [ -z "$(dc ps --status running -q mysql 2>/dev/null)" ]; then
  echo "The local MySQL isn't running; starting it with local-db-setup.sh."
  "$SCRIPT_DIR/local-db-setup.sh"
fi
# shellcheck disable=SC2016
my() { dc exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot "$@"' sh "$@"; }
tables_now="$(my -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$MYSQL_DATABASE'")"
if [ "$tables_now" != "0" ] && [ "$REPLACE" != 1 ]; then
  die "The local '$MYSQL_DATABASE' database already has $tables_now tables. Re-run with --replace to overwrite it (local only)."
fi
echo "Local MySQL: running; '$MYSQL_DATABASE' has $tables_now tables"

dump=""
if [ "$REUSE" = 1 ]; then
  while IFS= read -r f; do
    if gzip -t "$f" 2>/dev/null; then dump="$f"; break; fi
    echo "Skipping $(basename "$f"): it's incomplete. You can move it to the Trash."
  done < <(ls -t "$DB_DIR"/import/icrp_dev-*.sql.gz 2>/dev/null || true)
  [ -n "$dump" ] && echo "Reusing $(basename "$dump")"
fi

if [ -z "$dump" ]; then
  name="icrp_dev-$(date +%Y%m%d-%H%M).sql.gz"
  step "Dumping dev's Drupal database on $JUMP_HOST"
  open_bastion
  printf '%s\n%s\n' "$(printf 'NAME=%q' "$name")" "$REMOTE_MYSQL_DUMP" | on_dev ||
    die "The dump on the dev server failed (see above). Nothing was changed locally."
  step "Copying the dump to this Mac"
  copy_back_from_dev "$name" || die "Copying the dump failed. Nothing was changed locally."
  dump="$DB_DIR/import/$name"
fi
gzip -t "$dump" || die "$(basename "$dump") is damaged."

step "Loading $(basename "$dump") into the local MySQL database '$MYSQL_DATABASE'"
my -e "DROP DATABASE IF EXISTS \`$MYSQL_DATABASE\`; CREATE DATABASE \`$MYSQL_DATABASE\` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci; GRANT ALL ON \`$MYSQL_DATABASE\`.* TO '$MYSQL_USER'@'%';"
gzip -dc "$dump" | my --max_allowed_packet=256M "$MYSQL_DATABASE"

tables="$(my -N -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = '$MYSQL_DATABASE'")"
users="$(my -N -e "SELECT COUNT(*) FROM \`$MYSQL_DATABASE\`.users_field_data" 2>/dev/null || echo "?")"
nodes="$(my -N -e "SELECT COUNT(*) FROM \`$MYSQL_DATABASE\`.node_field_data" 2>/dev/null || echo "?")"
cat <<EOF

Done. Local Drupal database '$MYSQL_DATABASE': $tables tables, $users user accounts, $nodes content items.
The dump in scripts/local-db/import/ holds dev data (user accounts included): it's git-ignored,
but delete it when you no longer need it.
EOF
