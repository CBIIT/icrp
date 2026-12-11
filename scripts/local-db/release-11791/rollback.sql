/**********************************************************************************************
  NCIATWP-11791 - database release, ROLLBACK
  built from qa 393e7102d on 2026-12-08 15:11 UTC

  Puts the 33 replaced procedures back to the definitions saved in dbo.ReleaseBackup_NCIATWP11791
  by step 1 of apply.sql, then reverses the schema changes.

  Run with:  scripts/local-db-run-sql-tier.sh --tier <tier> scripts/local-db/release-11791/rollback.sql

  WARNING  Any project or sub-project inactivated since the release loses that flag: the columns
           are dropped. Export dbo.Project(ProjectID, IsActive) first if that matters.
  WARNING  If dbo.ReleaseBackup_NCIATWP11791 is empty or short of 33 rows, STOP. Without the saved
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
IF OBJECT_ID(N'dbo.ReleaseBackup_NCIATWP11791', N'U') IS NULL
BEGIN
	RAISERROR('dbo.ReleaseBackup_NCIATWP11791 does not exist: nothing to roll back to. Stopping.', 16, 1);
	SET NOEXEC ON;   -- backstop for clients that do not stop on error the way sqlcmd -b does
END
GO
PRINT '--- procedures whose saved SET options differ from the usual ON/ON (restored with their own options)';
SELECT CAST(proc_name AS VARCHAR(48)) AS proc_name, uses_ansi_nulls, uses_quoted_identifier
FROM dbo.ReleaseBackup_NCIATWP11791 WHERE proc_name <> N'(baseline taken)' AND (uses_ansi_nulls = 0 OR uses_quoted_identifier = 0);
GO
PRINT '--- restoring saved procedure definitions';
DECLARE @name SYSNAME, @def NVARCHAR(MAX), @an BIT, @qi BIT;
DECLARE @done INT = 0, @failed INT = 0, @skipped INT = 0, @errors NVARCHAR(MAX) = N'';
SELECT @skipped = COUNT(*) FROM dbo.ReleaseBackup_NCIATWP11791
WHERE proc_name <> N'(baseline taken)' AND definition IS NULL;

DECLARE c CURSOR LOCAL FAST_FORWARD FOR
	SELECT proc_name, definition, uses_ansi_nulls, uses_quoted_identifier FROM dbo.ReleaseBackup_NCIATWP11791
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

/* ======================================================================
   Reversing the schema changes
   ====================================================================== */

/* ---------- ICRP_Schema_Rollback_ProjectStatus_Search.sql ---------- */
/*******************************************************************************************/
/******  NCIATWP-11792: ROLLBACK of ICRP_Schema_Update_ProjectStatus_Search.sql          ******/
/******  Run on icrp_data, AFTER restoring the previous procedure definitions (the       ******/
/******  procedures in the PR reference vwActiveProjects). Safe to re-run.               ******/
/*******************************************************************************************/
IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[RefreshSearchSummaryAllProjects]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[RefreshSearchSummaryAllProjects]
GO

IF OBJECT_ID(N'[dbo].[vwActiveProjects]', N'V') IS NOT NULL
	DROP VIEW [dbo].[vwActiveProjects]
GO

IF EXISTS (SELECT * FROM sys.indexes WHERE name = 'IX_ProjectFunding_ProjectID_IsActive' AND object_id = OBJECT_ID(N'[dbo].[ProjectFunding]'))
	DROP INDEX [IX_ProjectFunding_ProjectID_IsActive] ON [dbo].[ProjectFunding]
GO

GO

/* ---------- ICRP_Schema_Rollback_SearchFundingIDs.sql ---------- */
/*******************************************************************************************/
/******  Rollback for ICRP_Schema_Update_SearchFundingIDs.sql (NCIATWP-11892)          ******/
/******  icrp_data only.                                                              ******/
/*******************************************************************************************/
-- FIRST restore the previous versions of GetProjectsByCriteria, AddNewSearchBySearchID and GetSearchCriteriaBySearchID
-- (the NCIATWP-11796 versions); otherwise they stop compiling once the column is gone.
--
-- Safe to re-run.

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[SearchCriteria]') AND name = 'ProjectFundingIDList')
	ALTER TABLE [dbo].[SearchCriteria] DROP COLUMN [ProjectFundingIDList]
