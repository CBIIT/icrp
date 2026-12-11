# Shared helpers for scripts that talk to dev's SQL Server through the bastion.
# Sourced after lib.sh, not run directly. Provides:
#   load_remote_env     read scripts/local-db/remote.env
#   ensure_local_mssql  make sure the local SQL Server (with SqlPackage) is running; sets CID
#   open_dev_tunnel     SSH tunnel: this Mac -> bastion [-> JUMP_HOST] -> dev SQL Server
#   sign_in_dev         get the password, sign in, set remote_ver / local_ver
#   remote_sql / local_sql "QUERY" [DATABASE]
# Passwords travel as environment variables, never on a command line.

KEYCHAIN_SERVICE=icrp-dev-mssql

load_remote_env() {
  REMOTE_ENV="$DB_DIR/remote.env"
  [ -f "$REMOTE_ENV" ] || die "Create scripts/local-db/remote.env from remote.env.example first."
  # shellcheck disable=SC1090
  . "$REMOTE_ENV"
  local v
  for v in BASTION REMOTE_MSSQL_HOST REMOTE_MSSQL_PORT REMOTE_MSSQL_USER TUNNEL_PORT; do
    [ -n "${!v:-}" ] || die "$v is not set in scripts/local-db/remote.env"
  done
}

ensure_local_mssql() {
  require_docker
  load_env
  step "Checking the local SQL Server"
  if [ -z "$(dc ps --status running -q mssql 2>/dev/null)" ] ||
    ! dc exec -T mssql test -x /opt/sqlpackage/sqlpackage 2>/dev/null; then
    echo "The local SQL Server isn't running, or its image predates SqlPackage. Running local-db-setup.sh first."
    "$SCRIPT_DIR/local-db-setup.sh"
  fi
  CID="$(dc ps -q mssql)"
  echo "Local SQL Server: running, SqlPackage installed"
}

remote_sql() { docker exec -e SQLQ_SERVER -e SQLQ_USER -e SQLQ_PASSWORD "$CID" sqlq -l 15 -h -1 -W -b ${2:+-d "$2"} -Q "SET NOCOUNT ON; $1"; }
local_sql() { docker exec "$CID" sqlq -h -1 -W -b ${2:+-d "$2"} -Q "SET NOCOUNT ON; $1"; }

# On exit (normal, error or Ctrl-C): stop any SqlPackage still running in the container,
# because 'docker exec' doesn't pass Ctrl-C through, then close the SSH tunnel.
tunnel_cleanup() {
  if [ -n "${CID:-}" ]; then
    # shellcheck disable=SC2016
    docker exec "$CID" bash -c 'for d in /proc/[0-9]*; do p=${d#/proc/}; [ "$p" = "$$" ] && continue;
      c=$(tr "\0" " " <"$d/cmdline" 2>/dev/null); case "$c" in *"/opt/sqlpackage/sqlpackage "*) kill "$p" 2>/dev/null ;; esac; done; true' >/dev/null 2>&1 || true
  fi
  if [ -n "${SOCK:-}" ]; then ssh -S "$SOCK" -O exit "$BASTION" >/dev/null 2>&1 || true; fi
}

# open_bastion: one shared SSH connection to the bastion (other ssh calls reuse it via $SOCK)
open_bastion() {
  SSH_OPTS=(-o ConnectTimeout=15 -o ServerAliveInterval=30 -o ServerAliveCountMax=6)
  if [ -n "${BASTION_KEY:-}" ]; then
    if [ ! -f "$BASTION_KEY" ]; then
      local found
      found="$(find "$HOME/.ssh" "$HOME/Downloads" "$HOME/Documents" -maxdepth 3 -name "$(basename "$BASTION_KEY")" 2>/dev/null | head -1 || true)"
      [ -n "$found" ] || die "Bastion key not found at $BASTION_KEY. Fix BASTION_KEY in scripts/local-db/remote.env."
      echo "Using the bastion key at $found (set BASTION_KEY in remote.env to skip this search)."
      BASTION_KEY="$found"
    fi
    case "$(stat -f %Lp "$BASTION_KEY" 2>/dev/null || stat -c %a "$BASTION_KEY")" in
      400 | 600) ;;
      *) echo "Restricting the key's permissions to 400 (ssh refuses keys others can read)."; chmod 400 "$BASTION_KEY" ;;
    esac
    SSH_OPTS+=(-i "$BASTION_KEY" -o IdentitiesOnly=yes)
  fi
  SOCK="$(mktemp -u /tmp/icrp-tunnel.XXXXXX)"
  trap tunnel_cleanup EXIT

  echo "Connecting to the bastion ($BASTION)..."
  ssh -n "${SSH_OPTS[@]}" -f -N -M -S "$SOCK" "$BASTION" ||
    die "Couldn't connect to the bastion. Check you're on the NIH network or VPN, and that BASTION_KEY is right."
}

