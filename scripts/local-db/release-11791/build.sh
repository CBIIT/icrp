#!/usr/bin/env bash
# Build the NCIATWP-11791 database release package from the current working tree.
#
# The output is tier-agnostic: the same apply.sql and rollback.sql run on qa, stage or prod.
# Nothing here names a server, a tier or a password; the runner chooses the target.
#
#   cd ~/p/at/icrp
#   scripts/local-db/release-11791/build.sh
#
# Check out the ref you intend to release (the tier should already run that code) and re-run this;
# every generated file is stamped with the ref it came from.
#
# Apply order, and why:
#   1  back up the current definitions of the replaced procedures  (must precede any replacement)
#   2  columns on icrp_dataload       ICRP_Schema_Update_ProjectStatus.sql  (part 1 runs on BOTH databases)
#   3  columns on icrp_data           ICRP_Schema_Update_ProjectStatus.sql
#   4  SearchCriteria.ProjectStatus   ICRP_Schema_Update_SearchProjectStatus.sql  (before the procedures)
#   5  SearchCriteria.ProjectFundingIDList  ICRP_Schema_Update_SearchFundingIDs.sql  (before the procedures)
#   6  index, vwActiveProjects, RefreshSearchSummaryAllProjects  ICRP_Schema_Update_ProjectStatus_Search.sql
#   7  SetProjectStatus, SetProjectFundingStatus  ICRP_Schema_Update_ProjectStatus_Procedures.sql
#   8  the replaced procedures at the built ref
#   9  verification
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
cd "$REPO"

REL=database/MSSQL/Schema/Release
PROCS="$HERE/procs.txt"
APPLY="$HERE/apply.sql"
ROLLBACK="$HERE/rollback.sql"
BACKUP=dbo.ReleaseBackup_NCIATWP11791
TAG=NCIATWP-11791

[ -f "$PROCS" ] || { echo "Missing $PROCS" >&2; exit 1; }
for f in ICRP_Schema_Update_ProjectStatus.sql ICRP_Schema_Update_SearchProjectStatus.sql \
         ICRP_Schema_Update_SearchFundingIDs.sql ICRP_Schema_Update_ProjectStatus_Search.sql \
         ICRP_Schema_Update_ProjectStatus_Procedures.sql ICRP_Schema_Rollback_ProjectStatus.sql \
         ICRP_Schema_Rollback_ProjectStatus_Search.sql ICRP_Schema_Rollback_SearchProjectStatus.sql \
         ICRP_Schema_Rollback_SearchFundingIDs.sql; do
  [ -f "$REL/$f" ] || { echo "Missing $REL/$f" >&2; exit 1; }
done

REF="$(git rev-parse --short HEAD)"
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
DIRTY=""
git diff --quiet -- database/MSSQL/Schema/ || DIRTY="  *** WORKING TREE MODIFIED under database/MSSQL/Schema ***"
STAMP="built from $BRANCH $REF on $(date -u '+%Y-%m-%d %H:%M UTC')$DIRTY"

# The procedure names, one per line, and the same list as N'a',N'b',...
NAMES="$(grep -v '^[[:space:]]*$' "$PROCS" | tr -d '\r')"
# Every name is pasted unquoted into SQL and into a shell command line, so refuse anything that
# is not a plain identifier rather than letting it corrupt all three generated files.
BAD="$(printf '%s\n' "$NAMES" | grep -vE '^[A-Za-z][A-Za-z0-9_]*$' || true)"
[ -z "$BAD" ] || { printf 'Not a plain procedure name in %s:\n%s\n' "${PROCS#$REPO/}" "$BAD" >&2; exit 1; }
COUNT="$(printf '%s\n' "$NAMES" | wc -l | tr -d ' ')"
IN_LIST="$(printf '%s\n' "$NAMES" | sed "s/.*/N'&',/" | tr -d '\n')"
IN_LIST="${IN_LIST%,}"

banner() { printf '\n/* ======================================================================\n   %s\n   ====================================================================== */\n' "$1"; }
inline() { printf '\n/* ---------- %s ---------- */\n' "$(basename "$1")"; cat "$1"; printf '\nGO\n'; }

