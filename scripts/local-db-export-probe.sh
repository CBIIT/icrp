#!/usr/bin/env bash
# LOCAL only. Why does the Search page's export fail? Runs the four procedures the export calls
# (GetProjectExportsBySearchID, GetProjectCSOsBySearchID, GetProjectCancerTypesBySearchID, GetProjectCollaboratorsBysearchID)
# in both the committed (origin/dev) version, created as *__dev, and the working-tree version, on the same search.
# Each run's result rows are discarded inside the container; the script records time, tempdb space allocated, and any error.
# Results: scripts/local-db/import/export-probe.txt
#
# Usage: scripts/local-db-export-probe.sh [narrow] [full]     (default: both; "full" = the empty search, SearchID 0)
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"

require_docker
load_env
[ -n "$(dc ps --status running -q mssql 2>/dev/null)" ] || die "The local SQL Server isn't running. Start it with scripts/local-db-setup.sh."

KINDS="${*:-narrow full}"
OUT="$DB_DIR/import/export-probe.txt"
PROCS="GetProjectExportsBySearchID GetProjectCSOsBySearchID GetProjectCancerTypesBySearchID GetProjectCollaboratorsBysearchID"
q() { dc exec -T mssql sqlq -d icrp_data -h -1 -W -b -Q "SET NOCOUNT ON; $1" </dev/null; }

cleanup() {
  q "DROP PROCEDURE IF EXISTS dbo.GetProjectExportsBySearchID__dev, dbo.GetProjectCSOsBySearchID__dev,
     dbo.GetProjectCancerTypesBySearchID__dev, dbo.GetProjectCollaboratorsBysearchID__dev;" >/dev/null 2>&1 || true
}
trap cleanup EXIT

step "tempdb limits and free disk"
q "SELECT CAST(name AS VARCHAR(10)) AS f, CASE max_size WHEN -1 THEN 'unlimited' ELSE CAST(max_size / 128 AS VARCHAR(10)) + ' MB' END AS max_size
   FROM sys.master_files WHERE database_id = 2;"
dc exec -T mssql df -h /var/opt/mssql </dev/null | tail -1

step "Creating the committed versions as *__dev"
"$SCRIPT_DIR/local-db-apply-sql.sh" icrp_data "$DB_DIR/queries/export-probe-create.sql" </dev/null | grep '^Created' || true

# probe LABEL SEARCH_ID PROC VERSION(dev|new)
probe() {
  local label=$1 sid=$2 proc=$3 ver=$4 name extra start secs result mb err errf
  name="$proc"; [ "$ver" = dev ] && name="${proc}__dev"
  extra=""
  [ "$proc" = GetProjectExportsBySearchID ] && extra=", @IncludeAbstract = 0, @SiteURL = 'http://localhost:8000/project/', @Year = @y"
  errf="$(mktemp)"
  start=$(date +%s)
  if dc exec -T mssql sqlq -d icrp_data -b -r1 -h -1 -W -o /dev/null -i /dev/stdin 2>"$errf" <<EOF
SET NOCOUNT ON;
DECLARE @y SMALLINT = (SELECT MAX(Year) FROM CurrencyRate);
EXEC dbo.$name @SearchID = $sid$extra;
GO
DECLARE @mb INT = (SELECT (SUM(user_objects_alloc_page_count) + SUM(internal_objects_alloc_page_count)) / 128
	FROM sys.dm_db_session_space_usage WHERE session_id = @@SPID);
RAISERROR('TEMPDB_MB=%d', 10, 1, @mb) WITH NOWAIT;
GO
EOF
  then result=ok; else result=FAILED; fi
  secs=$(( $(date +%s) - start ))
  mb="$(grep -o 'TEMPDB_MB=[0-9]*' "$errf" | cut -d= -f2 | tail -1 || true)"
  err="$(grep -v 'TEMPDB_MB=' "$errf" | grep -v '^\s*$' | tail -1 | cut -c1-110 || true)"
  printf '%-7s %-36s %-4s %-7s %5ss  tempdb %7s MB  %s\n' "$label" "$proc" "$ver" "$result" "$secs" "${mb:-?}" "$err" | tee -a "$OUT"
  rm -f "$errf"
}

{ echo; echo "=== export probe $(date '+%Y-%m-%d %H:%M')  branch $(git -C "$REPO_ROOT" branch --show-current 2>/dev/null)"; } >>"$OUT"
for kind in $KINDS; do
  case "$kind" in
    narrow)
      sid="$(q "DECLARE @sid INT, @n INT; EXEC dbo.GetProjectsByCriteria @awardCode = 'CA1537', @searchCriteriaID = @sid OUTPUT, @ResultCount = @n OUTPUT; SELECT CONCAT('SID=', @sid);" | grep '^SID=' | cut -d= -f2)"
      [ -n "$sid" ] || die "Couldn't create the narrow search."
      step "Narrow search: Award Code CA1537 (SearchID $sid)"
      ;;
    full) sid=0; step "Full search: no filters (SearchID 0). Each run can take minutes; a run that hits the tempdb cap fails with Msg 1101/1105." ;;
    *) die "Unknown kind '$kind' (use narrow and/or full)" ;;
  esac
  for p in $PROCS; do
    probe "$kind" "$sid" "$p" new
    probe "$kind" "$sid" "$p" dev
  done
done
step "Done. Results appended to scripts/local-db/import/export-probe.txt (comparison procedures dropped)"