open_dev_tunnel() {
  step "Opening the SSH tunnel"
  if lsof -nP -iTCP:"$TUNNEL_PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    die "Local port $TUNNEL_PORT is in use. Close whatever is using it, or change TUNNEL_PORT in remote.env."
  fi
  open_bastion
  if ssh -S "$SOCK" "$BASTION" "timeout 5 bash -c '</dev/tcp/$REMOTE_MSSQL_HOST/$REMOTE_MSSQL_PORT'" 2>/dev/null; then
    echo "The bastion can reach dev's SQL Server: tunnelling straight through it."
    ssh -S "$SOCK" -O forward -L "127.0.0.1:$TUNNEL_PORT:$REMOTE_MSSQL_HOST:$REMOTE_MSSQL_PORT" "$BASTION"
  else
    [ -n "${JUMP_HOST:-}" ] || die "The bastion can't reach dev's SQL Server, and JUMP_HOST isn't set in remote.env."
    echo "The bastion can't reach dev's SQL Server directly: hopping through $JUMP_HOST."
    echo "Checking that $JUMP_HOST can reach it..."
    ssh -S "$SOCK" "$BASTION" \
      "ssh -o BatchMode=yes -o ConnectTimeout=10 $JUMP_HOST \"timeout 5 bash -c '</dev/tcp/$REMOTE_MSSQL_HOST/$REMOTE_MSSQL_PORT'\"" ||
      die "$JUMP_HOST can't reach dev's SQL Server, or 'ssh $JUMP_HOST' from the bastion failed. Try 'ssh $JUMP_HOST' on the bastion by hand."
    local hop_port hop_up=0
    hop_port=$((20000 + RANDOM % 10000))
    ssh -S "$SOCK" -O forward -L "127.0.0.1:$TUNNEL_PORT:127.0.0.1:$hop_port" "$BASTION"
    ssh -S "$SOCK" -f "$BASTION" \
      "ssh -N -o BatchMode=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -L 127.0.0.1:$hop_port:$REMOTE_MSSQL_HOST:$REMOTE_MSSQL_PORT $JUMP_HOST"
    for _ in $(seq 1 15); do
      if ssh -S "$SOCK" "$BASTION" "timeout 2 bash -c '</dev/tcp/127.0.0.1/$hop_port'" 2>/dev/null; then hop_up=1; break; fi
      sleep 1
    done
    [ "$hop_up" = 1 ] || die "The hop through $JUMP_HOST didn't start on the bastion (port $hop_port never opened)."
    echo "Hop through $JUMP_HOST: up"
  fi

  # Docker containers reach this Mac's 127.0.0.1 through host.docker.internal
  docker exec "$CID" timeout 5 bash -c "</dev/tcp/host.docker.internal/$TUNNEL_PORT" 2>/dev/null ||
    die "The local SQL Server container can't reach the tunnel on this Mac (host.docker.internal:$TUNNEL_PORT). The tunnel itself is fine; Docker Desktop isn't passing the connection through."
  echo "Tunnel: open, and reachable from the local SQL Server container"
}

# Major version, full version and edition; works on any SQL Server version
VERSION_SQL="DECLARE @v nvarchar(128) = CAST(SERVERPROPERTY('ProductVersion') AS nvarchar(128)); SELECT LEFT(@v, CHARINDEX(N'.', @v) - 1) + N' ' + @v + N' ' + CAST(SERVERPROPERTY('Edition') AS nvarchar(128))"