# ---------------------------------------------------------------- apply.sql
{
cat <<SQL
/**********************************************************************************************
  $TAG - database release, APPLY
  $STAMP
  Procedures replaced: $COUNT

  Run with:  scripts/local-db-run-sql-tier.sh --tier <tier> scripts/local-db/release-11791/apply.sql
  sqlcmd -b stops at the first error. Every step is guarded, so the whole file is safe to re-run.
  Run precheck.sql first and read its output.
**********************************************************************************************/
SET NOCOUNT ON;
GO
SQL

banner "Step 1 of 9: save the current definitions of the $COUNT procedures (rollback depends on this)"
cat <<SQL
USE icrp_data;
GO
IF OBJECT_ID(N'$BACKUP', N'U') IS NULL
CREATE TABLE $BACKUP (
	proc_name              SYSNAME        NOT NULL PRIMARY KEY,
	definition             NVARCHAR(MAX)  NULL,
	uses_ansi_nulls        BIT            NULL,
	uses_quoted_identifier BIT            NULL,
	saved_at               DATETIME       NOT NULL CONSTRAINT DF_RelBak_11791_saved DEFAULT (GETDATE()),
	release_tag            VARCHAR(40)    NOT NULL CONSTRAINT DF_RelBak_11791_tag   DEFAULT ('$TAG')
);
GO
-- The baseline is taken exactly once per server, marked by a sentinel row. A per-procedure
-- NOT EXISTS guard alone is not enough: a procedure absent at the first apply would get no
-- backup row, this run would create it, and a second run would then record the POST-release
-- definition as the baseline, quietly destroying the ability to roll back.
IF NOT EXISTS (SELECT 1 FROM $BACKUP WHERE proc_name = N'(baseline taken)')
BEGIN
	INSERT $BACKUP (proc_name, definition, uses_ansi_nulls, uses_quoted_identifier)
	SELECT p.name, m.definition, m.uses_ansi_nulls, m.uses_quoted_identifier
	FROM sys.procedures p
	JOIN sys.sql_modules m ON m.object_id = p.object_id
	WHERE SCHEMA_NAME(p.schema_id) = 'dbo'
	  AND p.name IN ($IN_LIST)
	  AND NOT EXISTS (SELECT 1 FROM $BACKUP b WHERE b.proc_name = p.name);

	INSERT $BACKUP (proc_name, definition) VALUES (N'(baseline taken)', NULL);
END
GO
PRINT '--- saved definitions now in $BACKUP:';
SELECT COUNT(*) AS saved_definitions, MIN(saved_at) AS taken_at
FROM $BACKUP WHERE proc_name <> N'(baseline taken)' AND definition IS NOT NULL;
GO
-- Refuse to replace anything unless every procedure present on this server was backed up.
DECLARE @saved INT = (SELECT COUNT(*) FROM $BACKUP
                      WHERE proc_name <> N'(baseline taken)' AND definition IS NOT NULL);
DECLARE @present INT = (SELECT COUNT(*) FROM sys.procedures
                        WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN ($IN_LIST));
IF @saved < @present
BEGIN
	RAISERROR('Backup incomplete: %d definitions saved but %d release procedures exist here. Stopping before anything is replaced.', 16, 1, @saved, @present);
	SET NOEXEC ON;
END
GO
SQL

banner "Step 2 of 9: status columns on icrp_dataload (part 1 runs on both databases)"
printf 'USE icrp_dataload;\nGO\n'
inline "$REL/ICRP_Schema_Update_ProjectStatus.sql"

banner "Step 3 of 9: status columns on icrp_data"
printf 'USE icrp_data;\nGO\n'
inline "$REL/ICRP_Schema_Update_ProjectStatus.sql"

banner "Step 4 of 9: SearchCriteria.ProjectStatus"
inline "$REL/ICRP_Schema_Update_SearchProjectStatus.sql"

banner "Step 5 of 9: SearchCriteria.ProjectFundingIDList"
inline "$REL/ICRP_Schema_Update_SearchFundingIDs.sql"

banner "Step 6 of 9: index, vwActiveProjects, RefreshSearchSummaryAllProjects"
inline "$REL/ICRP_Schema_Update_ProjectStatus_Search.sql"

banner "Step 7 of 9: SetProjectStatus, SetProjectFundingStatus"
inline "$REL/ICRP_Schema_Update_ProjectStatus_Procedures.sql"

banner "Step 8 of 9: the $COUNT replaced procedures, at $BRANCH $REF"
printf 'USE icrp_data;\nGO\n'
set -f   # the name list is deliberately word-split; it must not also be glob-expanded
python3 -I "$REPO/scripts/local-db/extract-procs.py" $(printf '%s ' $NAMES)
set +f

banner "Step 9 of 9: verification"
cat <<SQL
USE icrp_data;
GO
PRINT '--- columns (all four expect a number, not NULL)';
SELECT COL_LENGTH('dbo.Project','IsActive') AS project_isactive,
       COL_LENGTH('dbo.ProjectFunding','IsActive') AS funding_isactive,
       COL_LENGTH('dbo.SearchCriteria','ProjectStatus') AS sc_projectstatus,
       COL_LENGTH('dbo.SearchCriteria','ProjectFundingIDList') AS sc_fundingidlist;
PRINT '--- new objects (all expect 1)';
SELECT CASE WHEN OBJECT_ID('dbo.vwActiveProjects') IS NULL THEN 0 ELSE 1 END AS vwActiveProjects,
       CASE WHEN OBJECT_ID('dbo.SetProjectStatus') IS NULL THEN 0 ELSE 1 END AS SetProjectStatus,
       CASE WHEN OBJECT_ID('dbo.SetProjectFundingStatus') IS NULL THEN 0 ELSE 1 END AS SetProjectFundingStatus,
       CASE WHEN OBJECT_ID('dbo.RefreshSearchSummaryAllProjects') IS NULL THEN 0 ELSE 1 END AS RefreshSearchSummaryAllProjects,
       (SELECT COUNT(*) FROM sys.indexes WHERE name = 'IX_ProjectFunding_ProjectID_IsActive') AS ix_projectfunding;
PRINT '--- replaced procedures: expect $COUNT changed since the baseline was taken in step 1';
SELECT COUNT(*) AS replaced FROM sys.procedures
WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN ($IN_LIST)
  AND modify_date >= (SELECT MIN(saved_at) FROM $BACKUP);
PRINT '--- data unchanged: every project and sub-project should still be Active';
SELECT (SELECT COUNT(*) FROM dbo.Project) AS projects,
       (SELECT COUNT(*) FROM dbo.ProjectFunding) AS sub_projects,
       (SELECT COUNT(*) FROM dbo.vwActiveProjects) AS visible_projects,
       (SELECT COUNT(*) FROM dbo.Project WHERE IsActive = 0) AS inactive_projects,
       (SELECT COUNT(*) FROM dbo.ProjectFunding WHERE IsActive = 0) AS inactive_sub_projects;
GO
USE icrp_dataload;
GO
PRINT '--- icrp_dataload columns (expect numbers, not NULL)';
SELECT DB_NAME() AS db, COL_LENGTH('dbo.Project','IsActive') AS project_isactive,
       COL_LENGTH('dbo.ProjectFunding','IsActive') AS funding_isactive;
GO
PRINT '=== $TAG apply finished ===';
GO
SQL
} > "$APPLY.tmp"
mv "$APPLY.tmp" "$APPLY"   # never leave a half-written script that still looks runnable