GO

SELECT DB_NAME() AS [Database], COL_LENGTH('dbo.SearchCriteria', 'ProjectFundingIDList') AS [ProjectFundingIDList length (expect NULL)]
GO

GO

/* ---------- ICRP_Schema_Rollback_SearchProjectStatus.sql ---------- */
/*******************************************************************************************/
/******  Rollback for NCIATWP-11796 (ICRP_Schema_Update_SearchProjectStatus.sql)       ******/
/******  icrp_data only.                                                              ******/
/*******************************************************************************************/
-- FIRST roll back the PHP (db_search_api ProjectStatusAccess and its callers read this column, so every non-manager
-- request with a search ID would fail once it is gone). THEN restore the previous versions of the procedures that read SearchCriteria.ProjectStatus (the NCIATWP-11792
-- versions of the Search procedures, GetProjectsByCriteria, AddNewSearchBySearchID and GetSearchCriteriaBySearchID);
-- otherwise they stop compiling once the column is gone. Saved Manager searches for inactive projects then behave as
-- ordinary (Active) searches.
--
-- Safe to re-run.

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[SearchCriteria]') AND name = 'ProjectStatus')
	ALTER TABLE [dbo].[SearchCriteria] DROP COLUMN [ProjectStatus]
GO

SELECT DB_NAME() AS [Database], COL_LENGTH('dbo.SearchCriteria', 'ProjectStatus') AS [ProjectStatus length (expect NULL)]
GO

GO
USE icrp_data;
GO

/* ---------- ICRP_Schema_Rollback_ProjectStatus.sql ---------- */
/*******************************************************************************************/
/******  Project Active/Inactive status (epic NCIATWP-11791, technical story): ROLLBACK ******/
/******  Run on BOTH icrp_data and icrp_dataload. Safe to re-run.                        ******/
/*******************************************************************************************/
-- Removes the procedures from ICRP_Schema_Update_ProjectStatus_Procedures.sql and the columns from
-- ICRP_Schema_Update_ProjectStatus.sql.
--
-- WARNING: dropping the columns discards every project's Active/Inactive status. Once Managers have started
-- inactivating projects, roll back the application code and procedures only, and leave the columns in place:
-- they're additive and harmless to code that doesn't use them.

/*************************************************/
/******	Procedures                         ******/
/*************************************************/
IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[SetProjectStatus]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[SetProjectStatus]
GO

IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[SetProjectFundingStatus]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[SetProjectFundingStatus]
GO