sign_in_dev() {
  step "Signing in to dev's SQL Server as $REMOTE_MSSQL_USER"
  local from_keychain=0 out="" attempt
  if [ -n "${ICRP_REMOTE_MSSQL_PASSWORD:-}" ]; then
    SQLQ_PASSWORD="$ICRP_REMOTE_MSSQL_PASSWORD"
  elif SQLQ_PASSWORD="$(security find-generic-password -s "$KEYCHAIN_SERVICE" -a "$REMOTE_MSSQL_USER" -w 2>/dev/null)"; then
    from_keychain=1
    echo "Using the password saved in your Keychain ($KEYCHAIN_SERVICE / $REMOTE_MSSQL_USER)."
  else
    echo "Enter the password for $REMOTE_MSSQL_USER. It isn't stored or shown."
    if [ "$REMOTE_MSSQL_USER" = "icrp_app" ]; then
      echo "(It's the 'password' value in the \$config['icrp_database'] block of settings.php on the dev server.)"
    fi
    read -r -s -p "Password: " SQLQ_PASSWORD
    echo
  fi
  [ -n "$SQLQ_PASSWORD" ] || die "No password given."
  export SQLQ_PASSWORD SQLQ_USER="$REMOTE_MSSQL_USER" SQLQ_SERVER="host.docker.internal,$TUNNEL_PORT"

  # Never retry a failed login (account lockout) or a SQL error; retry network errors a few times.
  remote_ver=""
  for attempt in 1 2 3 4 5; do
    echo "Connecting (attempt $attempt of 5)..."
    if out="$(remote_sql "$VERSION_SQL" 2>&1)"; then
      remote_ver="$out"
      break
    fi
    case "$out" in
      *"Login failed"*)
        [ "$from_keychain" = 1 ] &&
          die "Login failed with the Keychain password. Remove it with: security delete-generic-password -s $KEYCHAIN_SERVICE -a $REMOTE_MSSQL_USER"
        die "Login failed for $REMOTE_MSSQL_USER: wrong password, or a different login is needed (REMOTE_MSSQL_USER)." ;;
      *"TCP Provider"* | *"Login timeout"* | *"network-related"* | *"Communication link"*) sleep 2 ;;
      *) die "Signed in to dev's SQL Server, but the version query failed: $out" ;;
    esac
  done
  [ -n "$remote_ver" ] || die "The tunnel is open but SQL Server didn't answer through it. Last error: $out"
  local_ver="$(local_sql "$VERSION_SQL")"
  echo "Dev:   SQL Server ${remote_ver#* }"
  echo "Local: SQL Server ${local_ver#* }"
}

# ---------------------------------------------------------------------------------------------
# Running things on the dev server (JUMP_HOST) through the bastion's SSH connection.

# Re-open the bastion connection if it dropped. -n: never swallow a script piped to on_dev.
ensure_master() {
  ssh -S "$SOCK" -O check "$BASTION" >/dev/null 2>&1 && return 0
  echo "  (reconnecting to the bastion...)" >&2
  ssh -n "${SSH_OPTS[@]}" -f -N -M -S "$SOCK" "$BASTION"
}

# on_dev: run the bash script on stdin on the dev server; its stdout comes back unchanged.
on_dev() {
  ensure_master || return 1
  ssh -S "$SOCK" "$BASTION" "ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 $JUMP_HOST bash -s"
}

CHUNK_MB=64

IFS= read -r -d '' REMOTE_START <<'REMOTE' || true
set -eu
DIR="$HOME/icrp-export"
mkdir -p "$DIR"
cd "$DIR"
SP="$DIR/sqlpackage/sqlpackage"
if [ ! -x "$SP" ]; then
  echo "Installing SqlPackage in ~/icrp-export on the dev server (one time, about 100 MB)..."
  curl -fsSL -o sqlpackage.zip https://aka.ms/sqlpackage-linux
  rm -rf sqlpackage
  mkdir sqlpackage
  if command -v unzip >/dev/null 2>&1; then unzip -q sqlpackage.zip -d sqlpackage; else python3 -m zipfile -e sqlpackage.zip sqlpackage; fi
  chmod +x "$SP"
  rm -f sqlpackage.zip
fi
if [ -f export.pid ] && kill -0 "$(cat export.pid)" 2>/dev/null; then
  echo "ERROR: an export is already running on the dev server (pid $(cat export.pid))."
  exit 3
fi
avail_mb=$(( $(df -Pk "$DIR" | awk 'NR == 2 {print $4}') / 1024 ))
if [ "$DB_MB" -gt 0 ] && [ "$avail_mb" -lt "$DB_MB" ]; then
  echo "ERROR: only ${avail_mb} MB free for ~/icrp-export on the dev server; the database is ${DB_MB} MB."
  exit 4
fi
rm -f "$NAME" export.log export.status
# SqlPackage's SQL client needs the ICU library (it refuses .NET's "invariant" fallback)
icu=0
for f in /usr/lib64/libicuuc.so.* /usr/lib/libicuuc.so.* /usr/lib/x86_64-linux-gnu/libicuuc.so.*; do
  if [ -e "$f" ]; then icu=1; fi