# ------------------------------------------------------------- rollback.sql
{
cat <<SQL
/**********************************************************************************************
  $TAG - database release, ROLLBACK
  $STAMP

  Puts the $COUNT replaced procedures back to the definitions saved in $BACKUP
  by step 1 of apply.sql, then reverses the schema changes.

  Run with:  scripts/local-db-run-sql-tier.sh --tier <tier> scripts/local-db/release-11791/rollback.sql

  WARNING  Any project or sub-project inactivated since the release loses that flag: the columns
           are dropped. Export dbo.Project(ProjectID, IsActive) first if that matters.
  WARNING  If $BACKUP is empty or short of $COUNT rows, STOP. Without the saved
           definitions this script cannot restore the procedures. Run precheck.sql to check.
**********************************************************************************************/
SET NOCOUNT ON;
GO
USE icrp_data;
GO
-- The restored CREATE runs under these options; mismatches against the saved flags are listed below.
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF OBJECT_ID(N'$BACKUP', N'U') IS NULL
BEGIN
	RAISERROR('$BACKUP does not exist: nothing to roll back to. Stopping.', 16, 1);
	SET NOEXEC ON;   -- backstop for clients that do not stop on error the way sqlcmd -b does
END
GO
PRINT '--- procedures whose saved SET options differ from the usual ON/ON (restored with their own options)';
SELECT CAST(proc_name AS VARCHAR(48)) AS proc_name, uses_ansi_nulls, uses_quoted_identifier
FROM $BACKUP WHERE proc_name <> N'(baseline taken)' AND (uses_ansi_nulls = 0 OR uses_quoted_identifier = 0);
GO
PRINT '--- restoring saved procedure definitions';
DECLARE @name SYSNAME, @def NVARCHAR(MAX), @an BIT, @qi BIT;
DECLARE @done INT = 0, @failed INT = 0, @skipped INT = 0, @errors NVARCHAR(MAX) = N'';
SELECT @skipped = COUNT(*) FROM $BACKUP
WHERE proc_name <> N'(baseline taken)' AND definition IS NULL;

DECLARE c CURSOR LOCAL FAST_FORWARD FOR
	SELECT proc_name, definition, uses_ansi_nulls, uses_quoted_identifier FROM $BACKUP
	WHERE proc_name <> N'(baseline taken)' AND definition IS NOT NULL
	ORDER BY proc_name;
OPEN c;
FETCH NEXT FROM c INTO @name, @def, @an, @qi;
WHILE @@FETCH_STATUS = 0
BEGIN
	-- EXEC() inherits the session's SET options, so put them back to what each procedure was
	-- originally compiled with rather than assuming ON/ON. No semicolon before ELSE: that is a
	-- syntax error in T-SQL. These sit outside the TRY so a failure here is never swallowed.
	IF @an = 0 SET ANSI_NULLS OFF ELSE SET ANSI_NULLS ON
	IF @qi = 0 SET QUOTED_IDENTIFIER OFF ELSE SET QUOTED_IDENTIFIER ON
	BEGIN TRY
		IF OBJECT_ID(N'dbo.' + QUOTENAME(@name), N'P') IS NOT NULL
			EXEC('DROP PROCEDURE [dbo].' + QUOTENAME(@name));
		EXEC(@def);
		SET @done = @done + 1;
	END TRY
	BEGIN CATCH
		SET @failed = @failed + 1;
		SET @errors = @errors + @name + N': ' + ERROR_MESSAGE() + CHAR(13) + CHAR(10);
	END CATCH
	FETCH NEXT FROM c INTO @name, @def, @an, @qi;
END
CLOSE c;
DEALLOCATE c;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;

PRINT '--- restored: ' + CAST(@done AS VARCHAR(10))
    + '   failed: ' + CAST(@failed AS VARCHAR(10))
    + '   skipped (no saved definition): ' + CAST(@skipped AS VARCHAR(10));
IF @failed > 0 OR @skipped > 0
BEGIN
	PRINT @errors;
	RAISERROR('Rollback did not restore every procedure. The schema is NOT being reversed; fix the procedures first.', 16, 1);
	SET NOEXEC ON;
END
GO
SQL

banner "Reversing the schema changes"
inline "$REL/ICRP_Schema_Rollback_ProjectStatus_Search.sql"
inline "$REL/ICRP_Schema_Rollback_SearchFundingIDs.sql"
inline "$REL/ICRP_Schema_Rollback_SearchProjectStatus.sql"
printf 'USE icrp_data;\nGO\n'
inline "$REL/ICRP_Schema_Rollback_ProjectStatus.sql"
printf 'USE icrp_dataload;\nGO\n'
inline "$REL/ICRP_Schema_Rollback_ProjectStatus.sql"

cat <<SQL
USE icrp_data;
GO
PRINT '--- after rollback: columns expect NULL, view expects 0';
SELECT COL_LENGTH('dbo.Project','IsActive') AS project_isactive,
       COL_LENGTH('dbo.SearchCriteria','ProjectStatus') AS sc_projectstatus,
       COL_LENGTH('dbo.SearchCriteria','ProjectFundingIDList') AS sc_fundingidlist,
       CASE WHEN OBJECT_ID('dbo.vwActiveProjects') IS NULL THEN 0 ELSE 1 END AS vwActiveProjects;
PRINT '--- $BACKUP is kept on purpose, as the record of what was restored.';
PRINT '=== $TAG rollback finished ===';
GO
SQL
} > "$ROLLBACK.tmp"
mv "$ROLLBACK.tmp" "$ROLLBACK"

