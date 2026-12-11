/**********************************************************************************************
  NCIATWP-11791 - database release, PRECHECK.  READ-ONLY: changes nothing.
  built from qa 393e7102d on 2026-12-08 15:11 UTC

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
PRINT '=== 4. The 33 procedures this release replaces: how many are here, and when were they last changed?';
SELECT COUNT(*) AS found_of_33 FROM sys.procedures
WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN (N'AddNewSearchBySearchID',N'GetMapCitiesBySearchID',N'GetMapCountriesBySearchID',N'GetMapInstitutionsBySearchID',N'GetMapRegionsBySearchID',N'GetProjectAwardStatsBySearchID',N'GetProjectAwardStatsBySearchIDBase',N'GetProjectCSOStatsBySearchID',N'GetProjectCSOStatsBySearchIDBase',N'GetProjectCSOandCancerTypeExportsBySearchID',N'GetProjectCSOsBySearchID',N'GetProjectCancerTypeStatsBySearchID',N'GetProjectCancerTypeStatsBySearchIDBase',N'GetProjectCancerTypesBySearchID',N'GetProjectChildhoodCancerStatsBySearchID',N'GetProjectChildhoodCancerStatsBySearchIDBase',N'GetProjectCollaboratorsBysearchID',N'GetProjectCountryStatsBySearchID',N'GetProjectCountryStatsBySearchIDBase',N'GetProjectDetail',N'GetProjectExportsBySearchID',N'GetProjectExportsSingleBySearchID',N'GetProjectFundingOrgStatsBySearchID',N'GetProjectFundingOrgStatsBySearchIDBase',N'GetProjectInstitutionStatsBySearchID',N'GetProjectInstitutionStatsBySearchIDBase',N'GetProjectSearchSummaryBySearchID',N'GetProjectTypeStatsBySearchID',N'GetProjectTypeStatsBySearchIDBase',N'GetProjectsByCriteria',N'GetProjectsByInstitutions',N'GetProjectsBySearchID',N'GetSearchCriteriaBySearchID');
SELECT CAST(name AS VARCHAR(48)) AS proc_name, CONVERT(VARCHAR(16), modify_date, 120) AS last_modified
FROM sys.procedures WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN (N'AddNewSearchBySearchID',N'GetMapCitiesBySearchID',N'GetMapCountriesBySearchID',N'GetMapInstitutionsBySearchID',N'GetMapRegionsBySearchID',N'GetProjectAwardStatsBySearchID',N'GetProjectAwardStatsBySearchIDBase',N'GetProjectCSOStatsBySearchID',N'GetProjectCSOStatsBySearchIDBase',N'GetProjectCSOandCancerTypeExportsBySearchID',N'GetProjectCSOsBySearchID',N'GetProjectCancerTypeStatsBySearchID',N'GetProjectCancerTypeStatsBySearchIDBase',N'GetProjectCancerTypesBySearchID',N'GetProjectChildhoodCancerStatsBySearchID',N'GetProjectChildhoodCancerStatsBySearchIDBase',N'GetProjectCollaboratorsBysearchID',N'GetProjectCountryStatsBySearchID',N'GetProjectCountryStatsBySearchIDBase',N'GetProjectDetail',N'GetProjectExportsBySearchID',N'GetProjectExportsSingleBySearchID',N'GetProjectFundingOrgStatsBySearchID',N'GetProjectFundingOrgStatsBySearchIDBase',N'GetProjectInstitutionStatsBySearchID',N'GetProjectInstitutionStatsBySearchIDBase',N'GetProjectSearchSummaryBySearchID',N'GetProjectTypeStatsBySearchID',N'GetProjectTypeStatsBySearchIDBase',N'GetProjectsByCriteria',N'GetProjectsByInstitutions',N'GetProjectsBySearchID',N'GetSearchCriteriaBySearchID')
ORDER BY modify_date DESC, name;
GO
-- Section 5 is its own batch, and reads the table only through dynamic SQL. A direct reference
-- would fail to compile (Msg 208) on a tier that has not had the release, and because a batch is
-- compiled as a unit that would suppress every section above as well.
PRINT '=== 5. Rollback readiness: definitions saved in dbo.ReleaseBackup_NCIATWP11791 (expect none before the first apply, 33 after)';
IF OBJECT_ID(N'dbo.ReleaseBackup_NCIATWP11791', N'U') IS NULL
BEGIN
	PRINT '    the backup table does not exist yet - expected before the first apply';
END
ELSE
BEGIN
	EXEC sp_executesql N'SELECT COUNT(*) AS saved_definitions, MIN(saved_at) AS taken_at
	                     FROM dbo.ReleaseBackup_NCIATWP11791 WHERE proc_name <> N''(baseline taken)'' AND definition IS NOT NULL';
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
PRINT '=== NCIATWP-11791 precheck finished: nothing was changed ===';
GO