done
if [ "$icu" != 1 ]; then
  echo "ERROR: the dev server doesn't have the ICU library that SqlPackage needs."
  echo "Install it once on the dev server with:  sudo dnf install -y libicu"
  exit 5
fi
export P SP NAME DB HOST PORT LOGIN ACTION
# ACTION=Export: .bacpac with design and data.  ACTION=Extract: .dacpac with the design only.
nohup nice -n 10 bash -c 'if [ "$ACTION" = Extract ]; then
    "$SP" /Action:Extract "/SourceServerName:$HOST,$PORT" "/SourceDatabaseName:$DB" \
      "/SourceUser:$LOGIN" "/SourcePassword:$P" /SourceEncryptConnection:True /SourceTrustServerCertificate:True \
      "/TargetFile:$PWD/$NAME" /p:VerifyExtraction=False
  else
    "$SP" /Action:Export "/SourceServerName:$HOST,$PORT" "/SourceDatabaseName:$DB" \
      "/SourceUser:$LOGIN" "/SourcePassword:$P" /SourceEncryptConnection:True /SourceTrustServerCertificate:True \
      "/TargetFile:$PWD/$NAME" /p:VerifyFullTextDocumentTypesSupported=False /p:VerifyExtraction=False
  fi
  echo $? > export.status' >export.log 2>&1 </dev/null &
echo $! > export.pid
echo "$ACTION started on the dev server (pid $!)."
REMOTE

IFS= read -r -d '' REMOTE_POLL <<'REMOTE' || true
cd "$HOME/icrp-export" 2>/dev/null || { echo "STATE missing"; exit 0; }
if [ -f export.status ]; then echo "STATE done $(cat export.status)"
elif [ -f export.pid ] && kill -0 "$(cat export.pid)" 2>/dev/null; then echo "STATE running"
else echo "STATE died"; fi
tail -n 1 export.log 2>/dev/null | tr -d '\r' | cut -c1-160
REMOTE

IFS= read -r -d '' REMOTE_SUMS <<'REMOTE' || true
cd "$HOME/icrp-export"
size=$(stat -c %s "$NAME")
n=$(( (size + CHUNK_MB * 1048576 - 1) / (CHUNK_MB * 1048576) ))
echo "SIZE $size $n"
i=0
while [ "$i" -lt "$n" ]; do
  echo "CHUNK $i $(dd if="$NAME" bs=1048576 skip=$((i * CHUNK_MB)) count="$CHUNK_MB" status=none | sha256sum | cut -d' ' -f1)"
  i=$((i + 1))
done
echo "FULL $(sha256sum "$NAME" | cut -d' ' -f1)"
REMOTE

# export_bacpac_via_server DATABASE FILE_NAME DB_SIZE_MB [ACTION]
# Runs SqlPackage ON the dev server (it reaches the database directly, no tunnel), as a background
# job that a dropped SSH session can't kill, then copies the file to import/ in checksummed
# chunks. Only the compressed file crosses the bastion, one chunk at a time.
# ACTION: Export (default; .bacpac, design + data) or Extract (.dacpac, design only).
export_bacpac_via_server() {
  local db=$1 name=$2 db_mb=${3:-0} action=${4:-Export} vars secret out state line last="" fails=0
  local size n full i attempt ok expected sums_out dest part
  [ -n "${JUMP_HOST:-}" ] || die "--via-server needs JUMP_HOST in remote.env."
  case "$db_mb" in '' | *[!0-9]*) db_mb=0 ;; esac
  vars="$(printf 'NAME=%q CHUNK_MB=%q ACTION=%q' "$name" "$CHUNK_MB" "$action")"
  # The password travels inside the script on stdin, never on a command line here or on the bastion.
  # On the dev server SqlPackage takes it as an argument, so it shows in 'ps' there while it runs.
  secret="$(printf 'DB=%q HOST=%q PORT=%q LOGIN=%q P=%q DB_MB=%q' \
    "$db" "$REMOTE_MSSQL_HOST" "$REMOTE_MSSQL_PORT" "$REMOTE_MSSQL_USER" "$SQLQ_PASSWORD" "$db_mb")"

  echo "Starting the export on $JUMP_HOST, which reaches the database directly..."
  printf '%s\n%s\n%s\n' "$vars" "$secret" "$REMOTE_START" | on_dev || {
    echo "Couldn't start the export on the dev server (see above)." >&2
    return 1
  }

  echo "Waiting for it to finish (progress every 20 seconds; Ctrl-C here doesn't stop it on the server)..."
  while :; do
    sleep 20
    if ! out="$(printf '%s\n' "$REMOTE_POLL" | on_dev 2>/dev/null)"; then
      fails=$((fails + 1))
      [ "$fails" -lt 30 ] || { echo "Lost touch with the dev server for 10 minutes. The export may still be running in ~/icrp-export there." >&2; return 1; }
      echo "  (couldn't reach the dev server this time; the export keeps running there)"
      continue
    fi
    fails=0
    state="$(printf '%s\n' "$out" | sed -n 1p)"
    line="$(printf '%s\n' "$out" | sed -n 2p)"
    if [ -n "$line" ] && [ "$line" != "$last" ]; then echo "  $line"; last="$line"; fi
    case "$state" in
      "STATE running") ;;
      "STATE done 0") break ;;
      *)
        echo "The export on the dev server stopped ($state). The end of its log:" >&2
        printf '%s\n' 'tail -n 15 "$HOME/icrp-export/export.log"' | on_dev >&2 || true
        return 1 ;;
    esac
  done

  echo "Export finished on the dev server."
  copy_back_from_dev "$name" || return 1
  printf '%s\n%s\n' "$vars" 'cd "$HOME/icrp-export" && rm -f export.log export.status export.pid' | on_dev || true
  echo "Removed the export files from the dev server (SqlPackage stays in ~/icrp-export for next time)."
}