# ------------------------------------------------------------- precheck.sql
PRECHECK="$HERE/precheck.sql"
{
cat <<SQL
/**********************************************************************************************
  $TAG - database release, PRECHECK.  READ-ONLY: changes nothing.
  $STAMP

  Run with:  scripts/local-db-run-sql-tier.sh --tier <tier> scripts/local-db/release-11791/precheck.sql

  Read every section before running apply.sql. What to expect on a tier that has not had the
  release yet: section 3 all NULL/0, section 4 lists the procedures at their old modify dates,
  section 5 zero rows, section 6 no blocking.
**********************************************************************************************/
SET NOCOUNT ON;
USE icrp_data;
GO
PRINT '=== 1. Target (check this is the tier you mean before going further)';
SELECT CAST(@@SERVERNAME AS VARCHAR(60)) AS server_name, DB_NAME() AS [database],
       CAST(SERVERPROPERTY('Edition') AS VARCHAR(40)) AS edition,
       CAST(SERVERPROPERTY('ProductVersion') AS VARCHAR(30)) AS version,
       (SELECT compatibility_level FROM sys.databases WHERE name = DB_NAME()) AS compatibility_level,
       SUSER_NAME() AS login_name;
GO
PRINT '=== 2. Rights of this login (all four expect 1)';
SELECT IS_MEMBER('db_owner') AS is_db_owner,
       HAS_PERMS_BY_NAME(NULL,'DATABASE','CREATE TABLE')     AS can_create_table,
       HAS_PERMS_BY_NAME(NULL,'DATABASE','CREATE PROCEDURE') AS can_create_procedure,
       HAS_PERMS_BY_NAME(NULL,'DATABASE','VIEW DEFINITION')  AS can_view_definition;
GO
PRINT '=== 3. Already released? (before the first run expect NULL, NULL, NULL, NULL, 0, 0, 0, 0)';
SELECT COL_LENGTH('dbo.Project','IsActive') AS project_isactive,
       COL_LENGTH('dbo.ProjectFunding','IsActive') AS funding_isactive,
       COL_LENGTH('dbo.SearchCriteria','ProjectStatus') AS sc_projectstatus,
       COL_LENGTH('dbo.SearchCriteria','ProjectFundingIDList') AS sc_fundingidlist,
       CASE WHEN OBJECT_ID('dbo.vwActiveProjects') IS NULL THEN 0 ELSE 1 END AS vwActiveProjects,
       CASE WHEN OBJECT_ID('dbo.SetProjectStatus') IS NULL THEN 0 ELSE 1 END AS SetProjectStatus,
       CASE WHEN OBJECT_ID('dbo.RefreshSearchSummaryAllProjects') IS NULL THEN 0 ELSE 1 END AS RefreshSummary,
       (SELECT COUNT(*) FROM sys.indexes WHERE name = 'IX_ProjectFunding_ProjectID_IsActive') AS ix_projectfunding;
GO
PRINT '=== 4. The $COUNT procedures this release replaces: how many are here, and when were they last changed?';
SELECT COUNT(*) AS found_of_$COUNT FROM sys.procedures
WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN ($IN_LIST);
SELECT CAST(name AS VARCHAR(48)) AS proc_name, CONVERT(VARCHAR(16), modify_date, 120) AS last_modified
FROM sys.procedures WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN ($IN_LIST)
ORDER BY modify_date DESC, name;
GO
-- Section 5 is its own batch, and reads the table only through dynamic SQL. A direct reference
-- would fail to compile (Msg 208) on a tier that has not had the release, and because a batch is
-- compiled as a unit that would suppress every section above as well.
PRINT '=== 5. Rollback readiness: definitions saved in $BACKUP (expect none before the first apply, $COUNT after)';
IF OBJECT_ID(N'$BACKUP', N'U') IS NULL
BEGIN
	PRINT '    the backup table does not exist yet - expected before the first apply';
END
ELSE
BEGIN
	EXEC sp_executesql N'SELECT COUNT(*) AS saved_definitions, MIN(saved_at) AS taken_at
	                     FROM $BACKUP WHERE proc_name <> N''(baseline taken)'' AND definition IS NOT NULL';
END
GO
PRINT '=== 6. Lock risk: anything that would make ALTER TABLE wait';
IF HAS_PERMS_BY_NAME(NULL, NULL, 'VIEW SERVER STATE') = 1
BEGIN
	SELECT COUNT(*) AS user_sessions,
	       SUM(CASE WHEN s.open_transaction_count > 0 THEN 1 ELSE 0 END) AS sessions_with_open_transaction,
	       (SELECT COUNT(*) FROM sys.dm_exec_requests WHERE blocking_session_id > 0) AS blocked_requests
	FROM sys.dm_exec_sessions s WHERE s.is_user_process = 1;
	SELECT TOP 10 r.session_id, r.blocking_session_id, r.status, r.wait_type,
	       r.total_elapsed_time / 1000 AS seconds, DB_NAME(r.database_id) AS [database],
	       CAST(LEFT(REPLACE(REPLACE(t.text, CHAR(13), ' '), CHAR(10), ' '), 100) AS VARCHAR(100)) AS running_sql
	FROM sys.dm_exec_requests r CROSS APPLY sys.dm_exec_sql_text(r.sql_handle) t
	WHERE r.session_id > 50 AND r.session_id <> @@SPID
	ORDER BY r.total_elapsed_time DESC;
END
ELSE
	PRINT '    (this login lacks VIEW SERVER STATE, so blocking cannot be checked from here)';
GO
PRINT '=== 7. Baseline counts (apply.sql should leave all of these unchanged)';
SELECT (SELECT COUNT(*) FROM dbo.Project) AS projects,
       (SELECT COUNT(*) FROM dbo.ProjectFunding) AS sub_projects,
       (SELECT COUNT(*) FROM dbo.SearchCriteria) AS saved_searches;
SELECT ResultCount AS cached_total_projects, TotalRelatedProjectCount AS cached_related, LastBudgetYear
FROM dbo.SearchResult WHERE SearchCriteriaID = 0;
GO
USE icrp_dataload;
GO
PRINT '=== 8. icrp_dataload (part 1 of the release adds the columns here too; expect NULL before the first run)';
SELECT DB_NAME() AS [database], SUSER_NAME() AS login_name, IS_MEMBER('db_owner') AS is_db_owner,
       COL_LENGTH('dbo.Project','IsActive') AS project_isactive,
       COL_LENGTH('dbo.ProjectFunding','IsActive') AS funding_isactive;
GO
PRINT '=== $TAG precheck finished: nothing was changed ===';
GO
SQL
} > "$PRECHECK.tmp"
mv "$PRECHECK.tmp" "$PRECHECK"

printf '\nBuilt (%s procedures, %s):\n  %s  (%s lines)\n  %s  (%s lines)\n  %s  (%s lines)\n' \
  "$COUNT" "$STAMP" \
  "${PRECHECK#$REPO/}" "$(wc -l < "$PRECHECK" | tr -d ' ')" \
  "${APPLY#$REPO/}"    "$(wc -l < "$APPLY" | tr -d ' ')" \
  "${ROLLBACK#$REPO/}" "$(wc -l < "$ROLLBACK" | tr -d ' ')"