/*************************************************/
/******	Columns: Project                   ******/
/*************************************************/
IF EXISTS (SELECT * FROM sys.default_constraints WHERE name = 'DF_Project_IsActive' AND parent_object_id = OBJECT_ID(N'[dbo].[Project]'))
	ALTER TABLE [dbo].[Project] DROP CONSTRAINT [DF_Project_IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'IsActive')
	ALTER TABLE [dbo].[Project] DROP COLUMN [IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[Project] DROP COLUMN [StatusUpdatedBy]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[Project] DROP COLUMN [StatusUpdatedDate]
GO

/*************************************************/
/******	Columns: ProjectFunding            ******/
/*************************************************/
IF EXISTS (SELECT * FROM sys.default_constraints WHERE name = 'DF_ProjectFunding_IsActive' AND parent_object_id = OBJECT_ID(N'[dbo].[ProjectFunding]'))
	ALTER TABLE [dbo].[ProjectFunding] DROP CONSTRAINT [DF_ProjectFunding_IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'IsActive')
	ALTER TABLE [dbo].[ProjectFunding] DROP COLUMN [IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[ProjectFunding] DROP COLUMN [StatusUpdatedBy]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[ProjectFunding] DROP COLUMN [StatusUpdatedDate]
GO

/*************************************************/
/******	Check                              ******/
/*************************************************/
SELECT DB_NAME() AS [Database],
	(SELECT COUNT(*) FROM sys.columns WHERE object_id IN (OBJECT_ID(N'[dbo].[Project]'), OBJECT_ID(N'[dbo].[ProjectFunding]'))
		AND name IN ('IsActive', 'StatusUpdatedBy', 'StatusUpdatedDate')) AS [StatusColumns (expect 0)],
	(SELECT COUNT(*) FROM sys.objects WHERE name IN ('SetProjectStatus', 'SetProjectFundingStatus')) AS [StatusProcedures (expect 0)]
GO

GO
USE icrp_dataload;
GO

/* ---------- ICRP_Schema_Rollback_ProjectStatus.sql ---------- */
/*******************************************************************************************/
/******  Project Active/Inactive status (epic NCIATWP-11791, technical story): ROLLBACK ******/
/******  Run on BOTH icrp_data and icrp_dataload. Safe to re-run.                        ******/
/*******************************************************************************************/
-- Removes the procedures from ICRP_Schema_Update_ProjectStatus_Procedures.sql and the columns from
-- ICRP_Schema_Update_ProjectStatus.sql.
--
-- WARNING: dropping the columns discards every project's Active/Inactive status. Once Managers have started
-- inactivating projects, roll back the application code and procedures only, and leave the columns in place:
-- they're additive and harmless to code that doesn't use them.

/*************************************************/
/******	Procedures                         ******/
/*************************************************/
IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[SetProjectStatus]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[SetProjectStatus]
GO

IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[SetProjectFundingStatus]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[SetProjectFundingStatus]
GO

/*************************************************/
/******	Columns: Project                   ******/
/*************************************************/
IF EXISTS (SELECT * FROM sys.default_constraints WHERE name = 'DF_Project_IsActive' AND parent_object_id = OBJECT_ID(N'[dbo].[Project]'))
	ALTER TABLE [dbo].[Project] DROP CONSTRAINT [DF_Project_IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'IsActive')
	ALTER TABLE [dbo].[Project] DROP COLUMN [IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[Project] DROP COLUMN [StatusUpdatedBy]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[Project] DROP COLUMN [StatusUpdatedDate]
GO

/*************************************************/
/******	Columns: ProjectFunding            ******/
/*************************************************/
IF EXISTS (SELECT * FROM sys.default_constraints WHERE name = 'DF_ProjectFunding_IsActive' AND parent_object_id = OBJECT_ID(N'[dbo].[ProjectFunding]'))
	ALTER TABLE [dbo].[ProjectFunding] DROP CONSTRAINT [DF_ProjectFunding_IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'IsActive')
	ALTER TABLE [dbo].[ProjectFunding] DROP COLUMN [IsActive]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[ProjectFunding] DROP COLUMN [StatusUpdatedBy]
GO

IF EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[ProjectFunding] DROP COLUMN [StatusUpdatedDate]
GO

/*************************************************/
/******	Check                              ******/
/*************************************************/
SELECT DB_NAME() AS [Database],
	(SELECT COUNT(*) FROM sys.columns WHERE object_id IN (OBJECT_ID(N'[dbo].[Project]'), OBJECT_ID(N'[dbo].[ProjectFunding]'))
		AND name IN ('IsActive', 'StatusUpdatedBy', 'StatusUpdatedDate')) AS [StatusColumns (expect 0)],
	(SELECT COUNT(*) FROM sys.objects WHERE name IN ('SetProjectStatus', 'SetProjectFundingStatus')) AS [StatusProcedures (expect 0)]
GO

GO
USE icrp_data;
GO
PRINT '--- after rollback: columns expect NULL, view expects 0';
SELECT COL_LENGTH('dbo.Project','IsActive') AS project_isactive,
       COL_LENGTH('dbo.SearchCriteria','ProjectStatus') AS sc_projectstatus,
       COL_LENGTH('dbo.SearchCriteria','ProjectFundingIDList') AS sc_fundingidlist,
       CASE WHEN OBJECT_ID('dbo.vwActiveProjects') IS NULL THEN 0 ELSE 1 END AS vwActiveProjects;
PRINT '--- dbo.ReleaseBackup_NCIATWP11791 is kept on purpose, as the record of what was restored.';
PRINT '=== NCIATWP-11791 rollback finished ===';
GO