# copy_back_from_dev FILE_NAME
# Copies ~/icrp-export/FILE_NAME from the dev server to scripts/local-db/import/ in checksummed
# CHUNK_MB chunks (each retried up to 3 times), verifies the whole file, then deletes the copy on
# the dev server. Only one chunk crosses the bastion at a time.
copy_back_from_dev() {
  local name=$1 vars size n full i attempt ok expected sums_out dest part
  vars="$(printf 'NAME=%q CHUNK_MB=%q' "$name" "$CHUNK_MB")"
  echo "Checksumming $name on the dev server in ${CHUNK_MB} MB chunks..."
  sums_out="$(printf '%s\n%s\n' "$vars" "$REMOTE_SUMS" | on_dev)" || { echo "Couldn't checksum the file on the dev server." >&2; return 1; }
  size="$(printf '%s\n' "$sums_out" | awk '$1 == "SIZE" {print $2}')"
  n="$(printf '%s\n' "$sums_out" | awk '$1 == "SIZE" {print $3}')"
  full="$(printf '%s\n' "$sums_out" | awk '$1 == "FULL" {print $2}')"
  [ -n "$n" ] && [ -n "$full" ] || { echo "Unexpected checksum output from the dev server." >&2; return 1; }
  echo "The file is $((size / 1048576)) MB: copying it in $n chunks."
  dest="$DB_DIR/import/$name.partial"
  part="$DB_DIR/import/.chunk"
  : >"$dest"
  i=0
  while [ "$i" -lt "$n" ]; do
    expected="$(printf '%s\n' "$sums_out" | awk -v i="$i" '$1 == "CHUNK" && $2 == i {print $3}')"
    ok=0
    for attempt in 1 2 3 4; do
      if printf '%s\n%s\n' "$vars" \
        "dd if=\"\$HOME/icrp-export/\$NAME\" bs=1048576 skip=$((i * CHUNK_MB)) count=$CHUNK_MB status=none" |
        on_dev >"$part" 2>/dev/null &&
        [ "$(shasum -a 256 "$part" | cut -d' ' -f1)" = "$expected" ]; then
        ok=1
        break
      fi
      [ "$attempt" -lt 4 ] || break
      echo "  chunk $((i + 1)) of $n didn't arrive intact; retry $attempt of 3..."
      sleep 5
    done
    [ "$ok" = 1 ] || { echo "Chunk $((i + 1)) of $n failed 4 times." >&2; rm -f "$part" "$dest"; return 1; }
    cat "$part" >>"$dest"
    echo "  copied chunk $((i + 1)) of $n"
    i=$((i + 1))
    sleep 1   # go easy on the shared bastion
  done
  rm -f "$part"
  [ "$(shasum -a 256 "$dest" | cut -d' ' -f1)" = "$full" ] ||
    { echo "The copied file's checksum doesn't match the original." >&2; rm -f "$dest"; return 1; }
  mv "$dest" "$DB_DIR/import/$name"
  echo "Copied and verified: scripts/local-db/import/$name"
  printf '%s\n%s\n' "$vars" 'rm -f "$HOME/icrp-export/$NAME"' | on_dev || true
}
