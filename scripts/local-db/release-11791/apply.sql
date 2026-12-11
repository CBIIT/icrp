/**********************************************************************************************
  NCIATWP-11791 - database release, APPLY
  built from qa 393e7102d on 2026-12-08 15:11 UTC
  Procedures replaced: 33

  Run with:  scripts/local-db-run-sql-tier.sh --tier <tier> scripts/local-db/release-11791/apply.sql
  sqlcmd -b stops at the first error. Every step is guarded, so the whole file is safe to re-run.
  Run precheck.sql first and read its output.
**********************************************************************************************/
SET NOCOUNT ON;
GO

/* ======================================================================
   Step 1 of 9: save the current definitions of the 33 procedures (rollback depends on this)
   ====================================================================== */
USE icrp_data;
GO
IF OBJECT_ID(N'dbo.ReleaseBackup_NCIATWP11791', N'U') IS NULL
CREATE TABLE dbo.ReleaseBackup_NCIATWP11791 (
	proc_name              SYSNAME        NOT NULL PRIMARY KEY,
	definition             NVARCHAR(MAX)  NULL,
	uses_ansi_nulls        BIT            NULL,
	uses_quoted_identifier BIT            NULL,
	saved_at               DATETIME       NOT NULL CONSTRAINT DF_RelBak_11791_saved DEFAULT (GETDATE()),
	release_tag            VARCHAR(40)    NOT NULL CONSTRAINT DF_RelBak_11791_tag   DEFAULT ('NCIATWP-11791')
);
GO
-- The baseline is taken exactly once per server, marked by a sentinel row. A per-procedure
-- NOT EXISTS guard alone is not enough: a procedure absent at the first apply would get no
-- backup row, this run would create it, and a second run would then record the POST-release
-- definition as the baseline, quietly destroying the ability to roll back.
IF NOT EXISTS (SELECT 1 FROM dbo.ReleaseBackup_NCIATWP11791 WHERE proc_name = N'(baseline taken)')
BEGIN
	INSERT dbo.ReleaseBackup_NCIATWP11791 (proc_name, definition, uses_ansi_nulls, uses_quoted_identifier)
	SELECT p.name, m.definition, m.uses_ansi_nulls, m.uses_quoted_identifier
	FROM sys.procedures p
	JOIN sys.sql_modules m ON m.object_id = p.object_id
	WHERE SCHEMA_NAME(p.schema_id) = 'dbo'
	  AND p.name IN (N'AddNewSearchBySearchID',N'GetMapCitiesBySearchID',N'GetMapCountriesBySearchID',N'GetMapInstitutionsBySearchID',N'GetMapRegionsBySearchID',N'GetProjectAwardStatsBySearchID',N'GetProjectAwardStatsBySearchIDBase',N'GetProjectCSOStatsBySearchID',N'GetProjectCSOStatsBySearchIDBase',N'GetProjectCSOandCancerTypeExportsBySearchID',N'GetProjectCSOsBySearchID',N'GetProjectCancerTypeStatsBySearchID',N'GetProjectCancerTypeStatsBySearchIDBase',N'GetProjectCancerTypesBySearchID',N'GetProjectChildhoodCancerStatsBySearchID',N'GetProjectChildhoodCancerStatsBySearchIDBase',N'GetProjectCollaboratorsBysearchID',N'GetProjectCountryStatsBySearchID',N'GetProjectCountryStatsBySearchIDBase',N'GetProjectDetail',N'GetProjectExportsBySearchID',N'GetProjectExportsSingleBySearchID',N'GetProjectFundingOrgStatsBySearchID',N'GetProjectFundingOrgStatsBySearchIDBase',N'GetProjectInstitutionStatsBySearchID',N'GetProjectInstitutionStatsBySearchIDBase',N'GetProjectSearchSummaryBySearchID',N'GetProjectTypeStatsBySearchID',N'GetProjectTypeStatsBySearchIDBase',N'GetProjectsByCriteria',N'GetProjectsByInstitutions',N'GetProjectsBySearchID',N'GetSearchCriteriaBySearchID')
	  AND NOT EXISTS (SELECT 1 FROM dbo.ReleaseBackup_NCIATWP11791 b WHERE b.proc_name = p.name);

	INSERT dbo.ReleaseBackup_NCIATWP11791 (proc_name, definition) VALUES (N'(baseline taken)', NULL);
END
GO
PRINT '--- saved definitions now in dbo.ReleaseBackup_NCIATWP11791:';
SELECT COUNT(*) AS saved_definitions, MIN(saved_at) AS taken_at
FROM dbo.ReleaseBackup_NCIATWP11791 WHERE proc_name <> N'(baseline taken)' AND definition IS NOT NULL;
GO
-- Refuse to replace anything unless every procedure present on this server was backed up.
DECLARE @saved INT = (SELECT COUNT(*) FROM dbo.ReleaseBackup_NCIATWP11791
                      WHERE proc_name <> N'(baseline taken)' AND definition IS NOT NULL);
DECLARE @present INT = (SELECT COUNT(*) FROM sys.procedures
                        WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN (N'AddNewSearchBySearchID',N'GetMapCitiesBySearchID',N'GetMapCountriesBySearchID',N'GetMapInstitutionsBySearchID',N'GetMapRegionsBySearchID',N'GetProjectAwardStatsBySearchID',N'GetProjectAwardStatsBySearchIDBase',N'GetProjectCSOStatsBySearchID',N'GetProjectCSOStatsBySearchIDBase',N'GetProjectCSOandCancerTypeExportsBySearchID',N'GetProjectCSOsBySearchID',N'GetProjectCancerTypeStatsBySearchID',N'GetProjectCancerTypeStatsBySearchIDBase',N'GetProjectCancerTypesBySearchID',N'GetProjectChildhoodCancerStatsBySearchID',N'GetProjectChildhoodCancerStatsBySearchIDBase',N'GetProjectCollaboratorsBysearchID',N'GetProjectCountryStatsBySearchID',N'GetProjectCountryStatsBySearchIDBase',N'GetProjectDetail',N'GetProjectExportsBySearchID',N'GetProjectExportsSingleBySearchID',N'GetProjectFundingOrgStatsBySearchID',N'GetProjectFundingOrgStatsBySearchIDBase',N'GetProjectInstitutionStatsBySearchID',N'GetProjectInstitutionStatsBySearchIDBase',N'GetProjectSearchSummaryBySearchID',N'GetProjectTypeStatsBySearchID',N'GetProjectTypeStatsBySearchIDBase',N'GetProjectsByCriteria',N'GetProjectsByInstitutions',N'GetProjectsBySearchID',N'GetSearchCriteriaBySearchID'));
IF @saved < @present
BEGIN
	RAISERROR('Backup incomplete: %d definitions saved but %d release procedures exist here. Stopping before anything is replaced.', 16, 1, @saved, @present);
	SET NOEXEC ON;
END
GO

/* ======================================================================
   Step 2 of 9: status columns on icrp_dataload (part 1 runs on both databases)
   ====================================================================== */
USE icrp_dataload;
GO

/* ---------- ICRP_Schema_Update_ProjectStatus.sql ---------- */
/*******************************************************************************************/
/******  Project Active/Inactive status (epic NCIATWP-11791, technical story)          ******/
/******  Part 1 of 2: columns. Run on BOTH icrp_data and icrp_dataload.                  ******/
/******  Part 2 (ICRP_Schema_Update_ProjectStatus_Procedures.sql): icrp_data only.        ******/
/******  Undo: ICRP_Schema_Rollback_ProjectStatus.sql                                     ******/
/*******************************************************************************************/
-- Adds to Project (base/parent projects) and ProjectFunding (sub-projects):
--   IsActive           1 = Active (shown on the public site), 0 = Inactive. Every existing and new row is Active.
--   StatusUpdatedBy    Drupal user name of the ICRP Manager who last changed IsActive (NULL = never changed)
--   StatusUpdatedDate  when IsActive last changed (NULL = never changed)
--
-- Safe to re-run. Nothing changes on the site: all rows start Active, and no procedure reads the new columns yet.
-- Data uploads (DataUpload_ImportNew / ImportUpdate / SyncProd) list their columns explicitly, so new rows take the
-- default (Active) and re-uploads never change an existing row's status.
--
-- Note: on SQL Server Web and Standard Edition (all ICRP tiers) adding a NOT NULL column with a default writes every
-- row of the table, so run this in a quiet period. On Developer/Enterprise Edition it's a metadata-only change.

SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

/*************************************************/
/******	NEW Columns: Project               ******/
/*************************************************/
IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'IsActive')
	ALTER TABLE [dbo].[Project] ADD [IsActive] BIT NOT NULL CONSTRAINT [DF_Project_IsActive] DEFAULT (1)
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[Project] ADD [StatusUpdatedBy] NVARCHAR(100) NULL
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[Project] ADD [StatusUpdatedDate] DATETIME NULL
GO

/*************************************************/
/******	NEW Columns: ProjectFunding        ******/
/*************************************************/
IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'IsActive')
	ALTER TABLE [dbo].[ProjectFunding] ADD [IsActive] BIT NOT NULL CONSTRAINT [DF_ProjectFunding_IsActive] DEFAULT (1)
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[ProjectFunding] ADD [StatusUpdatedBy] NVARCHAR(100) NULL
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[ProjectFunding] ADD [StatusUpdatedDate] DATETIME NULL
GO

/*************************************************/
/******	Check                              ******/
/*************************************************/
SELECT DB_NAME() AS [Database],
	(SELECT COUNT(*) FROM sys.columns WHERE object_id IN (OBJECT_ID(N'[dbo].[Project]'), OBJECT_ID(N'[dbo].[ProjectFunding]'))
		AND name IN ('IsActive', 'StatusUpdatedBy', 'StatusUpdatedDate')) AS [StatusColumns (expect 6)]
GO

GO

/* ======================================================================
   Step 3 of 9: status columns on icrp_data
   ====================================================================== */
USE icrp_data;
GO

/* ---------- ICRP_Schema_Update_ProjectStatus.sql ---------- */
/*******************************************************************************************/
/******  Project Active/Inactive status (epic NCIATWP-11791, technical story)          ******/
/******  Part 1 of 2: columns. Run on BOTH icrp_data and icrp_dataload.                  ******/
/******  Part 2 (ICRP_Schema_Update_ProjectStatus_Procedures.sql): icrp_data only.        ******/
/******  Undo: ICRP_Schema_Rollback_ProjectStatus.sql                                     ******/
/*******************************************************************************************/
-- Adds to Project (base/parent projects) and ProjectFunding (sub-projects):
--   IsActive           1 = Active (shown on the public site), 0 = Inactive. Every existing and new row is Active.
--   StatusUpdatedBy    Drupal user name of the ICRP Manager who last changed IsActive (NULL = never changed)
--   StatusUpdatedDate  when IsActive last changed (NULL = never changed)
--
-- Safe to re-run. Nothing changes on the site: all rows start Active, and no procedure reads the new columns yet.
-- Data uploads (DataUpload_ImportNew / ImportUpdate / SyncProd) list their columns explicitly, so new rows take the
-- default (Active) and re-uploads never change an existing row's status.
--
-- Note: on SQL Server Web and Standard Edition (all ICRP tiers) adding a NOT NULL column with a default writes every
-- row of the table, so run this in a quiet period. On Developer/Enterprise Edition it's a metadata-only change.

SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

/*************************************************/
/******	NEW Columns: Project               ******/
/*************************************************/
IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'IsActive')
	ALTER TABLE [dbo].[Project] ADD [IsActive] BIT NOT NULL CONSTRAINT [DF_Project_IsActive] DEFAULT (1)
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[Project] ADD [StatusUpdatedBy] NVARCHAR(100) NULL
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[Project]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[Project] ADD [StatusUpdatedDate] DATETIME NULL
GO

/*************************************************/
/******	NEW Columns: ProjectFunding        ******/
/*************************************************/
IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'IsActive')
	ALTER TABLE [dbo].[ProjectFunding] ADD [IsActive] BIT NOT NULL CONSTRAINT [DF_ProjectFunding_IsActive] DEFAULT (1)
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedBy')
	ALTER TABLE [dbo].[ProjectFunding] ADD [StatusUpdatedBy] NVARCHAR(100) NULL
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[ProjectFunding]') AND name = 'StatusUpdatedDate')
	ALTER TABLE [dbo].[ProjectFunding] ADD [StatusUpdatedDate] DATETIME NULL
GO

/*************************************************/
/******	Check                              ******/
/*************************************************/
SELECT DB_NAME() AS [Database],
	(SELECT COUNT(*) FROM sys.columns WHERE object_id IN (OBJECT_ID(N'[dbo].[Project]'), OBJECT_ID(N'[dbo].[ProjectFunding]'))
		AND name IN ('IsActive', 'StatusUpdatedBy', 'StatusUpdatedDate')) AS [StatusColumns (expect 6)]
GO

GO

/* ======================================================================
   Step 4 of 9: SearchCriteria.ProjectStatus
   ====================================================================== */

/* ---------- ICRP_Schema_Update_SearchProjectStatus.sql ---------- */
/*******************************************************************************************/
/******  NCIATWP-11796: Manager search for Active or Inactive projects                ******/
/******  Run on icrp_data only, BEFORE deploying the changed procedures (they read    ******/
/******  SearchCriteria.ProjectStatus). Undo: ICRP_Schema_Rollback_SearchProjectStatus.sql ****/
/*******************************************************************************************/
-- SearchCriteria.ProjectStatus stores the mode a search was built in:
--   NULL       = Active (every existing search, and every search by a non-manager)
--   'Inactive' = an ICRP Manager's search for inactive projects (NCIATWP-11796)
-- The Search procedures read it for a saved SearchID, so paging, statistics and exports of an Inactive search show
-- inactive projects, and every other search keeps showing active ones only.
--
-- Safe to re-run. Adding a NULLable column with no default is a metadata-only change (no table rewrite).

SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[SearchCriteria]') AND name = 'ProjectStatus')
	ALTER TABLE [dbo].[SearchCriteria] ADD [ProjectStatus] VARCHAR(10) NULL
GO

SELECT DB_NAME() AS [Database], COL_LENGTH('dbo.SearchCriteria', 'ProjectStatus') AS [ProjectStatus length (expect 10)]
GO

GO

/* ======================================================================
   Step 5 of 9: SearchCriteria.ProjectFundingIDList
   ====================================================================== */

/* ---------- ICRP_Schema_Update_SearchFundingIDs.sql ---------- */
/*******************************************************************************************/
/******  NCIATWP-11892: ICRP Manager search by ProjectFundingID        ******/
/******  Run on icrp_data only, BEFORE deploying GetProjectsByCriteria,               ******/
/******  AddNewSearchBySearchID and GetSearchCriteriaBySearchID (they read the column).  ******/
/******  Undo: ICRP_Schema_Rollback_SearchFundingIDs.sql                               ******/
/*******************************************************************************************/
-- SearchCriteria.ProjectFundingIDList stores the comma-separated ProjectFundingIDs a Manager searched for, so the
-- saved search keeps showing them in the Search Criteria panel and in the search form.
--
-- Safe to re-run. Adding a NULLable column with no default is a metadata-only change (no table rewrite).

SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

IF NOT EXISTS (SELECT * FROM sys.columns WHERE object_id = OBJECT_ID(N'[dbo].[SearchCriteria]') AND name = 'ProjectFundingIDList')
	ALTER TABLE [dbo].[SearchCriteria] ADD [ProjectFundingIDList] VARCHAR(4000) NULL
GO

SELECT DB_NAME() AS [Database], COL_LENGTH('dbo.SearchCriteria', 'ProjectFundingIDList') AS [ProjectFundingIDList length (expect 4000)]
GO

GO

/* ======================================================================
   Step 6 of 9: index, vwActiveProjects, RefreshSearchSummaryAllProjects
   ====================================================================== */

/* ---------- ICRP_Schema_Update_ProjectStatus_Search.sql ---------- */
/*******************************************************************************************/
/******  NCIATWP-11792: hide Inactive projects from the public Search ICRP Data page     ******/
/******  Run on icrp_data only, after ICRP_Schema_Update_ProjectStatus.sql (columns).     ******/
/******  Then deploy the changed procedures (see the PR) and the Drupal code.             ******/
/******  Undo: ICRP_Schema_Rollback_ProjectStatus_Search.sql                              ******/
/*******************************************************************************************/
-- Visibility rule used by every search, statistics and export procedure:
--   * a sub-project (ProjectFunding row) is visible when IsActive = 1
--   * a project is visible when IsActive = 1 and it has at least one visible sub-project
--     (a project with no sub-projects at all stays visible, exactly as before)
-- An Inactive parent always has only Inactive sub-projects (SetProjectStatus cascades, and SetProjectFundingStatus won't
-- reactivate a sub-project of an Inactive parent), so filtering sub-projects on IsActive also hides Inactive parents.

SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

/*************************************************/
/******	Index: active sub-projects per project ******/
/*************************************************/
IF NOT EXISTS (SELECT * FROM sys.indexes WHERE name = 'IX_ProjectFunding_ProjectID_IsActive' AND object_id = OBJECT_ID(N'[dbo].[ProjectFunding]'))
	CREATE NONCLUSTERED INDEX [IX_ProjectFunding_ProjectID_IsActive] ON [dbo].[ProjectFunding] ([ProjectID], [IsActive])
GO

/*************************************************/
/******	View: projects the public may see    ******/
/*************************************************/
IF OBJECT_ID(N'[dbo].[vwActiveProjects]', N'V') IS NOT NULL
	DROP VIEW [dbo].[vwActiveProjects]
GO

CREATE VIEW [dbo].[vwActiveProjects] AS
SELECT p.ProjectID
FROM dbo.Project p
WHERE p.IsActive = 1
	AND (EXISTS (SELECT 1 FROM dbo.ProjectFunding f WHERE f.ProjectID = p.ProjectID AND f.IsActive = 1)
		OR NOT EXISTS (SELECT 1 FROM dbo.ProjectFunding f WHERE f.ProjectID = p.ProjectID))
GO

----------------------------------------------------------------------------------------------------------
/****** Object:  StoredProcedure [dbo].[RefreshSearchSummaryAllProjects]                            ******/
----------------------------------------------------------------------------------------------------------
IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[RefreshSearchSummaryAllProjects]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[RefreshSearchSummaryAllProjects]
GO

-- Recomputes the cached totals the Search page shows before any filter is applied (SearchResult row 0), the same way an
-- unfiltered GetProjectsByCriteria does. SetProjectStatus and SetProjectFundingStatus call it after every status change,
-- so the default page never shows numbers that still include Inactive projects. Returns no result set.
CREATE PROCEDURE [dbo].[RefreshSearchSummaryAllProjects]
AS
BEGIN
	SET NOCOUNT ON;

	DECLARE @ResultCount INT, @TotalRelatedProjectCount INT, @LastBudgetYear INT;

	SELECT @ResultCount = COUNT(DISTINCT v.ProjectID),
		@TotalRelatedProjectCount = COUNT(DISTINCT v.ProjectFundingID),
		@LastBudgetYear = DATEPART(year, MAX(v.BudgetEndDate))
	FROM vwProjectFundings v
		JOIN Project ap ON ap.ProjectID = v.ProjectID AND ap.IsActive = 1
		JOIN ProjectFunding af ON af.ProjectFundingID = v.ProjectFundingID AND af.IsActive = 1;

	UPDATE SearchResult
	SET Results = NULL, ResultCount = @ResultCount, TotalRelatedProjectCount = @TotalRelatedProjectCount,
		LastBudgetYear = @LastBudgetYear, IsEmailSent = 0
	WHERE SearchCriteriaID = 0;
END
GO

/*************************************************/
/******	Check                              ******/
/*************************************************/
SELECT DB_NAME() AS [Database],
	(SELECT COUNT(*) FROM sys.objects WHERE name IN ('vwActiveProjects', 'RefreshSearchSummaryAllProjects')) AS [Objects (expect 2)],
	(SELECT COUNT(*) FROM dbo.vwActiveProjects) AS [VisibleProjects],
	(SELECT COUNT(*) FROM dbo.Project) AS [AllProjects]
GO

GO

/* ======================================================================
   Step 7 of 9: SetProjectStatus, SetProjectFundingStatus
   ====================================================================== */

/* ---------- ICRP_Schema_Update_ProjectStatus_Procedures.sql ---------- */
/*******************************************************************************************/
/******  Project Active/Inactive status (epic NCIATWP-11791, technical story)          ******/
/******  Part 2 of 2: procedures. Run on icrp_data only, after part 1                   ******/
/******  (ICRP_Schema_Update_ProjectStatus.sql). Undo: ICRP_Schema_Rollback_ProjectStatus.sql ******/
/*******************************************************************************************/
-- Status is only ever changed on the live data (icrp_data). Both procedures:
--   * take a comma-separated list of IDs, e.g. '101,102,103'; unknown IDs are ignored
--   * record who (@ChangedBy, the Manager's Drupal user name, supplied by the server, never by the browser) and when
--   * only touch rows whose status actually changes, so repeating a request keeps the original who/when
--   * return one row: ProjectsUpdated, SubProjectsUpdated
--
-- Cached search results (SearchResultProject) are deliberately left alone: the search, statistics, map and export
-- procedures read Project/ProjectFunding when they run, and NCIATWP-11792/11793 apply the IsActive filter there, so a
-- status change shows up without breaking searches that users already have open. Only the cached unfiltered totals
-- (SearchResult row 0) are recomputed, by RefreshSearchSummaryAllProjects once NCIATWP-11792 has added it.

SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO

----------------------------------------------------------------------------------------------------------
/****** Object:  StoredProcedure [dbo].[SetProjectStatus]                                           ******/
----------------------------------------------------------------------------------------------------------
IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[SetProjectStatus]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[SetProjectStatus]
GO

-- Sets the status of base/parent projects AND all of their sub-projects, in both directions:
-- inactivating a parent inactivates every sub-project; reactivating a parent reactivates every sub-project,
-- including any a Manager had inactivated individually (the Manager adjusts those on the parent's page afterwards).
CREATE PROCEDURE [dbo].[SetProjectStatus]
	@ProjectIDs VARCHAR(MAX),     -- comma-separated base/parent ProjectIDs
	@IsActive BIT,                -- 1 = Active, 0 = Inactive
	@ChangedBy NVARCHAR(100)      -- Drupal user name of the ICRP Manager making the change
AS
BEGIN
	SET NOCOUNT ON;
	SET XACT_ABORT ON;

	IF @IsActive IS NULL OR NULLIF(LTRIM(RTRIM(@ChangedBy)), N'') IS NULL
		THROW 50001, 'SetProjectStatus: @IsActive and @ChangedBy are required.', 1;

	DECLARE @ids TABLE (ProjectID INT PRIMARY KEY);
	INSERT INTO @ids (ProjectID)
		SELECT DISTINCT [Value] FROM dbo.ToIntTable(@ProjectIDs) WHERE [Value] > 0;

	DECLARE @now DATETIME = GETDATE(), @projects INT, @subProjects INT;

	BEGIN TRANSACTION;

	UPDATE p SET IsActive = @IsActive, StatusUpdatedBy = @ChangedBy, StatusUpdatedDate = @now
	FROM dbo.Project p
		JOIN @ids i ON i.ProjectID = p.ProjectID
	WHERE p.IsActive <> @IsActive;
	SET @projects = @@ROWCOUNT;

	UPDATE f SET IsActive = @IsActive, StatusUpdatedBy = @ChangedBy, StatusUpdatedDate = @now
	FROM dbo.ProjectFunding f
		JOIN @ids i ON i.ProjectID = f.ProjectID
	WHERE f.IsActive <> @IsActive;
	SET @subProjects = @@ROWCOUNT;

	COMMIT TRANSACTION;

	-- Keep the Search page's default totals current (procedure added by NCIATWP-11792; skipped until it exists)
	IF @projects + @subProjects > 0 AND OBJECT_ID(N'dbo.RefreshSearchSummaryAllProjects', N'P') IS NOT NULL
		EXEC dbo.RefreshSearchSummaryAllProjects;

	SELECT @projects AS ProjectsUpdated, @subProjects AS SubProjectsUpdated;
END
GO

----------------------------------------------------------------------------------------------------------
/****** Object:  StoredProcedure [dbo].[SetProjectFundingStatus]                                    ******/
----------------------------------------------------------------------------------------------------------
IF  EXISTS (SELECT * FROM sys.objects WHERE object_id = OBJECT_ID(N'[dbo].[SetProjectFundingStatus]') AND type in (N'P', N'PC'))
DROP PROCEDURE [dbo].[SetProjectFundingStatus]
GO

-- Sets the status of individual sub-projects (ProjectFunding rows). The parent project's status never changes here:
-- a parent stays Active unless a Manager inactivates it. Sub-projects of an Inactive parent can't be reactivated
-- individually (reactivate the parent instead); such requests are skipped.
CREATE PROCEDURE [dbo].[SetProjectFundingStatus]
	@ProjectFundingIDs VARCHAR(MAX),  -- comma-separated ProjectFundingIDs
	@IsActive BIT,                    -- 1 = Active, 0 = Inactive
	@ChangedBy NVARCHAR(100)          -- Drupal user name of the ICRP Manager making the change
AS
BEGIN
	SET NOCOUNT ON;
	SET XACT_ABORT ON;

	IF @IsActive IS NULL OR NULLIF(LTRIM(RTRIM(@ChangedBy)), N'') IS NULL
		THROW 50001, 'SetProjectFundingStatus: @IsActive and @ChangedBy are required.', 1;

	DECLARE @ids TABLE (ProjectFundingID INT PRIMARY KEY);
	INSERT INTO @ids (ProjectFundingID)
		SELECT DISTINCT [Value] FROM dbo.ToIntTable(@ProjectFundingIDs) WHERE [Value] > 0;

	DECLARE @subProjects INT;

	UPDATE f SET IsActive = @IsActive, StatusUpdatedBy = @ChangedBy, StatusUpdatedDate = GETDATE()
	FROM dbo.ProjectFunding f
		JOIN @ids i ON i.ProjectFundingID = f.ProjectFundingID
		JOIN dbo.Project p ON p.ProjectID = f.ProjectID
	WHERE f.IsActive <> @IsActive
		AND (@IsActive = 0 OR p.IsActive = 1);
	SET @subProjects = @@ROWCOUNT;

	-- Keep the Search page's default totals current (procedure added by NCIATWP-11792; skipped until it exists)
	IF @subProjects > 0 AND OBJECT_ID(N'dbo.RefreshSearchSummaryAllProjects', N'P') IS NOT NULL
		EXEC dbo.RefreshSearchSummaryAllProjects;

	SELECT 0 AS ProjectsUpdated, @subProjects AS SubProjectsUpdated;
END
GO

GO

/* ======================================================================
   Step 8 of 9: the 33 replaced procedures, at qa 393e7102d
   ====================================================================== */
USE icrp_data;
GO
-- Generated by scripts/local-db/extract-procs.py from the working tree. Run on icrp_data only.

-- AddNewSearchBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[AddNewSearchBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[AddNewSearchBySearchID]
GO
CREATE PROCEDURE [dbo].[AddNewSearchBySearchID]  
@SearchID INT,
@RegionID INT = NULL,
@Country VARCHAR(3) = NULL,
@City VARCHAR(50) = NULL,
@InstitutionID INT = NULL,
@searchCriteriaID INT OUTPUT,  -- return the searchID	
@ResultCount INT OUTPUT  -- return the searchID		
AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	DECLARE @project TABLE
	(ProjectID INT)
		
    IF @SearchID = 0
    BEGIN
        INSERT INTO @project SELECT ProjectID FROM vwActiveProjects
    END
    ELSE
    BEGIN
        ;WITH FilteredSearchResult AS (
            SELECT DISTINCT srp.ProjectID
            FROM SearchResultProject srp
            WHERE srp.SearchCriteriaID = @SearchID
        )
        INSERT INTO @project
        SELECT ProjectID
        FROM FilteredSearchResult
    END


	-- Further drill down - Filter on Region, Country or City
	SELECT p.ProjectID, pf.Projectfundingid, pf.BudgetEndDate INTO #Proj
		FROM @project p
			JOIN ProjectFunding pf ON pf.ProjectID = p.ProjectID AND pf.IsActive = @isActive
			JOIN ProjectFundingInvestigator pi ON pf.ProjectFundingID = pi.ProjectFundingID  -- only get pi			
			JOIN Institution i ON pi.InstitutionID = i.InstitutionID
			JOIN Country c ON i.Country = c.Abbreviation			
		WHERE (@RegionID IS NULL OR @RegionID = c.RegionID) AND (@Country IS NULL OR @Country = i.Country) AND (@City IS NULL OR @City = i.City) AND (@InstitutionID IS NULL OR @InstitutionID = i.InstitutionID)
		
	----------------------------------
	-- Save search criteria
	----------------------------------	
	DECLARE @ProjectIDList VARCHAR(max) = '' 	
	DECLARE @TotalRelatedProjectCount INT
	DECLARE @LastBudgetYear INT

	--SELECT @TotalRelatedProjectCount=COUNT(*) FROM (SELECT DISTINCT Projectfundingid FROM #Proj) pf
	SELECT @TotalRelatedProjectCount = TotalRelatedProjectCount FROM SearchResult WHERE SearchCriteriaID = @SearchID;

	SELECT DISTINCT ProjectID INTO #baseProj FROM #proj	
	SELECT @ResultCount=COUNT(*) FROM #baseProj	
	SELECT @LastBudgetYear=DATEPART(year, MAX(BudgetEndDate)) FROM #proj


	SELECT @ProjectIDList = @ProjectIDList + 
           ISNULL(CASE WHEN LEN(@ProjectIDList) = 0 THEN '' ELSE ',' END + CONVERT( VarChar(20), ProjectID), '')
	FROM #baseProj	

	DECLARE @InstitutionName VARCHAR(250)
	IF @InstitutionID IS NOT NULL
		SELECT @InstitutionName = Name FROM Institution WHERE InstitutionID = @InstitutionID

	IF @SearchID=0
	BEGIN
	INSERT INTO SearchCriteria ([cityList],[countryList],[RegionList], [institution])
		SELECT @City, @Country,@RegionID, @InstitutionName		
	END
	ELSE
	BEGIN	  

		INSERT INTO SearchCriteria ([termSearchType],[terms],[piLastName],[piFirstName],[piORCiD],[awardCode],
			[yearList], [stateList],[fundingOrgList],[cancerTypeList],[projectTypeList],[CSOList], [FundingOrgTypeList], [ChildhoodCancerList], [incomeGroupList],
			[institution], [cityList], [countryList], [RegionList], [ProjectStatus], [ProjectFundingIDList])

			SELECT [termSearchType],[terms],[piLastName],[piFirstName],[piORCiD],[awardCode],
				[yearList], [stateList], [fundingOrgList],[cancerTypeList],[projectTypeList],[CSOList], [FundingOrgTypeList], [ChildhoodCancerList], [incomeGroupList],

				CASE
				WHEN @InstitutionName IS NULL THEN [institution]
				ELSE @InstitutionName END,				
				
				CASE
				WHEN @City IS NULL THEN [cityList]
				ELSE @City END,
				
				CASE
				WHEN @Country IS NULL THEN [countryList]
				ELSE @Country END,

				CASE
				WHEN @RegionID IS NULL THEN [RegionList]
				ELSE @RegionID END,
				[ProjectStatus],  -- NCIATWP-11796: keep the source search's Active/Inactive mode
				[ProjectFundingIDList]  -- NCIATWP-11892		
				
			FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END									 
	SELECT @searchCriteriaID = SCOPE_IDENTITY()		
		
	INSERT INTO SearchResult (SearchCriteriaID, Results,ResultCount, TotalRelatedProjectCount, LastBudgetYear, IsEmailSent) VALUES ( @searchCriteriaID, @ProjectIDList, @ResultCount, @TotalRelatedProjectCount, @LastBudgetYear, 0)	
		-- Insert one row per ProjectID into SearchResultProject
    INSERT INTO SearchResultProject (SearchCriteriaID, ProjectID) SELECT @searchCriteriaID, [VALUE] FROM dbo.ToIntTable(@ProjectIDList);

/*************************/
GO
PRINT 'Deployed AddNewSearchBySearchID'
GO

-- GetMapCitiesBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetMapCitiesBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetMapCitiesBySearchID]
GO
CREATE PROCEDURE [dbo].[GetMapCitiesBySearchID]  
@SearchID INT,
@RegionID INT,
@Country VARCHAR(2),
@AggregatedProjectCount INT OUTPUT,
@AggregatedPICount INT OUTPUT,
@AggregatedCollabCount INT OUTPUT  

AS   
	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL	

	DECLARE @result TABLE
	(
		ProjectID INT
	)

	-- No filters. Return all counts - total related projects = 168423
	IF @SearchID = 0
	BEGIN
		INSERT INTO @result SELECT ProjectID FROM vwActiveProjects
	END
	ELSE  -- filtered results (based on searchID)
	BEGIN		
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID					

		INSERT INTO @result SELECT  [VALUE] AS ProjectID FROM dbo.ToIntTable(@ProjectIDs)

		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,				
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,				
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END
	
	SELECT ProjectID INTO #base FROM @result

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT f.ProjectFundingID, c.RegionID, c.Abbreviation AS Country, i.City, i.State, people.IsPrincipalInvestigator INTO #pf 
	FROM #base b		
		JOIN ProjectFunding f ON b.ProjectID = f.ProjectID AND f.IsActive = 1	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID		
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  (c.Abbreviation = @Country ) AND (c.RegionID = @RegionID) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND			
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS ischildhood FROM dbo.ToIntTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Further filter on other seach criteria - years, cso, cancertype
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))
		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCSO pc ON f.projectFundingID = pc.projectFundingID				
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCancerType pc ON f.projectFundingID = pc.projectFundingID				
			WHERE pc.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	------------------------------------------------------------------------------
	--   Get City Stats in that country
	------------------------------------------------------------------------------
	SELECT City, Country, State, Count(*) AS Count INTO #proj FROM (SELECT DISTINCT City, Country, State, ProjectFundingID FROM #pf) proj GROUP BY Country, City, State
	SELECT City, Country, State, Count(*) AS Count INTO #pi FROM (SELECT City, Country, State, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=1) p GROUP BY Country, City, State
	SELECT City, Country, State, Count(*) AS Count INTO #collab FROM (SELECT DISTINCT City, Country, State, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=0) collab GROUP BY Country, City, State

	-- Return RelatedProject Count, PI Count and collaborator Count by region
	SELECT p.City, p.State,
		CASE ISNULL(p.State, '')
			WHEN '' THEN p.City	ELSE p.City + ', ' + ISNULL(p.State, '') 
		END AS DisplayedCity,
		ISNULL(p.Count, 0) AS TotalRelatedProjectCount, ISNULL(pi.Count,0) AS TotalPICount, ISNULL(c.Count, 0) AS TotalCollaboratorCount, city.Latitude, city.Longitude
		FROM #proj p
			--JOIN Country ctry ON ctry.Abbreviation = p.City
			LEFT JOIN #pi  pi ON p.City = pi.City AND ISNULL(p.State, '')  = ISNULL(pi.State, '')
			LEFT JOIN #collab c ON p.City = c.City	AND ISNULL(p.State, '')  = ISNULL(c.State, '')
			LEFT JOIN lu_City city ON city.Country = @Country AND city.Name = p.CIty AND ISNULL(city.State, '')  = ISNULL(p.State, '')
		ORDER BY p.Count DESC, pi.Count DESC, c.Count DESC, p.City ASC

	SELECT @AggregatedProjectCount= Count(*) FROM (SELECT DISTINCT ProjectFundingID FROM #pf) proj
	SELECT @AggregatedPICount=SUM(Count) FROM #pi	
	SELECT @AggregatedCollabCount=SUM(Count) FROM #collab
GO
PRINT 'Deployed GetMapCitiesBySearchID'
GO

-- GetMapCountriesBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetMapCountriesBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetMapCountriesBySearchID]
GO
CREATE PROCEDURE [dbo].[GetMapCountriesBySearchID]  
@SearchID INT,
@RegionID INT,
@AggregatedProjectCount INT OUTPUT,
@AggregatedPICount INT OUTPUT,
@AggregatedCollabCount INT OUTPUT  
AS   

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL		
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	DECLARE @result TABLE
	(
		ProjectID INT
	)

	-- No filters. Return all counts - total related projects = 168423
	IF @SearchID = 0
	BEGIN
		INSERT INTO @result SELECT ProjectID FROM vwActiveProjects
	END
	ELSE  -- filtered results (based on searchID)
	BEGIN		
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID					

		INSERT INTO @result SELECT  [VALUE] AS ProjectID FROM dbo.ToIntTable(@ProjectIDs)

		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,				
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END

	SELECT ProjectID INTO #base FROM @result

	----------------------------------		
	--   Filter on related projects
	----------------------------------
	SELECT DISTINCT c.RegionID, c.Abbreviation AS Country, i.City, f.ProjectFundingID, people.IsPrincipalInvestigator INTO #pf 
	FROM #base b		
		JOIN ProjectFunding f ON b.ProjectID = f.ProjectID AND f.IsActive = 1	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID		
		JOIN CountryMapLayer cm ON i.country = cm.Country
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE (c.RegionID = @RegionID) AND
			((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
			((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND			
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS ischildhood FROM dbo.ToIntTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Further filter on other seach criteria - years, cso, cancertype
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))
		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCSO pc ON f.projectFundingID = pc.projectFundingID				
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCancerType pc ON f.projectFundingID = pc.projectFundingID				
		WHERE pc.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END


	----------------------------------		
	--   Get Region Stats
	----------------------------------	
	SELECT Country, Count(*) AS Count INTO #proj FROM (SELECT DISTINCT Country, ProjectFundingID FROM #pf) proj GROUP BY Country
	SELECT Country, Count(*) AS Count INTO #pi FROM (SELECT Country, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=1) p GROUP BY Country
	SELECT Country, Count(*) AS Count INTO #collab FROM (SELECT DISTINCT Country, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=0) collab GROUP BY Country

	-- Return RelatedProject Count, PI Count and collaborator Count by region
	SELECT ctry.Name AS Country, ctry.Abbreviation, ISNULL(p.Count, 0) AS TotalRelatedProjectCount, ISNULL(pi.Count,0) AS TotalPICount, ISNULL(c.Count, 0) AS TotalCollaboratorCount, ctry.Latitude, ctry.Longitude
	FROM #proj p
		JOIN Country ctry ON ctry.Abbreviation = p.Country
		LEFT JOIN #pi  pi ON p.Country = pi.Country
		LEFT JOIN #collab c ON p.Country = c.Country		
	ORDER BY p.Count DESC, pi.Count DESC, c.Count DESC, ctry.Name ASC

	SELECT @AggregatedProjectCount= Count(*) FROM (SELECT DISTINCT ProjectFundingID FROM #pf) proj
	SELECT @AggregatedPICount=SUM(Count) FROM #pi	
	SELECT @AggregatedCollabCount=SUM(Count) FROM #collab
GO
PRINT 'Deployed GetMapCountriesBySearchID'
GO

-- GetMapInstitutionsBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetMapInstitutionsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetMapInstitutionsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetMapInstitutionsBySearchID]  
@SearchID INT,
@RegionID INT = NULL,
@Country VARCHAR(2) = NULL,
@City VARCHAR(50) = NULL,
@State VARCHAR(50) = NULL,
@AggregatedProjectCount INT OUTPUT,
@AggregatedPICount INT OUTPUT,
@AggregatedCollabCount INT OUTPUT  
AS   

DECLARE @ProjectIDs VARCHAR(max)	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL	

	DECLARE @result TABLE
	(
		ProjectID INT
	)

	-- No filters. Return all counts - total related projects = 168423
	IF @SearchID = 0
	BEGIN
		INSERT INTO @result SELECT ProjectID FROM vwActiveProjects
	END
	ELSE  -- filtered results (based on searchID)
	BEGIN		
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID					

		INSERT INTO @result SELECT  [VALUE] AS ProjectID FROM dbo.ToIntTable(@ProjectIDs)

		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,				
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,				
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END

	SELECT ProjectID INTO #base FROM @result
	
	----------------------------------		
	--   Find all related projects 
	----------------------------------		
	SELECT DISTINCT i.InstitutionID, i.Name AS Institution, i.City, f.ProjectFundingID, people.IsPrincipalInvestigator INTO #pf 
	FROM #base b		
		JOIN ProjectFunding f ON b.ProjectID = f.ProjectID AND f.IsActive = 1	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID		
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  (@Country IS NULL OR c.Abbreviation = @Country ) AND (@RegionID IS NULL OR c.RegionID = @RegionID) AND (@City IS NULL OR i.City = @City) AND (@State IS NULL OR ISNULL(i.State, '') = ISNULL(@State,'')) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND			
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS ischildhood FROM dbo.ToIntTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Further filter on other seach criteria - years, cso, cancertype
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))
		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCSO pc ON f.projectFundingID = pc.projectFundingID				
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCancerType pc ON f.projectFundingID = pc.projectFundingID				
		WHERE pc.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	SELECT InstitutionID, Institution, Count(*) AS Count INTO #proj FROM (SELECT DISTINCT InstitutionID, Institution, ProjectFundingID FROM #pf) proj GROUP BY InstitutionID, Institution
	SELECT InstitutionID, Institution, Count(*) AS Count INTO #pi FROM (SELECT InstitutionID, Institution, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=1) p GROUP BY InstitutionID, Institution
	SELECT InstitutionID, Institution, Count(*) AS Count INTO #collab FROM (SELECT DISTINCT InstitutionID, Institution, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=0) collab GROUP BY InstitutionID, Institution

	-- Return RelatedProject Count, PI Count and collaborator Count by region
	SELECT p.InstitutionID, p.Institution, ISNULL(p.Count, 0) AS TotalRelatedProjectCount, ISNULL(pi.Count,0) AS TotalPICount, ISNULL(c.Count, 0) AS TotalCollaboratorCount, i.Latitude, i.Longitude--, ctry.Latitude, ctry.Longitude
	FROM #proj p
		--JOIN Country ctry ON ctry.Abbreviation = p.City
		LEFT JOIN #pi  pi ON p.InstitutionID  = pi.InstitutionID
		LEFT JOIN #collab c ON c.InstitutionID = p.InstitutionID
		LEFT JOIN Institution i on p.InstitutionID = i.InstitutionID
	ORDER BY p.Count DESC, pi.Count DESC, c.Count DESC, p.Institution ASC

	SELECT @AggregatedProjectCount= Count(*) FROM (SELECT DISTINCT ProjectFundingID FROM #pf) proj
	SELECT @AggregatedPICount=SUM(Count) FROM #pi	
	SELECT @AggregatedCollabCount=SUM(Count) FROM #collab
GO
PRINT 'Deployed GetMapInstitutionsBySearchID'
GO

-- GetMapRegionsBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetMapRegionsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetMapRegionsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetMapRegionsBySearchID]  
@SearchID INT,
@AggregatedProjectCount INT OUTPUT,
@AggregatedPICount INT OUTPUT,
@AggregatedCollabCount INT OUTPUT  
AS   

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	DECLARE @result TABLE
	(
		ProjectID INT
	)

	-- No filters. Return all counts - total related projects = 168423
	IF @SearchID = 0
	BEGIN
		INSERT INTO @result SELECT ProjectID FROM vwActiveProjects
	END
	ELSE  -- filtered results (based on searchID)
	BEGIN		
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID					

		INSERT INTO @result SELECT  [VALUE] AS ProjectID FROM dbo.ToIntTable(@ProjectIDs)

		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@incomeGroupList =IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END

	SELECT ProjectID INTO #base FROM @result

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT c.RegionID, c.Abbreviation AS Country, i.City, f.ProjectFundingID, people.IsPrincipalInvestigator INTO #pf 
	FROM #base b		
		JOIN ProjectFunding f ON b.ProjectID = f.ProjectID AND f.IsActive = 1	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID		
		JOIN CountryMapLayer cm ON i.country = cm.Country
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  ((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
	 		((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS ischildhood FROM dbo.ToIntTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Further filter on other seach criteria - years, cso, cancertype
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))
		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCSO pc ON f.projectFundingID = pc.projectFundingID				
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct		

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectCancerType pc ON f.projectFundingID = pc.projectFundingID				
			WHERE pc.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	
	------------------------------------------------------------------------------
	--   Get Region Stats
	------------------------------------------------------------------------------
	SELECT RegionID, Count(*) AS Count INTO #proj FROM (SELECT DISTINCT RegionID, ProjectFundingID FROM #pf) proj GROUP BY RegionID
	SELECT RegionID, Count(*) AS Count INTO #pi FROM (SELECT RegionID, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=1) p GROUP BY RegionID
	SELECT RegionID, Count(*) AS Count INTO #collab FROM (SELECT DISTINCT RegionID, ProjectFundingID FROM #pf WHERE IsPrincipalInvestigator=0) collab GROUP BY RegionID

	-- Return RelatedProject Count, PI Count and collaborator Count by region
	SELECT r.RegionID, r.Name AS Region, ISNULL(p.Count, 0) AS TotalRelatedProjectCount, ISNULL(pi.Count,0) AS TotalPICount, ISNULL(c.Count, 0) AS TotalCollaboratorCount, r.Latitude, r.Longitude
	FROM #proj p
		LEFT JOIN #pi  pi ON p.RegionID = pi.RegionID
		LEFT JOIN #collab c ON p.RegionID = c.RegionID
		LEFT JOIN lu_Region r ON p.RegionID = r.RegionID
	ORDER BY p.Count DESC, pi.Count DESC, c.Count DESC, r.Name ASC

	SELECT @AggregatedProjectCount= Count(*) FROM (SELECT DISTINCT ProjectFundingID FROM #pf) proj
	SELECT @AggregatedPICount=SUM(Count) FROM #pi	
	SELECT @AggregatedCollabCount=SUM(Count) FROM #collab
GO
PRINT 'Deployed GetMapRegionsBySearchID'
GO

-- GetProjectAwardStatsBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectAwardStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectAwardStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectAwardStatsBySearchID]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'	
	@ResultCount INT OUTPUT,  -- return the total project count		
	@ResultAmount float OUTPUT  -- return the total project funding amount	
AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
  ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;


	DECLARE @ProjectIDs VARCHAR(max) 
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL
	
	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects			
	END
	ELSE
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
		SELECT 	@YearList = YearList,
				@CountryList = CountryList,
				@incomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END
	
	SELECT ProjectID INTO #proj FROM #Result

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, ext.CalendarYear, ext.CalendarAmount, o.Currency INTO #pf 
	FROM #proj r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN ProjectFundingExt ext ON ext.ProjectFundingID = f.ProjectFundingID
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
	WHERE (@YearList IS NULL) OR (ext.CalendarYear IN (SELECT VALUE AS [CalendarYear] FROM dbo.ToStrTable(@YearList))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))
	 
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------	
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END
	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country	
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	------------------------------------------------------------------------------
	--   Get ProjectType/AwardType Stats
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN	
		
		SELECT CalendarYear AS Year, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #pf GROUP BY CalendarYear 
		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 
		
		SELECT CalendarYear AS Year, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats FROM
		(SELECT f.CalendarYear, (f.CalendarAmount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount  
		FROM #pf f
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t		
		GROUP BY CalendarYear 

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc	
			
	END
GO
PRINT 'Deployed GetProjectAwardStatsBySearchID'
GO

-- GetProjectAwardStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectAwardStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectAwardStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectAwardStatsBySearchIDBase]
    @SearchID INT,
	@Year INT,
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,
	@ResultAmount float OUTPUT
AS
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
BEGIN
	SET NOCOUNT ON;

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------
	;WITH FilteredSearchResult AS (
		SELECT DISTINCT srp.ProjectID
		FROM SearchResultProject srp
		WHERE srp.SearchCriteriaID = @SearchID
	)
	SELECT ProjectID INTO #Result
	FROM FilteredSearchResult;

	DECLARE @ProjectIDs VARCHAR(max);
	DECLARE @CountryList VARCHAR(1000) = NULL;
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL;
	DECLARE @cityList varchar(1000) = NULL;
	DECLARE @stateList varchar(1000) = NULL;
	DECLARE @regionList varchar(100) = NULL;
	DECLARE @Yearlist VARCHAR(1000) = NULL;
	DECLARE @CSOlist VARCHAR(1000) = NULL;
	DECLARE @CancerTypelist VARCHAR(1000) = NULL;
	DECLARE @InvestigatorType varchar(250) = NULL;
	DECLARE @institution varchar(250) = NULL;
	DECLARE @piLastName varchar(50) = NULL;
	DECLARE @piFirstName varchar(50) = NULL;
	DECLARE @piORCiD varchar(50) = NULL;
	DECLARE @FundingOrgTypeList varchar(50) = NULL;
	DECLARE @fundingOrgList varchar(1000) = NULL;
	DECLARE @childhoodcancerList varchar(1000) = NULL;

	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID FROM vwActiveProjects;
	END
	ELSE
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID;

		SELECT @YearList = YearList,
			@CountryList = CountryList,
			@IncomeGroupList = IncomeGroupList,
			@CSOlist = CSOlist,
			@CancerTypelist = CancerTypelist,
			@InvestigatorType = InvestigatorType,
			@institution = institution,
			@piLastName = piLastName,
			@piFirstName = piFirstName,
			@piORCiD = piORCiD,
			@cityList = cityList,
			@stateList = stateList,
			@regionList = regionList,
			@FundingOrgTypeList = FundingOrgTypeList,
			@fundingOrgList = fundingOrgList,
			@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria
		WHERE SearchCriteriaID = @SearchID;
	END

	SELECT ProjectID INTO #proj FROM #Result;

	----------------------------------
	-- Find all related project funding years
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, ext.CalendarYear, ext.CalendarAmount, o.Currency
	INTO #pf
	FROM #proj r
	JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive
	JOIN ProjectFundingExt ext ON ext.ProjectFundingID = f.ProjectFundingID
	JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID
	WHERE ((@YearList IS NULL) OR (ext.CalendarYear IN (SELECT VALUE AS [CalendarYear] FROM dbo.ToStrTable(@YearList))))
		AND ((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList))))
		AND ((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList))))
		AND ((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))));

	------------------------------------------------------------------------------
	-- Exclude project funding records outside of search criteria
	------------------------------------------------------------------------------
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)));

	IF @CancerTypelist IS NOT NULL
	BEGIN
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID;

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct;

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist));
	END

	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation
			WHERE ((@institution IS NULL) OR (i.Name like '%' + @institution + '%'))
				AND ((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0))
				AND ((@piLastName IS NULL) OR (pi.LastName like '%' + @piLastName + '%'))
				AND ((@piFirstName IS NULL) OR (pi.FirstName like '%' + @piFirstName + '%'))
				AND ((@piORCiD IS NULL) OR (pi.ORC_ID like '%' + @piORCiD + '%'))
				AND ((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList))))
				AND ((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList))))
				AND ((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList))))
				AND ((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))
				AND ((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))));

	SELECT DISTINCT projectid, CalendarYear
	INTO #baseProjectYear
	FROM #pf;

	WITH RankedProjectYear AS (
		SELECT
			b.projectid,
			b.CalendarYear,
			f.CalendarAmount,
			f.Currency,
			ROW_NUMBER() OVER (
				PARTITION BY b.projectid, b.CalendarYear
				ORDER BY f.ProjectFundingID
			) AS rn
		FROM #baseProjectYear b
		JOIN #pf f
			ON b.projectid = f.projectid
			AND b.CalendarYear = f.CalendarYear
	)
	SELECT
		projectid,
		CalendarYear,
		CalendarAmount,
		Currency
	INTO #ProjectByYear
	FROM RankedProjectYear
	WHERE rn = 1;

	------------------------------------------------------------------------------
	-- Get award year stats
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN
		SELECT CalendarYear AS [Year], COUNT(distinct projectID) AS [Count], 0 AS USDAmount
		INTO #CountStats
		FROM #ProjectByYear
		GROUP BY CalendarYear;

		SELECT @ResultCount = SUM([Count]) FROM #CountStats;
		SELECT * FROM #CountStats ORDER BY [Count] Desc;
	END
	ELSE
	BEGIN
		SELECT CalendarYear AS [Year], 0 AS [Count], SUM(USDAmount) AS USDAmount
		INTO #AmountStats
		FROM (
			SELECT f.CalendarYear,
				(f.CalendarAmount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount
			FROM #ProjectByYear f
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year = @Year) cr
				ON cr.FromCurrency = f.Currency
		) t
		GROUP BY CalendarYear;

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats;
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc;
	END
END

/******************/
GO
PRINT 'Deployed GetProjectAwardStatsBySearchIDBase'
GO

-- GetProjectCSOStatsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCSOStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCSOStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectCSOStatsBySearchID]
    @SearchID INT,		
    @Year INT,	
    @Type VARCHAR(25) = 'Count',  -- 'Count' or 'Amount'
    @ResultCount INT OUTPUT,  
    @ResultAmount FLOAT OUTPUT  

AS  
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
  ------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
	      -- Filter projects based on SearchID
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;


	DECLARE @ProjectIDs VARCHAR(max)	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
		
		
			SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID	

	END	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, c.categoryName, pc.Relevance, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
		JOIN CSO c ON c.code = pc.csocode	
	 WHERE	((@CSOlist IS NULL) OR (c.Code IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOlist)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	IF @YearList IS NOT NULL
	BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID	
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	----------------------------------		
	--   Get CSO Stats
	----------------------------------
	IF @Type = 'Count'
	BEGIN	
		
		SELECT categoryName, CAST(SUM(Relevance)/100 AS decimal(16,2)) AS Relevance, 0  AS USDAmount, Count(*) AS ProjectCount INTO #CountStats FROM #pf GROUP BY categoryName 
		SELECT @ResultCount = SUM(Relevance) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY Relevance Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT categoryName, SUM(Relevance) AS Relevance, SUM(USDAmount) AS USDAmount INTO #AmountStats 
			FROM (SELECT categoryName, Relevance/100 AS Relevance, 
				     ((Relevance/100) * f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount 
			  FROM #pf f
			  LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t
		GROUP BY categoryName		

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END		
	
/****************************/
GO
PRINT 'Deployed GetProjectCSOStatsBySearchID'
GO

-- GetProjectCSOStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCSOStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCSOStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectCSOStatsBySearchIDBase]
    @SearchID INT,		
    @Year INT,	
    @Type VARCHAR(25) = 'Count',  -- 'Count' or 'Amount'
    @ResultCount INT OUTPUT,  
    @ResultAmount FLOAT OUTPUT  

AS  
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
  ------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
	      -- Filter projects based on SearchID
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;


	DECLARE @ProjectIDs VARCHAR(max)	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
		
		
			SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID	

	END	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, c.categoryName, pc.Relevance, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
		JOIN CSO c ON c.code = pc.csocode	
	 WHERE	((@CSOlist IS NULL) OR (c.Code IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOlist)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	IF @YearList IS NOT NULL
	BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID	
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	----------------------------------		
	--   Get CSO Stats
	----------------------------------

SELECT ProjectID, ProjectFundingID
INTO #baseProject
FROM #pf
GROUP BY ProjectID, ProjectFundingID;

SELECT ProjectID, ProjectFundingID
into #baseProjects
FROM (
  SELECT ProjectID, ProjectFundingID,
         ROW_NUMBER() OVER (PARTITION BY ProjectID ORDER BY ProjectFundingID) AS rn
  FROM #baseproject
) t
WHERE rn = 1;

-- Step 2: Join #baseProject with #pf to get the required columns
SELECT
    pf.ProjectID,
    pf.ProjectFundingID,
    pf.CategoryName AS categoryName,
    pf.amount,
    pf.currency,
    pf.Relevance
Into #baseprojectsCSO
FROM #pf pf
JOIN #baseprojects bp
  ON pf.ProjectID = bp.ProjectID
 AND pf.ProjectFundingID = bp.ProjectFundingID


	IF @Type = 'Count'
	BEGIN	
		
		SELECT categoryName, CAST(SUM(Relevance)/100 AS decimal(16,3)) AS Relevance, 0  AS USDAmount, Count(*) AS ProjectCount INTO #CountStats FROM #baseprojectsCSO GROUP BY categoryName 
		SELECT @ResultCount = SUM(Relevance) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY Relevance Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT categoryName, SUM(Relevance) AS Relevance, SUM(USDAmount) AS USDAmount INTO #AmountStats 
			FROM (SELECT categoryName, Relevance/100 AS Relevance, 
				     ((Relevance/100) * f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount 
			  FROM #baseprojectsCSO f
			  LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t
		GROUP BY categoryName		

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END		
	

    -------------------------------------------------------
  SET ANSI_NULLS ON
/**************************/
GO
PRINT 'Deployed GetProjectCSOStatsBySearchIDBase'
GO

-- GetProjectCSOandCancerTypeExportsBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCSOandCancerTypeExportsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCSOandCancerTypeExportsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectCSOandCancerTypeExportsBySearchID]
     @SearchID INT,
	 @Year INT = NULL,	  -- if null, use the latest currency year available
	 @Type VARCHAR(25) = 'Count' -- Count' or 'Amount'	 
AS   		
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	
	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
	CREATE TABLE #Result (
		ProjectID INT NOT NULL
	)

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL


	IF @Year IS NULL
		SELECT @Year = MAX(Year) FROM CurrencyRate		

	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects
	
	END
	ELSE
	BEGIN		
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		

		INSERT INTO #Result SELECT [VALUE] AS ProjectID FROM dbo.ToIntTable(@ProjectIDs)
		
			SELECT @YearList = YearList,
				@CountryList = CountryList,
				@incomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END	

	-- CancerType Rollups - include all related cancertype IDs if search by roll-up cancer type 
	SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
		FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
		LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

	SELECT DISTINCT cancertypeid INTO #ctlist FROM
	(
		SELECT cancertypeid FROM #ct
		UNION
		SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
	) ct	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, pcso.CSOCode, ct.Name AS CancerType, (pcso.Relevance * pc.Relevance)/10000 AS Relvance, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
		JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID	
		JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pcso ON pcso.ProjectFundingID = f.ProjectFundingID		
	 WHERE	((@CancerTypelist IS NULL) OR (ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))) AND
			((@CSOlist IS NULL) OR (pcso.CSOCode IN (SELECT Value AS CSOCode FROM dbo.ToStrTable(@CSOlist)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))	
						
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
	BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END

	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	----------------------------------		
	-- Get CSO and CancerType matrix
	----------------------------------
	DECLARE   @SQLQuery AS NVARCHAR(MAX)
	DECLARE   @PivotCSOColumns AS NVARCHAR(MAX)  	

	--Get unique values of pivot column  		
	SELECT   @PivotCSOColumns= COALESCE(@PivotCSOColumns + ',','') + QUOTENAME(Code) 
	FROM CSO ORDER BY Code	 
	
	-- Pivot #csosite with one csocode and all cancertype columns
	IF @Type = 'Count'
	BEGIN
		SELECT CSOCode, CancerType, SUM(Relvance) AS ProjectCount INTO #count
		from #pf 
		Group by CSOCode, CancerType
		ORDER BY CSOCode, CancerType	

		SET   @SQLQuery = N'SELECT * INTO #tmp FROM
		(SELECT CancerType, CSOCode, CAST(ProjectCount AS Decimal(18,2)) AS ProjectCount FROM #count) AS c
		PIVOT
		(
			SUM (ProjectCount)
			FOR CSOCode IN (' + @PivotCSOColumns + ')' +
		') AS PivotTable;
		
		SELECT * FROM #tmp ORDER BY CancerType
		'
	END
	ELSE IF @Type = 'Amount'
	BEGIN
		-- Convert amounts to USD
		SELECT CSOCode, CancerType, (ISNULL(Relvance,0)*Amount * ISNULL(cr.ToCurrencyRate, 1)) AS ProjectAmount INTO #usd
		from #pf f
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency	

		-- Convert amounts to USD
		SELECT CSOCode, CancerType, SUM(ProjectAmount) AS ProjectAmount INTO #amount
		from #usd		
		Group by CSOCode, CancerType
		ORDER BY CSOCode, CancerType

		SET   @SQLQuery = N'SELECT * INTO #tmp FROM
		(SELECT CancerType, CSOCode, CAST(ProjectAmount AS Decimal(18,2)) AS ProjectAmount FROM #amount) AS c
		PIVOT
		(
			SUM (ProjectAmount)
				FOR CSOCode IN (' + @PivotCSOColumns + ')' +
		') AS PivotTable;
		
		SELECT * FROM #tmp ORDER BY CancerType
		'		
	END

	----Execute dynamic query		
	EXEC sp_executesql @SQLQuery
GO
PRINT 'Deployed GetProjectCSOandCancerTypeExportsBySearchID'
GO

-- GetProjectCSOsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCSOsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCSOsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectCSOsBySearchID]
      @SearchID INT
AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
      -- Filter projects based on SearchID
	  CREATE TABLE #base (ProjectID INT);
   IF @SearchID = 0
    BEGIN
        INSERT INTO #base SELECT ProjectID FROM vwActiveProjects
    END
    ELSE
    BEGIN
        ;WITH FilteredSearchResult AS (
            SELECT DISTINCT srp.ProjectID
            FROM SearchResultProject srp
            WHERE srp.SearchCriteriaID = @SearchID
        )
        INSERT INTO #base
        SELECT ProjectID
        FROM FilteredSearchResult
    END

	DECLARE @ProjectIDs VARCHAR(max) 

	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
		

		SELECT 	@YearList = YearList,
			@CountryList = CountryList,
			@incomeGroupList = IncomeGroupList,
			@CSOlist = CSOlist,
			@CancerTypelist = CancerTypelist,
			@InvestigatorType = InvestigatorType,
			@institution = institution,
			@piLastName = piLastName,
			@piFirstName = piFirstName,
			@piORCiD = piORCiD,
			@cityList = cityList,
			@stateList = stateList,
			@regionList = regionList,
			@FundingOrgTypeList = FundingOrgTypeList,
			@fundingOrgList = fundingOrgList,
			@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END


	-----------------------------------------------------------		
	--  Get all project funding records
	-----------------------------------------------------------			 
	SELECT f.ProjectID, f.ProjectFundingID, f.AltAwardCode
	INTO #pf 
	FROM #base r
		JOIN ProjectFunding f ON f.ProjectID = r.ProjectID AND f.IsActive = @isActive
	WHERE (@childhoodcancerList IS NULL) OR (f.isChildhood IN (SELECT VALUE AS isChildhood FROM dbo.ToIntTable(@childhoodcancerList)))	

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))
		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.ProjectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.ProjectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT VALUE AS CancerTypeID FROM dbo.ToStrTable(@CancerTypelist)))

	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@incomeGroupList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.ProjectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation				
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@countryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList))))  AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList))))
			)	

	-----------------------------------------------------------		
	--  Get project CSOs
	-----------------------------------------------------------			 
	SELECT pf.ProjectID, pf.ProjectFundingID AS ICRPProjectFundingID, pf.AltAwardCode, cso.CSOCode, cso.Relevance AS CSORelevance	
	FROM #pf pf		
		JOIN ProjectCSO cso ON pf.ProjectFundingID = cso.ProjectFundingID
	ORDER BY pf.ProjectID
	

/*************************/
GO
PRINT 'Deployed GetProjectCSOsBySearchID'
GO

-- GetProjectCancerTypeStatsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCancerTypeStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCancerTypeStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectCancerTypeStatsBySearchID]
    @SearchID INT,	
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the total relevances	
	@ResultAmount float OUTPUT  -- return the total amounts

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects
	
	END
	ELSE
	BEGIN
		SELECT @ResultCount=ResultCount, @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
			
			SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END

	--SELECT ProjectID INTO #proj FROM @Result

	-- CancerType Rollups - include all related cancertype IDs if search by roll-up cancer type 
	SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
		FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
		LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

	SELECT DISTINCT cancertypeid INTO #ctlist FROM
	(
		SELECT cancertypeid FROM #ct
		UNION
		SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
	) ct	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, ct.Name AS CancerType, pc.Relevance, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
		JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID	
	 WHERE	((@CancerTypelist IS NULL) OR (ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))

	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country	
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	----------------------------------		
	--   Get CancerType Stats
	----------------------------------
	IF @Type = 'Count'
	BEGIN	
		
		SELECT CancerType, CAST(SUM(Relevance)/100 AS decimal(16,2)) AS Relevance, 0  AS USDAmount, Count(*) AS ProjectCount INTO #CountStats FROM #pf GROUP BY CancerType 
		SELECT @ResultCount = SUM(Relevance) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY Relevance Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT CancerType, SUM(Relevance) AS Relevance, SUM(USDAmount) AS USDAmount INTO #AmountStats 
			FROM (SELECT CancerType, Relevance/100 AS Relevance, 
				     ((Relevance/100) * f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount 
			  FROM #pf f
			  LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t
		GROUP BY CancerType	

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END		

/*********************************/
GO
PRINT 'Deployed GetProjectCancerTypeStatsBySearchID'
GO

-- GetProjectCancerTypeStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCancerTypeStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCancerTypeStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectCancerTypeStatsBySearchIDBase]
    @SearchID INT,	
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the total relevances	
	@ResultAmount float OUTPUT  -- return the total amounts

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects
	
	END
	ELSE
	BEGIN
		SELECT @ResultCount=ResultCount, @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
			
			SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END

	--SELECT ProjectID INTO #proj FROM @Result

	-- CancerType Rollups - include all related cancertype IDs if search by roll-up cancer type 
	SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
		FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
		LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

	SELECT DISTINCT cancertypeid INTO #ctlist FROM
	(
		SELECT cancertypeid FROM #ct
		UNION
		SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
	) ct	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, ct.Name AS CancerType, pc.Relevance, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
		JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID	
	 WHERE	((@CancerTypelist IS NULL) OR (ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))

	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country	
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	----------------------------------		
	--   Get CancerType Stats
	----------------------------------

--- GET the baseproject

SELECT ProjectID, ProjectFundingID
INTO #baseProject
FROM #pf
GROUP BY ProjectID, ProjectFundingID;

SELECT ProjectID, ProjectFundingID
into #baseProjects
FROM (
  SELECT ProjectID, ProjectFundingID,
         ROW_NUMBER() OVER (PARTITION BY ProjectID ORDER BY ProjectFundingID) AS rn
  FROM #baseproject
) t
WHERE rn = 1;

-- Step 2: Join #baseProject with #pf to get the required columns
SELECT
    pf.ProjectID,
    pf.ProjectFundingID,
    pf.CancerType,
    pf.amount,
    pf.currency,
    pf.Relevance
Into #baseprojectsCancerType
FROM #pf pf
JOIN #baseprojects bp
  ON pf.ProjectID = bp.ProjectID
 AND pf.ProjectFundingID = bp.ProjectFundingID

 -------------------------------------------------
	IF @Type = 'Count'
	BEGIN	
		
		SELECT CancerType, CAST(SUM(Relevance)/100 AS decimal(16,2)) AS Relevance, 0  AS USDAmount, Count(*) AS ProjectCount INTO #CountStats FROM #baseprojectsCancerType GROUP BY CancerType 
		SELECT @ResultCount = SUM(Relevance) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY Relevance Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT CancerType, SUM(Relevance) AS Relevance, SUM(USDAmount) AS USDAmount INTO #AmountStats 
			FROM (SELECT CancerType, Relevance/100 AS Relevance, 
				     ((Relevance/100) * f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount 
			  FROM #baseprojectsCancerType f
			  LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t
		GROUP BY CancerType	

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END		


/*******************/
GO
PRINT 'Deployed GetProjectCancerTypeStatsBySearchIDBase'
GO

-- GetProjectCancerTypesBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCancerTypesBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCancerTypesBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectCancerTypesBySearchID]
     @SearchID INT	
	 
AS  
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
	
	DECLARE @ProjectIDs VARCHAR(max) 

	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL 
      -- Filter projects based on SearchID
CREATE TABLE #base (ProjectID INT);
   IF @SearchID = 0
    BEGIN
        INSERT INTO #base SELECT ProjectID FROM vwActiveProjects
    END
    ELSE
    BEGIN
        ;WITH FilteredSearchResult AS (
            SELECT DISTINCT srp.ProjectID
            FROM SearchResultProject srp
            WHERE srp.SearchCriteriaID = @SearchID
        )
        INSERT INTO #base
        SELECT ProjectID
        FROM FilteredSearchResult
    END
	
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		

		SELECT 	@YearList = YearList,
			@CountryList = CountryList,
			@incomeGroupList = IncomeGroupList,
			@CSOlist = CSOlist,
			@CancerTypelist = CancerTypelist,
			@InvestigatorType = InvestigatorType,
			@institution = institution,
			@piLastName = piLastName,
			@piFirstName = piFirstName,
			@piORCiD = piORCiD,
			@cityList = cityList,
			@stateList = stateList,
			@regionList = regionList,
			@FundingOrgTypeList = FundingOrgTypeList,
			@fundingOrgList = fundingOrgList,
			@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END


	-----------------------------------------------------------		
	--  Get all project funding records
	-----------------------------------------------------------			 
	SELECT f.ProjectID, f.ProjectFundingID, f.AltAwardCode
	INTO #pf 
	FROM #base r
		JOIN ProjectFunding f ON f.ProjectID = r.ProjectID AND f.IsActive = @isActive
	WHERE (@childhoodcancerList IS NULL) OR (f.isChildhood IN (SELECT VALUE AS isChildhood FROM dbo.ToIntTable(@childhoodcancerList)))
	
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))
		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.ProjectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.ProjectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT VALUE AS CancerTypeID FROM dbo.ToStrTable(@CancerTypelist)))

	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@incomeGroupList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.ProjectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation				
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList))))
			)	
							 
	-----------------------------------------------------------		
	--  Get project CancerTypes
	-----------------------------------------------------------			 
	SELECT pf.ProjectID, pf.ProjectFundingID AS ICRPProjectFundingID, pf.AltAwardCode, ct.ICRPCode, ct.Name AS CancerType, pct.Relevance AS Relevance
	FROM #pf pf		
		JOIN (SELECT * FROM ProjectCancerType WHERE ISNULL(RelSource, '')='S') pct ON pf.ProjectFundingID = pct.ProjectFundingID
		JOIN CancerType ct ON ct.CancerTypeID = pct.CancerTypeID
	ORDER BY pf.ProjectID
	
/***************************/
GO
PRINT 'Deployed GetProjectCancerTypesBySearchID'
GO

-- GetProjectChildhoodCancerStatsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectChildhoodCancerStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectChildhoodCancerStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectChildhoodCancerStatsBySearchID]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'	
	@ResultCount INT OUTPUT,  -- return the searchID
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

  	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
		      -- Filter projects based on SearchID
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;


	DECLARE @ProjectIDs VARCHAR(max) 
	DECLARE @ProjectTypeList VARCHAR(1000) = NULL
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL
	
	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE
	BEGIN
		SELECT @ResultCount=ResultCount, @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
				
		SELECT @ProjectTypeList = ProjectTypeList,
				@YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
		
	END	
	
	-------------------------------------------------------------------		
	--   Find all related projects (project funding records)
	-------------------------------------------------------------------		
	SELECT f.ProjectID, f.IsChildhood, f.ProjectFundingID, f.Amount, o.Currency INTO #pf 
	FROM #Result r
		JOIN Project p ON r.ProjectID = p.ProjectID	
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive			
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
	WHERE 	((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))
	 
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country	
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	------------------------------------------------------------------------------
	--   Get ProjectType/AwardType Stats
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN	
		
		SELECT 
			CASE IsChildhood 
				WHEN 1 THEN 'Childhood Cancer: Yes' 
				WHEN 2 THEN 'Childhood Cancer: Partially' 
				ELSE 'Childhood Cancer: No'   -- value = 0
			END AS IsChildhood, 
			COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats 
		FROM #pf 
		GROUP BY IsChildhood 

		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 
		SELECT CASE IsChildhood
				WHEN 1 THEN 'Childhood Cancer: Yes' 
				WHEN 2 THEN 'Childhood Cancer: Partially' 
				ELSE 'Childhood Cancer: No'   -- value = 0
			END AS IsChildhood, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats	FROM 
		(SELECT f.IsChildhood, (f.amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount 
			FROM #pf f		
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t					
		GROUP BY IsChildhood

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	
	
/*************************/
GO
PRINT 'Deployed GetProjectChildhoodCancerStatsBySearchID'
GO

-- GetProjectChildhoodCancerStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectChildhoodCancerStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectChildhoodCancerStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectChildhoodCancerStatsBySearchIDBase]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'	
	@ResultCount INT OUTPUT,  -- return the searchID
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

  	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
		      -- Filter projects based on SearchID
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;


	DECLARE @ProjectIDs VARCHAR(max) 
	DECLARE @ProjectTypeList VARCHAR(1000) = NULL
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL
	
	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE
	BEGIN
		SELECT @ResultCount=ResultCount, @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
				
		SELECT @ProjectTypeList = ProjectTypeList,
				@YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
		
	END	
	
	-------------------------------------------------------------------		
	--   Find all related projects (project funding records)
	-------------------------------------------------------------------		
	SELECT f.ProjectID, f.IsChildhood, f.ProjectFundingID, f.Amount, o.Currency INTO #pf 
	FROM #Result r
		JOIN Project p ON r.ProjectID = p.ProjectID	
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive			
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
	WHERE 	((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))
	 
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID
				JOIN CountryMapLayer cm ON i.country = cm.Country	
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	------------------------------------------------------------------------------
	--   Get ProjectType/AwardType Stats
	------------------------------------------------------------------------------


    SELECT DISTINCT projectid
    INTO #baseProjectIDs
    FROM (
        SELECT DISTINCT ProjectFundingID, projectid
        FROM #pf
    ) AS SubQuery;

WITH RankedProjects AS (
    SELECT 
        b.projectid,
        f.IsChildhood,
        f.amount,
        f.currency,
        ROW_NUMBER() OVER (
            PARTITION BY b.projectid 
            ORDER BY f.IsChildhood, f.ProjectFundingID
        ) AS rn
    FROM #baseProjectIDs b
    JOIN #pf f
        ON b.projectid = f.projectid
)
SELECT 
    projectid,
    IsChildhood,
    amount,
    currency
INTO #ProjectWithChildhood
FROM RankedProjects
WHERE rn = 1;

	IF @Type = 'Count'
	BEGIN	
		
		SELECT 
			CASE IsChildhood 
				WHEN 1 THEN 'Childhood Cancer: Yes' 
				WHEN 2 THEN 'Childhood Cancer: Partially' 
				ELSE 'Childhood Cancer: No'   -- value = 0
			END AS IsChildhood, 
			COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats 
		FROM #ProjectWithChildhood 
		GROUP BY IsChildhood 

		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 
		SELECT CASE IsChildhood
				WHEN 1 THEN 'Childhood Cancer: Yes' 
				WHEN 2 THEN 'Childhood Cancer: Partially' 
				ELSE 'Childhood Cancer: No'   -- value = 0
			END AS IsChildhood, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats	FROM 
		(SELECT f.IsChildhood, (f.amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount 
			FROM #ProjectWithChildhood f		
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t					
		GROUP BY IsChildhood

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	
	
/*************************/
GO
PRINT 'Deployed GetProjectChildhoodCancerStatsBySearchIDBase'
GO

-- GetProjectCollaboratorsBysearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCollaboratorsBysearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCollaboratorsBysearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectCollaboratorsBysearchID]   
    @SearchID INT
AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
  ------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	


	DECLARE @ProjectIDs VARCHAR(max) 

	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL	
	
          -- Filter projects based on SearchID
CREATE TABLE #base (ProjectID INT);
   IF @SearchID = 0
    BEGIN
        INSERT INTO #base SELECT ProjectID FROM vwActiveProjects
    END
    ELSE
    BEGIN
        ;WITH FilteredSearchResult AS (
            SELECT DISTINCT srp.ProjectID
            FROM SearchResultProject srp
            WHERE srp.SearchCriteriaID = @SearchID
        )
        INSERT INTO #base
        SELECT ProjectID
        FROM FilteredSearchResult
    END
	
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
	
		SELECT 	@YearList = YearList,
			@CountryList = CountryList,
			@CSOlist = CSOlist,
			@CancerTypelist = CancerTypelist,
			@InvestigatorType = InvestigatorType,
			@institution = institution,
			@piLastName = piLastName,
			@piFirstName = piFirstName,
			@piORCiD = piORCiD,
			@cityList = cityList,
			@stateList = stateList,
			@regionList = regionList,
			@FundingOrgTypeList = FundingOrgTypeList,
			@fundingOrgList = fundingOrgList,
			@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END
	


	-----------------------------------------------------------		
	--  Get all project funding records
	-----------------------------------------------------------			 
	SELECT f.ProjectID, f.ProjectFundingID, f.AltAwardCode, f.isChildhood
	INTO #pf 
	FROM #base r
		JOIN ProjectFunding f ON f.ProjectID = r.ProjectID AND f.IsActive = @isActive
		
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))
		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.ProjectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.ProjectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT VALUE AS CancerTypeID FROM dbo.ToStrTable(@CancerTypelist)))	

	-----------------------------------------------------------		
	--  Get project Collaborators
	-----------------------------------------------------------			 
	SELECT f.ProjectID, f.ProjectFundingID AS ICRPProjectFundingID, f.AltAwardCode, pi.LastName, pi.FirstName, i.Name AS Institution, i.City, i.State, i.Country, l.Name AS Region	
	FROM #pf f	
		JOIN ProjectFundingInvestigator pi ON f.ProjectFundingID = pi.ProjectFundingID
		JOIN Institution i ON i.InstitutionID = pi.InstitutionID
		JOIN Country c ON i.Country = c.Abbreviation
		JOIN lu_Region l ON c.RegionID = l.RegionID
	WHERE	(pi.IsPrincipalInvestigator = 0) AND
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@childhoodcancerList IS NULL) OR (f.isChildhood IN (SELECT VALUE AS isChildhood FROM dbo.ToIntTable(@childhoodcancerList))))
	ORDER BY f.ProjectID, f.ProjectFundingID

/******************************/
GO
PRINT 'Deployed GetProjectCollaboratorsBysearchID'
GO

-- GetProjectCountryStatsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCountryStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCountryStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectCountryStatsBySearchID]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the searchID		
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
  ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0  -- all projects
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE  -- with filters by searchID
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
			-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END
		
	SELECT ProjectID INTO #proj FROM #Result

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT f.ProjectID, f.ProjectFundingID, f.Amount, pii.Country, o.Currency INTO #pf 
	FROM #proj r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID	
		JOIN CountryMapLayer cm ON i.country = cm.Country AND cm.MapLayerID = 4
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  ((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
			((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	------------------------------------------------------------------------------
	--   Get Stats
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN		
		
		SELECT country, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #pf GROUP BY country 
		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT country, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats FROM
		(SELECT f.country, CAST((f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS Decimal(18,2)) AS USDAmount 
		FROM #pf f
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t		
		GROUP BY country 
		
		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	

/*************************/
GO
PRINT 'Deployed GetProjectCountryStatsBySearchID'
GO

-- GetProjectCountryStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectCountryStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectCountryStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectCountryStatsBySearchIDBase]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the searchID		
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
  ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0  -- all projects
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE  -- with filters by searchID
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
			-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END
		
	SELECT ProjectID INTO #proj FROM #Result

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT f.ProjectID, f.ProjectFundingID, f.Amount, pii.Country, o.Currency INTO #pf 
	FROM #proj r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID	
		JOIN CountryMapLayer cm ON i.country = cm.Country AND cm.MapLayerID = 4
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  ((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
			((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END


    SELECT DISTINCT projectid
    INTO #baseProjectIDs
    FROM (
        SELECT DISTINCT ProjectFundingID, projectid
        FROM #pf
    ) AS SubQuery;

WITH RankedProjects AS (
    SELECT 
        b.projectid,
        f.Country,
        f.amount,
        f.currency,
        ROW_NUMBER() OVER (
            PARTITION BY b.projectid 
            ORDER BY f.Country, f.ProjectFundingID
        ) AS rn
    FROM #baseProjectIDs b
    JOIN #pf f
        ON b.projectid = f.projectid
)
SELECT 
    projectid,
    Country,
    amount,
    currency
INTO #ProjectWithCountry
FROM RankedProjects
WHERE rn = 1;
	------------------------------------------------------------------------------
	--   Get Stats
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN		
		
		SELECT country, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #ProjectWithCountry GROUP BY country 
		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT country, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats FROM
		(SELECT f.country, CAST((f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS Decimal(18,2)) AS USDAmount 
		FROM #ProjectWithCountry f
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t		
		GROUP BY country 
		
		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	

/*****************/
GO
PRINT 'Deployed GetProjectCountryStatsBySearchIDBase'
GO

-- GetProjectDetail  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectDetail]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectDetail]
GO
CREATE PROCEDURE [dbo].[GetProjectDetail]
    @ProjectID INT    
AS   
 -- Get the project's earliest funding (min ProjectFundingID), preferring an active sub-project so the public never
 -- sees an inactive sub-project's title, abstract, cancer types or CSO codes (NCIATWP-11797). An inactive project, which
 -- only ICRP Managers can open, has no active sub-project and falls back to its earliest funding. (The CASE avoids NULLs
 -- inside MIN, so no ANSI 'Null value is eliminated' warning reaches the PHP caller.)
SELECT f.Title, mf.ProjectFundingID AS LastProjectFundingID, p.AwardCode, p.ProjectStartDate, p.ProjectEndDate, f.IsChildhood, a.TechAbstract AS TechAbstract, a.PublicAbstract AS PublicAbstract, f.MechanismCode + ' - ' + f.MechanismTitle AS FundingMechanism 
FROM Project p	
	JOIN (SELECT ProjectID, ISNULL(NULLIF(MIN(CASE WHEN IsActive = 1 THEN ProjectFundingID ELSE 2147483647 END), 2147483647), MIN(ProjectFundingID)) AS ProjectFundingID
		FROM ProjectFunding WHERE ProjectID = @ProjectID GROUP BY ProjectID) mf ON p.ProjectID = mf.ProjectID
	JOIN ProjectFunding f ON f.ProjectFundingID = mf.ProjectFundingID	
	LEFT JOIN ProjectAbstract a ON f.ProjectAbstractID = a.ProjectAbstractID
WHERE p.ProjectID = @ProjectID
GO
PRINT 'Deployed GetProjectDetail'
GO

-- GetProjectExportsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectExportsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectExportsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectExportsBySearchID]
    @SearchID INT,
    @IncludeAbstract INT = 0,
    @SiteURL VARCHAR(250) = 'https://www.icrpartnership.org/project/',
    @Year SMALLINT = NULL
AS
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
BEGIN
    SET NOCOUNT ON;

    -- Declare variables
    DECLARE @CountryList VARCHAR(1000) = NULL,
            @IncomeGroupList VARCHAR(1000) = NULL,
            @CityList VARCHAR(1000) = NULL,
            @StateList VARCHAR(1000) = NULL,
            @RegionList VARCHAR(100) = NULL,
            @YearList VARCHAR(1000) = NULL,
            @CSOList VARCHAR(1000) = NULL,
            @CancerTypeList VARCHAR(1000) = NULL,
            @InvestigatorType VARCHAR(250) = NULL,
            @Institution VARCHAR(250) = NULL,
            @PiLastName VARCHAR(50) = NULL,
            @PiFirstName VARCHAR(50) = NULL,
            @PiORCiD VARCHAR(50) = NULL,
            @FundingOrgTypeList VARCHAR(50) = NULL,
            @FundingOrgList VARCHAR(1000) = NULL,
            @ChildhoodCancerList VARCHAR(1000) = NULL;

    -- Set default year if not provided
    IF @Year IS NULL
        SELECT @Year = MAX(Year) FROM CurrencyRate;

    -- Retrieve search criteria
    SELECT @YearList = YearList,
           @CountryList = CountryList,
           @IncomeGroupList = IncomeGroupList,
           @CSOList = CSOList,
           @CancerTypeList = CancerTypeList,
           @InvestigatorType = InvestigatorType,
           @Institution = Institution,
           @PiLastName = PiLastName,
           @PiFirstName = PiFirstName,
           @PiORCiD = PiORCiD,
           @CityList = CityList,
           @StateList = StateList,
           @RegionList = RegionList,
           @FundingOrgTypeList = FundingOrgTypeList,
           @FundingOrgList = FundingOrgList,
           @ChildhoodCancerList = ChildhoodCancerList
    FROM SearchCriteria
    WHERE SearchCriteriaID = @SearchID;

    -- Filter projects based on SearchID
    CREATE TABLE #base (ProjectID INT);
    IF @SearchID = 0
    BEGIN
        INSERT INTO #base SELECT ProjectID FROM vwActiveProjects
    END
    ELSE
    BEGIN
        ;WITH FilteredSearchResult AS (
            SELECT DISTINCT srp.ProjectID
            FROM SearchResultProject srp
            WHERE srp.SearchCriteriaID = @SearchID
        )
        INSERT INTO #base
        SELECT ProjectID
        FROM FilteredSearchResult
    END

    -- Retrieve project funding details
    SELECT DISTINCT 
        p.ProjectID,
        f.ProjectFundingID,
        f.Title AS AwardTitle,
        CAST(NULL AS VARCHAR(100)) AS AwardType,
        p.AwardCode,
        f.Source_ID,
        f.AltAwardCode,
        f.Category AS FundingCategory,
        CASE f.IsChildhood 
            WHEN 1 THEN 'Yes' 
            WHEN 2 THEN 'Partially' 
            WHEN 0 THEN 'No' 
            ELSE '' 
        END AS IsChildhood,
        p.ProjectStartDate AS AwardStartDate,
        p.ProjectEndDate AS AwardEndDate,
        f.BudgetStartDate,
        f.BudgetEndDate,
        CAST(f.Amount AS DECIMAL(18, 2)) AS AwardAmount,
        CASE f.IsAnnualized WHEN 1 THEN 'A' ELSE 'L' END AS FundingIndicator,
        o.Currency,
        f.MechanismTitle AS FundingMechanism,
        f.MechanismCode AS FundingMechanismCode,
        o.SponsorCode,
        o.Name AS FundingOrg,
        o.Type AS FundingOrgType,
        d.Name AS FundingDiv,
        d.Abbreviation AS FundingDivAbbr,
        f.FundingContact,
        pi.LastName AS PiLastName,
        pi.FirstName AS PiFirstName,
        pi.ORC_ID AS PiORCID,
        i.Name AS Institution,
        i.City,
        i.State,
        i.Country,
        l.Name AS Region,
        @SiteURL + CAST(p.ProjectID AS VARCHAR(10)) AS ICRPURL,
        CASE WHEN @IncludeAbstract = 1 THEN a.TechAbstract ELSE NULL END AS TechAbstract
    INTO #pf
    FROM #base r
    JOIN Project p ON r.ProjectID = p.ProjectID
    JOIN ProjectFunding f ON p.ProjectID = f.ProjectID AND f.IsActive = @isActive
    JOIN FundingOrg o ON o.FundingOrgID = f.FundingOrgID
    JOIN ProjectFundingInvestigator pi ON pi.ProjectFundingID = f.ProjectFundingID AND pi.IsPrincipalInvestigator = 1
    JOIN Institution i ON i.InstitutionID = pi.InstitutionID
    JOIN CountryMapLayer cm ON i.Country = cm.Country
    JOIN Country c ON c.Abbreviation = i.Country
    JOIN lu_Region l ON c.RegionID = l.RegionID
    LEFT JOIN ProjectAbstract a ON a.ProjectAbstractID = f.ProjectAbstractID
    LEFT JOIN FundingDivision d ON d.FundingDivisionID = f.FundingDivisionID
    WHERE (@FundingOrgList IS NULL OR o.FundingOrgID IN (SELECT VALUE FROM dbo.ToStrTable(@FundingOrgList)))
      AND (@FundingOrgTypeList IS NULL OR o.Type IN (SELECT VALUE FROM dbo.ToStrTable(@FundingOrgTypeList)))
      AND (@Institution IS NULL OR i.Name LIKE '%' + @Institution + '%')
      AND (@InvestigatorType IS NULL OR 
           (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR 
           (@InvestigatorType = 'Collab' AND pi.IsPrincipalInvestigator = 0))
      AND (@PiLastName IS NULL OR pi.LastName LIKE '%' + @PiLastName + '%')
      AND (@PiFirstName IS NULL OR pi.FirstName LIKE '%' + @PiFirstName + '%')
      AND (@PiORCiD IS NULL OR pi.ORC_ID LIKE '%' + @PiORCiD + '%')
      AND (@CountryList IS NULL OR i.Country IN (SELECT VALUE FROM dbo.ToStrTable(@CountryList)))
      AND (@IncomeGroupList IS NULL OR cm.[VALUE] IN (SELECT VALUE FROM dbo.ToStrTable(@IncomeGroupList)))
      AND (@CityList IS NULL OR i.City IN (SELECT VALUE FROM dbo.ToStrTable(@CityList)))
      AND (@StateList IS NULL OR i.State IN (SELECT VALUE FROM dbo.ToStrTable(@StateList)))
      AND (@RegionList IS NULL OR c.RegionID IN (SELECT VALUE FROM dbo.ToStrTable(@RegionList)))
      AND (@ChildhoodCancerList IS NULL OR f.IsChildhood IN (SELECT VALUE FROM dbo.ToStrTable(@ChildhoodCancerList)));

    -- Apply Year, CSO, and CancerType filters
    IF @YearList IS NOT NULL
    BEGIN
        DELETE FROM #pf
        WHERE ProjectFundingID NOT IN (
            SELECT ext.ProjectFundingID
            FROM ProjectFundingExt ext
            WHERE ext.CalendarYear IN (SELECT VALUE FROM dbo.ToStrTable(@YearList))
        );
    END;

    IF @CSOList IS NOT NULL
    BEGIN
        DELETE FROM #pf
        WHERE ProjectFundingID NOT IN (
            SELECT pc.ProjectFundingID
            FROM ProjectCSO pc
            WHERE pc.CSOCode IN (SELECT VALUE FROM dbo.ToStrTable(@CSOList))
        );
    END;

    IF @CancerTypeList IS NOT NULL
    BEGIN
        DELETE FROM #pf
        WHERE ProjectFundingID NOT IN (
            SELECT pct.ProjectFundingID
            FROM ProjectCancerType pct
            WHERE pct.CancerTypeID IN (
                SELECT CancerTypeID
                FROM dbo.ToIntTable(@CancerTypeList)
            )
        );
    END;

    -- Update AwardType with concatenated ProjectTypes
UPDATE pf 
SET AwardType = pt.AwardTypes
FROM #pf pf
JOIN (
    SELECT ProjectID,
           STUFF((
               SELECT ', ' + CAST(pt2.ProjectType AS NVARCHAR(50))
               FROM Project_ProjectType pt2
               WHERE pt2.ProjectID = pt1.ProjectID
               FOR XML PATH(''), TYPE).value('.', 'NVARCHAR(MAX)'), 1, 2, '') AS AwardTypes
    FROM Project_ProjectType pt1
    GROUP BY ProjectID
) pt ON pf.ProjectID = pt.ProjectID;


    -- Generate dynamic pivot query
    DECLARE @SQLQuery NVARCHAR(MAX),
            @PivotColumns NVARCHAR(MAX);

    SELECT @PivotColumns = STRING_AGG(QUOTENAME(CalendarYear), ',')
    FROM (
        SELECT DISTINCT CalendarYear
        FROM ProjectFundingExt
        
        WHERE ProjectFundingID IN (SELECT ProjectFundingID FROM #pf)
    ) AS Years;

    SET @SQLQuery = '
    SELECT * FROM (
        SELECT
            pf.ProjectID as ICRPProjectID,
            pf.ProjectFundingID as ICRPProjectFundingID,
            pf.AwardTitle,
            pf.AwardType,
            pf.AwardCode,
            pf.Source_ID,
            pf.AltAwardCode,
            pf.FundingCategory,
            pf.IsChildhood,
            pf.AwardStartDate,
            pf.AwardEndDate,
            pf.BudgetStartDate,
            pf.BudgetEndDate,
            pf.AwardAmount,
            pf.Currency,
            pf.FundingIndicator,
            pf.FundingMechanism,
            pf.FundingMechanismCode,
            pf.SponsorCode,
            pf.FundingOrg,
            pf.FundingOrgType,
            pf.FundingDiv,
            pf.FundingDivAbbr,
            pf.FundingContact,
            pf.PiLastName,
            pf.PiFirstName,
            pf.PiORCID,
            pf.Institution,
            pf.City,
            pf.State,
            pf.Country,
            pf.Region,
            pf.ICRPURL' +
            CASE WHEN @IncludeAbstract = 1 THEN ', pf.TechAbstract' ELSE '' END + ' as icrpURL,
            ext.CalendarYear,
            ext.CalendarAmount
        FROM #pf pf
        JOIN ProjectFundingExt ext ON pf.ProjectFundingID = ext.ProjectFundingID
    ) AS SourceTable
    PIVOT (
        SUM(CalendarAmount)
        FOR CalendarYear IN (' + @PivotColumns + ')
    ) AS PivotTable;';

    EXEC sp_executesql @SQLQuery;

    -- Cleanup
    DROP TABLE IF EXISTS #base, #pf;
END;
/******************/
GO
PRINT 'Deployed GetProjectExportsBySearchID'
GO

-- GetProjectExportsSingleBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectExportsSingleBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectExportsSingleBySearchID]
GO
CREATE  PROCEDURE [dbo].[GetProjectExportsSingleBySearchID]
  @SearchID INT,
  @IncludeAbstract bit  = 0,
  @SiteURL varchar(250) = 'https://www.icrpartnership.org/project/',
  @Year smallint = NULL
	  
AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	IF @Year IS NULL
		SELECT @Year = MAX(Year) FROM CurrencyRate	

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
	DECLARE @Result TABLE (
		ProjectID INT NOT NULL
	)

	DECLARE @ProjectIDs VARCHAR(max) 

	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0
	BEGIN
		INSERT INTO @Result SELECT DISTINCT v.ProjectID FROM vwProjectFundings v JOIN ProjectFunding af ON af.ProjectFundingID = v.ProjectFundingID AND af.IsActive = @isActive		
	END
	ELSE
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
		INSERT INTO @Result SELECT [VALUE] AS ProjectID FROM dbo.ToIntTable(@ProjectIDs)

		SELECT 	@YearList = YearList,
			@CountryList = CountryList,
			@incomeGroupList = IncomeGroupList,
			@CSOlist = CSOlist,
			@CancerTypelist = CancerTypelist,
			@InvestigatorType = InvestigatorType,
			@institution = institution,
			@piLastName = piLastName,
			@piFirstName = piFirstName,
			@piORCiD = piORCiD,
			@cityList = cityList,
			@stateList = stateList,
			@regionList = regionList,
			@FundingOrgTypeList = FundingOrgTypeList,
			@fundingOrgList = fundingOrgList,
			@childhoodcancerList = childhoodcancerList
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID

	END		

	SELECT ProjectID INTO #base FROM @Result

	-----------------------------------------------------------		
	--  Get all related projects with dolloar amounts
	-----------------------------------------------------------		
	SELECT DISTINCT p.ProjectID, f.ProjectFundingID, f.Title AS AwardTitle, CAST(NULL AS VARCHAR(100)) AS AwardType, p.AwardCode, f.Source_ID, f.AltAwardCode, f.Category AS FundingCategory,
		CASE f.IsChildhood 
		   WHEN 1 THEN 'Yes' 
		   WHEN 2 THEN 'Partially' 
		   WHEN 0 THEN 'No' ELSE '' 
		END AS IsChildhood, 
		p.ProjectStartDate AS AwardStartDate, p.ProjectEndDate AS AwardEndDate, f.BudgetStartDate,  f.BudgetEndDate, f.Amount AS AwardAmount, 
		CASE f.IsAnnualized WHEN 1 THEN 'A' ELSE 'L' END AS FundingIndicator, o.Currency, 
		f.MechanismTitle AS FundingMechanism, f.MechanismCode AS FundingMechanismCode, o.SponsorCode, o.Name AS FundingOrg, o.Type AS FundingOrgType, d.name AS FundingDiv, d.Abbreviation AS FundingDivAbbr, '' AS FundingContact,
		pi.LastName  AS piLastName, pi.FirstName AS piFirstName, pi.ORC_ID AS piORCID, pii.Name AS Institution, pii.City, pii.State, pii.Country, pir.Name AS Region,   -- PI info only
		@Siteurl+CAST(p.Projectid AS varchar(10)) AS icrpURL, f.ProjectAbstractID, CAST('' AS nvarchar(max)) AS TechAbstract
	INTO #pf
	FROM #base b
		JOIN Project p ON b.ProjectID = p.ProjectID		
		JOIN ProjectFunding f ON b.ProjectID = f.ProjectID AND f.IsActive = @isActive
		JOIN FundingOrg o ON o.FundingOrgID = f.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.ProjectFundingID = people.ProjectFundingID		
		-- pi or collaboratos institutions
		JOIN Institution i ON people.InstitutionID = i.InstitutionID  
		JOIN CountryMapLayer cm ON i.country = cm.Country
		JOIN Country c ON c.Abbreviation = i.Country		
		-- pi institutions
		JOIN (SELECT * FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON pi.ProjectFundingID = f.ProjectFundingID
		JOIN Institution pii ON pii.InstitutionID = pi.InstitutionID  -- pi or col institutions
		JOIN Country pic ON pic.Abbreviation = pii.Country
		JOIN lu_Region pir ON pic.RegionID = pir.RegionID		
		LEFT JOIN FundingDivision d ON d.FundingDivisionID = f.FundingDivisionID
	WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND people.IsPrincipalInvestigator = 0)) AND   -- Search only PI, Collaborators or all
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS CountryCode FROM dbo.ToStrTable(@CountryList)))) AND
			((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))		

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID			
				WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@YearList)))

				IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END
	
	-----------------------------------------------------------		
	--  Get all related projects with dolloar amounts
	-----------------------------------------------------------	
	IF @IncludeAbstract = 1
		UPDATE #pf SET TechAbstract = a.TechAbstract
		FROM #pf f
		JOIN ProjectAbstract a ON a.ProjectAbstractID = f.ProjectAbstractID	

	---------------------------------------------------------------------------------------------------		
	-- Special handling for AwardType: convert multiple AwardType to a comma delimited string
	---------------------------------------------------------------------------------------------------				
	UPDATE #pf SET AwardType = AWardTypes
	FROM #pf t
	JOIN (SELECT DISTINCT ProjectID,
		  STUFF(
		  (
				SELECT ', ' + ProjectType
				FROM Project_ProjectType AS pt2
				WHERE pt2.ProjectID = pt.ProjectID
				FOR XML PATH('')
		  ), 1, 1, '') AS AWardTypes
		 FROM Project_ProjectType AS pt) aw ON t.ProjectID = aw.ProjectID	
 
-----------------------------------------------------------		
	--  Get all calendar amounts and convert them to columns
	-----------------------------------------------------------		 	 
	DECLARE   @SQLQuery AS NVARCHAR(MAX)
	DECLARE   @PivotColumns_Years AS NVARCHAR(MAX)  
	DECLARE   @PivotColumns_CSOs AS NVARCHAR(MAX)  
	DECLARE   @PivotColumns_CancerTypes AS NVARCHAR(MAX) 

	--Get unique values of pivot column  
	SELECT   @PivotColumns_Years= COALESCE(@PivotColumns_Years + ',','') + QUOTENAME(calendaryear) FROM 
	(
		SELECT DISTINCT calendaryear FROM [dbo].[projectfundingext] e
		JOIN #pf t ON  e.projectfundingid = t.projectfundingid
	) AS p	 
	ORDER BY p.CalendarYear	 

	-----------------------------------------------------------		
	--  Get all Project CSOs and convert them to columns
	-----------------------------------------------------------	
	SELECT @PivotColumns_CSOs= COALESCE(@PivotColumns_CSOs + ',','') + QUOTENAME(cso) FROM 
	(
		SELECT DISTINCT c.Code + ' ' + c.Name AS cso FROM [dbo].[projectCSO] pc
		JOIN CSO c ON pc.CSOCode = c.code
		JOIN #pf t ON  pc.projectfundingid = t.projectfundingid
	) AS p	 
	ORDER BY p.cso

	-----------------------------------------------------------		
	--  Get all project CancerTypes and convert them to columns
	-----------------------------------------------------------	
	SELECT   @PivotColumns_CancerTypes= COALESCE(@PivotColumns_CancerTypes + ',','') + QUOTENAME(CancerType) FROM 
	(
		SELECT DISTINCT c.Name AS CancerType FROM (SELECT * FROM ProjectCancerType WHERE ISNULL(RelSource, '')='S') pc
		JOIN CancerType c ON c.CancerTypeID = pc.CancerTypeID	
		JOIN #pf t ON  pc.projectfundingid = t.projectfundingid
	) AS p	 
	ORDER BY p.CancerType
	
	--Create the dynamic query with all the values for pivot column at runtime
	SET   @SQLQuery = N'SELECT * '+
		'FROM (SELECT t.ProjectID AS ICRPProjectID, t.ProjectFundingID AS ICRPProjectFundingID, t.AwardCode, t.AwardTitle, t.AwardType, t.Source_ID, t.AltAwardCode, FundingCategory, IsChildhood,
				t.AwardStartDate, t.AwardEndDate, t.BudgetStartDate, t.BudgetEndDate, CAST((t.AwardAmount * ISNULL(cr.ToCurrencyRate, 1)) AS DECIMAL(18,2)) AS [AwardAmount (USD)], t.AwardAmount AS [AwardAmount (Original)], 
				t.Currency, t.FundingIndicator, t.FundingMechanism, t.FundingMechanismCode, SponsorCode, t.FundingOrg, FundingOrgType,
				t.FundingDiv, t.FundingDivAbbr, t.FundingContact, t.piLastName, t.piFirstName, t.piORCID, t.Institution AS piInstitution, t.City AS piCity, t.State AS piState, t.Country AS piCountry, t.Region AS piRegion, t.icrpURL'
	IF @IncludeAbstract = 1
		SET @SQLQuery = @SQLQuery + ', t.TechAbstract'

	IF (@PivotColumns_Years IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N', calendaryear, CAST((calendaramount * ISNULL(cr.ToCurrencyRate, 1)) AS Decimal(18,2)) AS calendaramount' 
		
	IF (@PivotColumns_CSOs IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N', cso.code + '' '' + cso.Name AS cso, pcso.Relevance AS csoRel'

	IF (@PivotColumns_CancerTypes IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N', c.Name AS CancerType, pc.Relevance AS CancerTypeRel'
		
	SET @SQLQuery = @SQLQuery +  N' FROM #pf t'
	
	IF (@PivotColumns_CSOs IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N' JOIN ProjectCSO pcso ON t.projectFundingID = pcso.projectFundingID
										JOIN CSO cso ON pcso.CSOCode = cso.Code'

	IF (@PivotColumns_CancerTypes IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N' JOIN ProjectCancerType pc ON t.projectFundingID = pc.projectFundingID
										JOIN CancerType c ON pc.CancerTypeID = c.CancerTypeID'

	IF (@PivotColumns_Years IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N' JOIN projectfundingext ext ON ext.ProjectFundingID = t.ProjectFundingID
										LEFT JOIN (SELECT FromCurrency, ToCurrencyRate FROM CurrencyRate WHERE ToCurrency = ''USD'' AND Year=' + CAST(@Year AS VARCHAR(4)) + ') cr ON cr.FromCurrency = t.Currency'

	SET @SQLQuery = @SQLQuery +  N' ) exp'
	
	IF (@PivotColumns_Years IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N' PIVOT
										( 
											SUM(calendaramount) 
											  FOR calendaryear IN (' + @PivotColumns_Years + ')
										) AS amount'

	IF (@PivotColumns_CSOs IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N' PIVOT
										( 
											MAX(csoRel)
											  FOR cso IN  (' + @PivotColumns_CSOs + ')
										) AS c'

	IF (@PivotColumns_CancerTypes IS NOT NULL)
		SET @SQLQuery = @SQLQuery +  N' PIVOT
										( 
											MAX(CancerTypeRel)
											  FOR CancerType IN (' + @PivotColumns_CancerTypes + ')
										) AS cancer'
		
	----Execute dynamic query		
	EXEC sp_executesql @SQLQuery
GO
PRINT 'Deployed GetProjectExportsSingleBySearchID'
GO

-- GetProjectFundingOrgStatsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectFundingOrgStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectFundingOrgStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectFundingOrgStatsBySearchID]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the searchID		
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;
    
	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0  -- all projects
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE  -- with filters by searchID
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@incomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT f.ProjectID, f.ProjectFundingID, o.Name AS FundingOrg, o.Abbreviation AS FundingOrgAbbrv, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID
		JOIN CountryMapLayer cm ON i.country = cm.Country		
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  ((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
			((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END

		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	------------------------------------------------------------------------------
	--   Get Institution Stats (PIs only)
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN		
		
		SELECT FundingOrg, FundingOrgAbbrv, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #pf GROUP BY FundingOrg, FundingOrgAbbrv

		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT f.FundingOrg, f.FundingOrgAbbrv, 0 AS [Count], CAST((SUM(f.Amount) * ISNULL(MAX(cr.ToCurrencyRate), 1)) AS Decimal(18,2)) AS USDAmount INTO #AmountStats 
		FROM #pf f			
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency			
		GROUP BY f.FundingOrg, f.FundingOrgAbbrv

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	

/***************************/
GO
PRINT 'Deployed GetProjectFundingOrgStatsBySearchID'
GO

-- GetProjectFundingOrgStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectFundingOrgStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectFundingOrgStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectFundingOrgStatsBySearchIDBase]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the searchID		
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0  -- all projects
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE  -- with filters by searchID
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@incomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT f.ProjectID, f.ProjectFundingID, o.Name AS FundingOrg, o.Abbreviation AS FundingOrgAbbrv, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID
		JOIN CountryMapLayer cm ON i.country = cm.Country		
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  ((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
			((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END

		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	------------------------------------------------------------------------------
	--   Get Institution Stats (PIs only)
	------------------------------------------------------------------------------

    SELECT DISTINCT projectid
    INTO #baseProjectIDs
    FROM (
        SELECT DISTINCT ProjectFundingID, projectid
        FROM #pf
    ) AS SubQuery;

WITH RankedProjects AS (
    SELECT 
        b.projectid,
        f.FundingOrgAbbrv,
        f.FundingOrg,
        f.amount,
        f.currency,
        ROW_NUMBER() OVER (
            PARTITION BY b.projectid 
            ORDER BY f.FundingOrg, f.ProjectFundingID
        ) AS rn
    FROM #baseProjectIDs b
    JOIN #pf f
        ON b.projectid = f.projectid
)
SELECT 
    projectid,
    FundingOrgAbbrv,
    FundingOrg,
    amount,
    currency
INTO #ProjectWithFunding
FROM RankedProjects
WHERE rn = 1;


	IF @Type = 'Count'
	BEGIN		
		
		SELECT FundingOrg, FundingOrgAbbrv, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #ProjectWithFunding GROUP BY FundingOrg, FundingOrgAbbrv

		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT f.FundingOrg, f.FundingOrgAbbrv, 0 AS [Count], CAST((SUM(f.Amount) * ISNULL(MAX(cr.ToCurrencyRate), 1)) AS Decimal(18,2)) AS USDAmount INTO #AmountStats 
		FROM #ProjectWithFunding f			
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency			
		GROUP BY f.FundingOrg, f.FundingOrgAbbrv

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	


/****************************/
GO
PRINT 'Deployed GetProjectFundingOrgStatsBySearchIDBase'
GO

-- GetProjectInstitutionStatsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectInstitutionStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectInstitutionStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectInstitutionStatsBySearchID]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the searchID		
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	
	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;
    
	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0  -- all projects
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE  -- with filters by searchID
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		

		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT f.ProjectID, f.ProjectFundingID, pii.InstitutionID, pii.Name AS Institution, pii.City, pii.state, pii.Country, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID		
		JOIN CountryMapLayer cm ON i.country = cm.Country
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  ((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
	 		((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END

		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	------------------------------------------------------------------------------
	--   Get Institution Stats (PIs only)
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN		
		
		SELECT Institution, City, State, Country, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #pf GROUP BY InstitutionID, Institution, City, State, Country

		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT InstitutionID, Institution, City, State, Country, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats FROM
		(SELECT f.InstitutionID, f.Institution, f.City, f.State, f.Country, CAST(f.Amount * ISNULL(cr.ToCurrencyRate, 1) AS Decimal(18,2)) AS USDAmount 
		FROM #pf f			
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t			
		GROUP BY InstitutionID, Institution, City, State, Country


		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	

/************************/
GO
PRINT 'Deployed GetProjectInstitutionStatsBySearchID'
GO

-- GetProjectInstitutionStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectInstitutionStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectInstitutionStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectInstitutionStatsBySearchIDBase]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'
	@ResultCount INT OUTPUT,  -- return the searchID		
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	
	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
    ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	DECLARE @ProjectIDs VARCHAR(max) 	
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL

	IF @SearchID = 0  -- all projects
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE  -- with filters by searchID
	BEGIN
		SELECT @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		

		-- get search criteria to filter project funding records
		SELECT @YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	END	

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT DISTINCT f.ProjectID, f.ProjectFundingID, pii.InstitutionID, pii.Name AS Institution, pii.City, pii.state, pii.Country, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
		JOIN ProjectFundingInvestigator people ON f.projectFundingID = people.projectFundingID	  -- find pi and collaborators
		JOIN Institution i ON i.InstitutionID = people.InstitutionID		
		JOIN CountryMapLayer cm ON i.country = cm.Country
		JOIN (SELECT InstitutionID, projectFundingID FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID	  -- find PI country		
		JOIN Institution pii ON pi.InstitutionID = pii.InstitutionID		-- get PI country
		JOIN Country c ON c.Abbreviation = i.Country
	 WHERE  ((@CountryList IS NULL) OR (i.[Country] IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@countryList)))) AND
	 		((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
			((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND people.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(people.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
			((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND			
			((@piLastName IS NULL) OR (people.LastName like '%'+ @piLastName +'%')) AND 
			((@piFirstName IS NULL) OR (people.FirstName like '%'+ @piFirstName +'%')) AND
			((@piORCiD IS NULL) OR (people.ORC_ID like '%'+ @piORCiD +'%')) AND
			((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
			((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
			((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))

	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END

		
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))		

	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	------------------------------------------------------------------------------
	--   Get Institution Stats (PIs only)
	------------------------------------------------------------------------------

    SELECT DISTINCT projectid
    INTO #baseProjectIDs
    FROM (
        SELECT DISTINCT ProjectFundingID, projectid
        FROM #pf
    ) AS SubQuery;

WITH RankedProjects AS (
    SELECT 
        b.projectid,
        f.InstitutionID,
        f.Institution,
        f.City,
        f.State,
        f.Country,
        f.amount,
        f.currency,
        ROW_NUMBER() OVER (
            PARTITION BY b.projectid 
            ORDER BY f.Institution, f.ProjectFundingID
        ) AS rn
    FROM #baseProjectIDs b
    JOIN #pf f
        ON b.projectid = f.projectid
)
SELECT 
    projectid,
    InstitutionID,
    Institution,
    City,
    State,
    Country,
    amount,
    currency
INTO #ProjectWithInstitution
FROM RankedProjects
WHERE rn = 1;


	IF @Type = 'Count'
	BEGIN		
		
		SELECT Institution, City, State, Country, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #ProjectWithInstitution GROUP BY InstitutionID, Institution, City, State, Country

		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT InstitutionID, Institution, City, State, Country, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats FROM
		(SELECT f.InstitutionID, f.Institution, f.City, f.State, f.Country, CAST(f.Amount * ISNULL(cr.ToCurrencyRate, 1) AS Decimal(18,2)) AS USDAmount 
		FROM #ProjectWithInstitution f			
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t			
		GROUP BY InstitutionID, Institution, City, State, Country


		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END
GO
PRINT 'Deployed GetProjectInstitutionStatsBySearchIDBase'
GO

-- GetProjectSearchSummaryBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectSearchSummaryBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectSearchSummaryBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectSearchSummaryBySearchID]  
    @SearchID INT
AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	IF @SearchID = 0
	BEGIN
	   SELECT ResultCount AS TotalProjectCount, TotalRelatedProjectCount, LastBudgetYear FROM SearchResult  WHERE SearchCriteriaID = @SearchID  -- TBD
	END
	ELSE
	BEGIN
		-- Count only projects that are still visible: a status change may have hidden some since this search was saved
		-- (row 0 above is refreshed by RefreshSearchSummaryAllProjects whenever a status changes).
		SELECT CASE WHEN EXISTS (SELECT 1 FROM SearchResultProject WHERE SearchCriteriaID = @SearchID)
					THEN (SELECT COUNT(DISTINCT srp.ProjectID) FROM SearchResultProject srp
							JOIN (SELECT ProjectID FROM vwActiveProjects WHERE @isActive = 1 UNION ALL SELECT ProjectID FROM Project WHERE @isActive = 0 AND IsActive = 0) a ON a.ProjectID = srp.ProjectID
						WHERE srp.SearchCriteriaID = @SearchID)
					ELSE ResultCount END AS TotalProjectCount,
			TotalRelatedProjectCount, LastBudgetYear
		FROM SearchResult  WHERE SearchCriteriaID = @SearchID
	END
GO
PRINT 'Deployed GetProjectSearchSummaryBySearchID'
GO

-- GetProjectTypeStatsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectTypeStatsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectTypeStatsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectTypeStatsBySearchID]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'	
	@ResultCount INT OUTPUT,  -- return the searchID
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

  	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
  ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	DECLARE @ProjectIDs VARCHAR(max) 
	DECLARE @ProjectTypeList VARCHAR(1000) = NULL
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL
	
	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE
	BEGIN
		SELECT @ResultCount=ResultCount, @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
				
		SELECT @ProjectTypeList = ProjectTypeList,
				@YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
		
	END		

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, pt.ProjectType, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN Project_ProjectType pt ON r.ProjectID = pt.ProjectID
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
	WHERE (@ProjectTypeList IS NULL) OR (pt.ProjectType IN (SELECT VALUE AS ProjectTypeID FROM dbo.ToStrTable(@ProjectTypeList))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))
	 
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID	
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	------------------------------------------------------------------------------
	--   Get ProjectType/AwardType Stats
	------------------------------------------------------------------------------
	IF @Type = 'Count'
	BEGIN	
		
		SELECT ProjectType, COUNT(*) AS [Count], 0  AS USDAmount INTO #CountStats FROM #pf GROUP BY ProjectType 
		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT ProjectType, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats  FROM
		(SELECT f.ProjectType, (f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount
		FROM #pf f
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t			
		GROUP BY ProjectType 

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	
	
/***************************/
GO
PRINT 'Deployed GetProjectTypeStatsBySearchID'
GO

-- GetProjectTypeStatsBySearchIDBase  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectTypeStatsBySearchIDBase]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectTypeStatsBySearchIDBase]
GO
CREATE PROCEDURE [dbo].[GetProjectTypeStatsBySearchIDBase]   
    @SearchID INT,
	@Year INT,	
	@Type varchar(25) = 'Count',  -- 'Count' or 'Amount'	
	@ResultCount INT OUTPUT,  -- return the searchID
	@ResultAmount float OUTPUT  -- return the searchID	

AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)

  	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
  ;WITH FilteredSearchResult AS (
        SELECT DISTINCT srp.ProjectID
        FROM SearchResultProject srp
        WHERE srp.SearchCriteriaID = @SearchID
    )
    SELECT ProjectID INTO #Result
    FROM FilteredSearchResult;

	DECLARE @ProjectIDs VARCHAR(max) 
	DECLARE @ProjectTypeList VARCHAR(1000) = NULL
	DECLARE @CountryList VARCHAR(1000) = NULL
	DECLARE @IncomeGroupList VARCHAR(1000) = NULL
	DECLARE @cityList varchar(1000) = NULL 
	DECLARE @stateList varchar(1000) = NULL	
	DECLARE @regionList varchar(100) = NULL	
	DECLARE @Yearlist VARCHAR(1000) = NULL
	DECLARE @CSOlist VARCHAR(1000) = NULL
	DECLARE @CancerTypelist VARCHAR(1000) = NULL
	DECLARE @InvestigatorType varchar(250) = NULL
	DECLARE @institution varchar(250) = NULL
	DECLARE @piLastName varchar(50) = NULL
	DECLARE @piFirstName varchar(50) = NULL
	DECLARE @piORCiD varchar(50) = NULL
	DECLARE @FundingOrgTypeList varchar(50) = NULL
	DECLARE @fundingOrgList varchar(1000) = NULL
	DECLARE @childhoodcancerList varchar(1000) = NULL
	
	IF @SearchID = 0
	BEGIN
		INSERT INTO #Result SELECT ProjectID From vwActiveProjects		
	END
	ELSE
	BEGIN
		SELECT @ResultCount=ResultCount, @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		
				
		SELECT @ProjectTypeList = ProjectTypeList,
				@YearList = YearList,
				@CountryList = CountryList,
				@IncomeGroupList = IncomeGroupList,
				@CSOlist = CSOlist,
				@CancerTypelist = CancerTypelist,
				@InvestigatorType = InvestigatorType,
				@institution = institution,
				@piLastName = piLastName,
				@piFirstName = piFirstName,
				@piORCiD = piORCiD,
				@cityList = cityList,
				@stateList = stateList,
				@regionList = regionList,
				@FundingOrgTypeList = FundingOrgTypeList,
				@fundingOrgList = fundingOrgList,
				@childhoodcancerList = childhoodcancerList 
		FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
		
	END		

	----------------------------------		
	--   Find all related projects 
	----------------------------------
	SELECT f.ProjectID, f.ProjectFundingID, pt.ProjectType, f.Amount, o.Currency INTO #pf 
	FROM #Result r		
		JOIN ProjectFunding f ON r.ProjectID = f.ProjectID AND f.IsActive = @isActive	
		JOIN Project_ProjectType pt ON r.ProjectID = pt.ProjectID
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID		
	WHERE (@ProjectTypeList IS NULL) OR (pt.ProjectType IN (SELECT VALUE AS ProjectTypeID FROM dbo.ToStrTable(@ProjectTypeList))) AND
			((@fundingOrgList IS NULL) OR (o.FundingOrgID IN (SELECT VALUE AS OrgID FROM dbo.ToStrTable(@fundingOrgList)))) AND
			((@FundingOrgTypeList IS NULL) OR (o.Type IN (SELECT VALUE AS type FROM dbo.ToStrTable(@FundingOrgTypeList)))) AND
			((@childhoodcancerList IS NULL) OR (f.IsChildhood IN (SELECT VALUE AS type FROM dbo.ToStrTable(@childhoodcancerList))))
	 
	------------------------------------------------------------------------------
	--   Exclude the project funding records outside of seach criteria
	------------------------------------------------------------------------------
	IF @CSOList IS NOT NULL
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCSO WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CSO c ON c.code = pc.csocode	
				WHERE pc.CSOCode IN (SELECT VALUE AS CSOCode FROM dbo.ToStrTable(@CSOList)))
		
	IF @CancerTypelist IS NOT NULL
	BEGIN
		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT f.ProjectFundingID FROM  #pf f
				JOIN (SELECT * FROM ProjectCancerType WHERE isnull(Relevance,0) <> 0) pc ON f.projectFundingID = pc.projectFundingID
				JOIN CancerType ct ON ct.CancerTypeID = pc.CancerTypeID		
			WHERE ct.CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))
	END

	IF @YearList IS NOT NULL
		BEGIN
		-- Find total calendar amount 
		SELECT f.ProjectFundingID, sum(ext.CalendarAmount) as amount into #tmpCalAmt
		FROM (SELECT DISTINCT ProjectFundingID FROM #pf) f
			JOIN ProjectFundingExt ext ON f.ProjectFundingID = ext.ProjectFundingID	
		WHERE ext.CalendarYear IN (SELECT VALUE AS Year FROM dbo.ToStrTable(@Yearlist))
		group by f.ProjectFundingID		

		DELETE #pf 
		WHERE ProjectFundingID NOT IN (SELECT ProjectFundingID FROM  #tmpCalAmt)

		UPDATE #pf SET Amount = ISNULL(cal.amount,0)
		FROM #pf f
		JOIN #tmpCalAmt cal ON f.ProjectFundingID = cal.ProjectFundingID
	END


	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@InvestigatorType IS NOT NULL) OR (@CountryList IS NOT NULL) OR (@cityList IS NOT NULL) OR (@stateList IS NOT NULL) OR (@regionList IS NOT NULL)
		DELETE #pf WHERE ProjectFundingID NOT IN
			(SELECT DISTINCT f.ProjectFundingID FROM  #pf f
				JOIN ProjectFundingInvestigator pi ON f.projectFundingID = pi.projectFundingID
				JOIN Institution i ON pi.InstitutionID = i.InstitutionID	
				JOIN CountryMapLayer cm ON i.country = cm.Country
				JOIN Country c ON i.Country = c.Abbreviation							
			WHERE	((@institution IS NULL) OR (i.Name like '%'+ @institution +'%')) AND
					((@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND pi.IsPrincipalInvestigator = 1) OR (@InvestigatorType = 'Collab' AND ISNULL(pi.IsPrincipalInvestigator, 0) = 0)) AND   -- Search only PI, Collaborators or all
					((@piLastName IS NULL) OR (pi.LastName like '%'+ @piLastName +'%')) AND 
					((@piFirstName IS NULL) OR (pi.FirstName like '%'+ @piFirstName +'%')) AND
					((@piORCiD IS NULL) OR (pi.ORC_ID like '%'+ @piORCiD +'%')) AND
					((@CountryList IS NULL) OR (i.Country IN (SELECT VALUE AS Country FROM dbo.ToStrTable(@CountryList)))) AND
					((@IncomeGroupList IS NULL) OR (cm.[VALUE] IN (SELECT VALUE AS IncomeBand FROM dbo.ToStrTable(@IncomeGroupList)))) AND
					((@cityList IS NULL) OR (i.City IN (SELECT VALUE AS City FROM dbo.ToStrTable(@cityList)))) AND
					((@stateList IS NULL) OR (i.State IN (SELECT VALUE AS State FROM dbo.ToStrTable(@stateList))))  AND
					((@regionList IS NULL) OR (c.RegionID IN (SELECT VALUE AS RegionID FROM dbo.ToStrTable(@regionList)))))

	------------------------------------------------------------------------------
	--   Get ProjectType/AwardType Stats
	------------------------------------------------------------------------------
    SELECT DISTINCT projectid
    INTO #baseProjectIDs
    FROM (
        SELECT DISTINCT ProjectFundingID, projectid
        FROM #pf
    ) AS SubQuery;


WITH RankedProjects AS (
    SELECT 
        b.projectid,
        f.ProjectType,
        f.amount,
        f.currency,
        ROW_NUMBER() OVER (
            PARTITION BY b.projectid 
            ORDER BY f.ProjectType, f.ProjectFundingID
        ) AS rn
    FROM #baseProjectIDs b
    JOIN #pf f
        ON b.projectid = f.projectid
)
SELECT 
    projectid,
    ProjectType,
    amount,
    currency
INTO #ProjectWithType
FROM RankedProjects
WHERE rn = 1;

	IF @Type = 'Count'
	BEGIN	
		
		SELECT ProjectType, COUNT(distinct projectID) AS [Count], 0  AS USDAmount INTO #CountStats FROM #ProjectWithType GROUP BY ProjectType 
		SELECT @ResultCount = SUM(Count) FROM #CountStats
		SELECT * FROM #CountStats ORDER BY [Count] Desc
			
	END
	
	ELSE --  'Amount'
	
	BEGIN 

		SELECT ProjectType, 0 AS [Count], SUM(USDAmount) AS USDAmount INTO #AmountStats  FROM
		(SELECT f.ProjectType, (f.Amount * ISNULL(cr.ToCurrencyRate, 1)) AS USDAmount
		FROM #ProjectWithType f
			LEFT JOIN (SELECT * FROM CurrencyRate WHERE ToCurrency = 'USD' AND Year=@Year) cr ON cr.FromCurrency = f.Currency) t			
		GROUP BY ProjectType 

		SELECT @ResultAmount = SUM([USDAmount]) FROM #AmountStats	
		SELECT * FROM #AmountStats ORDER BY USDAmount Desc		
			
	END	
	
/******************/
GO
PRINT 'Deployed GetProjectTypeStatsBySearchIDBase'
GO

-- GetProjectsByCriteria  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectsByCriteria]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectsByCriteria]
GO
CREATE PROCEDURE [dbo].[GetProjectsByCriteria]    
	@PageSize int = 50, -- return all by default
	@PageNumber int = 1, -- return all results by default; otherwise pass in the page number
	@SortCol varchar(50) = 'title', -- Ex: 'title', 'pi', 'code', 'inst', 'FO', city, state, country ....
	@SortDirection varchar(4) = 'ASC',  -- 'ASC' or 'DESC'
    @termSearchType varchar(25) = NULL,  -- No full text search by default; otherwise 'Any', 'None', 'All', 'Exact'
	@terms varchar(4000) = NULL,  -- No full text search by default;
	@InvestigatorType varchar(250) = NULL, -- No full text search by default; otherwise 'All', 'PI', 'Collab'
	@institution varchar(250) = NULL,
	@piLastName varchar(50) = NULL,
	@piFirstName varchar(50) = NULL,
	@piORCiD varchar(50) = NULL,
	@awardCode varchar(50) = NULL,
	@yearList varchar(1000) = NULL, 
	@cityList varchar(1000) = NULL, 
	@stateList varchar(1000) = NULL,
	@countryList varchar(1000) = NULL,
	@regionList varchar(100) = NULL,
	@incomeGroupList varchar(1000) = NULL,
	@FundingOrgTypeList varchar(50) = NULL,
	@fundingOrgList varchar(1000) = NULL, 
	@cancerTypeList varchar(1000) = NULL, 
	@projectTypeList varchar(1000) = NULL,
	@CSOList varchar(1000) = NULL,	
	@ChildhoodCancerList varchar(1000) = NULL,	  -- 0: no childhood, 1: childhood, 2: partially childhood
@ProjectStatus varchar(10) = 'Active',  -- NCIATWP-11796: 'Active' (default) or 'Inactive'; PHP sends 'Inactive' only for ICRP Managers
@projectFundingIDList varchar(4000) = NULL,  -- NCIATWP-11892: comma-separated ProjectFundingIDs (ICRP Managers only)
	@searchCriteriaID INT OUTPUT,  -- return the searchID	
	@ResultCount INT OUTPUT  -- return the searchID	
	
	
AS   
	DECLARE @IsFiltered bit = 0
	DECLARE @isActive BIT = CASE WHEN @ProjectStatus = 'Inactive' THEN 0 ELSE 1 END  -- NCIATWP-11796
	IF @isActive = 0 SET @IsFiltered = 1  -- an Inactive search is always saved as its own search, never as the default (row 0)
	
	IF @InvestigatorType = 'All'
		SELECT @InvestigatorType = NULL

	----------------------------------
	-- Get all Projects 
	----------------------------------
	SELECT v.* INTO #projFunding  FROM vwProjectFundings v   -- All project funding records including PI and collaborator
		JOIN Project ap ON ap.ProjectID = v.ProjectID AND ap.IsActive = @isActive   -- the search mode: active (NCIATWP-11792) or, for Managers, inactive (NCIATWP-11796)
		JOIN ProjectFunding af ON af.ProjectFundingID = v.ProjectFundingID AND af.IsActive = @isActive

	-- NCIATWP-11892: Manager search by one or more ProjectFundingIDs
	IF @projectFundingIDList IS NOT NULL
	BEGIN
		SET @IsFiltered = 1
		DELETE FROM #projFunding WHERE ProjectFundingID NOT IN (SELECT [VALUE] FROM dbo.ToIntTable(@projectFundingIDList))
	END
	
	-------------------------------------------------------------------------
	-- Exclude the projects which funding institutions and PI do NOT meet the criteria
	-------------------------------------------------------------------------
	IF (@InvestigatorType IS NOT NULL)
	BEGIN	
		SET @IsFiltered = 1	

		DELETE FROM #projFunding WHERE (@InvestigatorType IS NULL) OR (@InvestigatorType = 'PI' AND IsPrincipalInvestigator = 0) OR (@InvestigatorType = 'Collab' AND IsPrincipalInvestigator = 1)   -- Search only PI, Collaborators or all			   
		
	END
	

	SELECT * INTO #childhoodcancer FROM dbo.ToIntTable(@ChildhoodCancerList)

	IF (@institution IS NOT NULL) OR (@piLastName IS NOT NULL) OR (@piFirstName IS NOT NULL) OR (@piORCiD IS NOT NULL) OR (@awardCode IS NOT NULL) OR (@ChildhoodCancerList IS NOT NULL)
	BEGIN	
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 
			(SELECT ProjectFundingID FROM #projFunding WHERE 
					((@institution IS NULL) OR (institution like '%'+ @institution +'%')) AND					
					((@piLastName IS NULL) OR (piLastName like '%'+ @piLastName +'%')) AND 
				   ((@piFirstName IS NULL) OR (piFirstName like '%'+ @piFirstName +'%')) AND
				   ((@piORCiD IS NULL) OR (piORCiD like '%'+ @piORCiD +'%')) AND
				   ((@awardCode IS NULL) OR (AwardCode like '%'+ @awardCode +'%')) AND				   
				   ((@ChildhoodCancerList IS NULL) OR (IsChildhood IN (SELECT value from #childhoodcancer)))			   
			)
	END
	
	-------------------------------------------------------------------------
	-- Exclude the projects which funding PI City do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @cityList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 
			(SELECT ProjectFundingID FROM #projFunding WHERE city IN (SELECT * FROM dbo.ToStrTable(@cityList)))		
	END

	-------------------------------------------------------------------------
	-- Exclude the projects which funding PI State do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @stateList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT ProjectFundingID FROM #projFunding WHERE [State] IN (SELECT * FROM dbo.ToStrTable(@stateList)))				
	END	

	-------------------------------------------------------------------------
	-- Exclude the projects which funding PI Country do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @countryList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT ProjectFundingID FROM #projFunding WHERE [Country] IN (SELECT * FROM dbo.ToStrTable(@countryList)))				
	END
	
	-------------------------------------------------------------------------
	-- Exclude the projects which income groups do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @incomeGroupList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT ProjectFundingID FROM #projFunding pf JOIN 
			 CountryMapLayer cm ON pf.country = cm.Country WHERE cm.value IN (SELECT * FROM dbo.ToStrTable(@incomeGroupList)))				
	END
	
	-------------------------------------------------------------------------
	-- Exclude the projects which funding PI Region do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @regionList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE RegionID NOT IN 			
			(SELECT RegionID FROM #projFunding WHERE [RegionID] IN (SELECT * FROM dbo.ToIntTable(@regionList)))				
	END

	-------------------------------------------------------------------------
	-- Exclude the projects which funding Org type do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @fundingOrgTypeList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT ProjectFundingID FROM #projFunding WHERE FundingOrgType IN (SELECT * FROM dbo.ToStrTable(@FundingOrgTypeList)))
	END

	-------------------------------------------------------------------------
	-- Exclude the projects which funding Org do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @fundingOrgList IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT ProjectFundingID FROM #projFunding WHERE FundingOrgID IN (SELECT * FROM dbo.ToIntTable(@fundingOrgList)))
	END

	-------------------------------------------------------------------------
	-- Exclude the projects which funding CancerType do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @cancerTypeList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		-- include all related cancertype IDs if search by roll-up cancer type 
		SELECT l.CancerTypeID, r.CancerTypeID AS RelatedCancerTypeID INTO #ct 
			FROM (SELECT VALUE AS CancerTypeID FROM dbo.ToIntTable(@cancerTypeList)) l
			LEFT JOIN CancerTypeRollUp r ON l.cancertypeid = r.CancerTyperollupID

		SELECT DISTINCT cancertypeid INTO #ctlist FROM
		(
			SELECT cancertypeid FROM #ct
			UNION
			SELECT Relatedcancertypeid AS cancertypeid FROM #ct WHERE Relatedcancertypeid IS NOT NULL
		) ct

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT p.ProjectFundingID FROM #projFunding p
			JOIN ProjectCancerType ct ON p.ProjectFundingID = ct.ProjectFundingID WHERE CancerTypeID IN (SELECT CancerTypeID FROM #ctlist))

	END

	-------------------------------------------------------------------------
	-- Exclude the projects which ProjectType do NOT meet the criteria
	-------------------------------------------------------------------------
	IF @projectTypeList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectID NOT IN 			
			(SELECT p.ProjectID FROM #projFunding p
			JOIN Project_ProjectType pt WITH (NOLOCK) ON p.ProjectID = pt.ProjectID WHERE ProjectType IN (SELECT * FROM dbo.ToStrTable(@projectTypeList)))
	END

	-------------------------------------------------------------------------
	-- Exclude the projects which funding CSO do NOT meet the criteria
	-------------------------------------------------------------------------	
	IF @CSOList  IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT p.ProjectFundingID FROM #projFunding p
				JOIN ProjectCSO cso WITH (NOLOCK) ON p.ProjectFundingID = cso.ProjectFundingID WHERE CSOCode IN (SELECT * FROM dbo.ToStrTable(@CSOList)))
	END

	-------------------------------------------------------------------------
	-- Exclude the projects which funding Years do NOT meet the criteria
	-------------------------------------------------------------------------	
	IF @yearList IS NOT NULL
	BEGIN
		SET @IsFiltered = 1	

		DELETE FROM #projFunding 
		WHERE ProjectFundingID NOT IN 			
			(SELECT DISTINCT f.ProjectFundingID FROM #projFunding f
				--JOIN ProjectFunding f ON p.projectID = f.ProjectID
				JOIN ProjectFundingExt ext WITH (NOLOCK) ON f.ProjectFundingID = ext.ProjectFundingID WHERE [CalendarYear] IN (SELECT * FROM dbo.ToIntTable(@yearList)))
	END	
	
	-------------------------------------------------------------------------
	-- Terms Search Filter
	-- Exclude the projects which funding CancerType do NOT meet the criteria
	-------------------------------------------------------------------------	
	IF (@termSearchType IS NOT NULL) AND (@terms IS NOT NULL)
	BEGIN
		SET @IsFiltered = 1	

		DECLARE @searchWords VARCHAR(1000)

		SELECT @searchWords = 
		CASE @termSearchType
			WHEN 'Exact' THEN '"'+ @terms + '"'
			WHEN 'Any' THEN REPLACE(@terms,' ',' OR ')
			ELSE REPLACE(@terms,' ',' AND ') -- All or None	
		END 		

		IF (@termSearchType = 'None')  ---- do not contain any words specified		
		BEGIN
			DELETE FROM #projFunding WHERE ProjectID NOT IN 			
			(SELECT p.ProjectID FROM #projFunding p
				JOIN ProjectSearch s ON p.projectID = s.ProjectID  			
			 WHERE NOT CONTAINS(s.content, @searchWords)
			)
		END

		ELSE 
		 ---- Contain Any, All or Exeact words
		BEGIN
			DELETE FROM #projFunding WHERE ProjectID NOT IN 			
			(SELECT p.ProjectID FROM #projFunding p
				LEFT JOIN ProjectSearch s ON p.projectID = s.ProjectID  
			WHERE CONTAINS(s.content, @searchWords)
			)
		END		
				
	END	

	----------------------------------
	-- Retrieve Result counts
	----------------------------------	
	DECLARE @TotalRelatedProjectCount INT
	DECLARE @LastBudgetYear INT

	--SELECT DISTINCT ProjectID, AwardCode INTO #baseProj FROM #projFunding	
	
	-- Find out the base project: if Category = parent, otherwise the first projectfunding inserted
	SELECT DISTINCT ProjectID, AwardCode, 99999 AS ProjectFundingID		
	INTO #baseProj 
	FROM #projFunding
	
-- 	update #baseProj
-- 	SET ProjectFundingID =
-- 		CASE p.projectfundingID
-- 			WHEN NULL THEN f.ProjectFundingID
-- 			ELSE p.ProjectFundingID
-- 		END
-- 	from #baseProj b
-- 	JOIN  (SELECT projectid, projectfundingID FROM #projFunding WHERE Category='parent') p ON b.ProjectID = p.ProjectID
-- 	JOIN  (SELECT ProjectID, MIN(projectfundingID) AS projectfundingID FROM projectfunding GROUP BY ProjectID) f ON b.ProjectID = f.ProjectID

--  This update needs to be split into two steps, since there are funding organizations containing 0 parent projects (meaning the join will return 0 records)
    -- set the project funding id to the first funding id in the projects table
	update #baseProj
	SET ProjectFundingID = f.ProjectFundingID
	from #baseProj b
	JOIN  (SELECT ProjectID, MIN(projectfundingID) AS projectfundingID FROM projectfunding WHERE IsActive = @isActive GROUP BY ProjectID) f ON b.ProjectID = f.ProjectID

    -- if a parent project exists, overwrite the project funding id
    update #baseProj
	SET ProjectFundingID = p.ProjectFundingID
	from #baseProj b
	JOIN  (SELECT projectid, projectfundingID FROM #projFunding WHERE Category='parent') p ON b.ProjectID = p.ProjectID

    -- NCIATWP-11892 (option A): a search by Funding IDs shows the matched sub-project(s), so the lowest matched
    -- Funding ID fills the row (title, PI, institution); #projFunding holds only the matched, eligible ones here
    IF @projectFundingIDList IS NOT NULL
        UPDATE b SET ProjectFundingID = m.ProjectFundingID
        FROM #baseProj b
        JOIN (SELECT ProjectID, MIN(ProjectFundingID) AS ProjectFundingID FROM #projFunding GROUP BY ProjectID) m ON b.ProjectID = m.ProjectID

	SELECT @ResultCount=COUNT(*) FROM #baseProj	
	SELECT @TotalRelatedProjectCount=COUNT(*) FROM (SELECT DISTINCT ProjectFundingID FROM #projFunding) u	
	SELECT @LastBudgetYear=DATEPART(year, MAX(BudgetEndDate)) FROM #projFunding	

	----------------------------------
	-- Save search criteria
	----------------------------------	
	SET @searchCriteriaID = 0  -- no filters
	

	IF @IsFiltered = 1   -- Only record search criteria if filtered
	BEGIN		
		DECLARE @ProjectIDList VARCHAR(max) = '' 	

		SELECT @ProjectIDList = @ProjectIDList + 
			   ISNULL(CASE WHEN LEN(@ProjectIDList) = 0 THEN '' ELSE ',' END + CONVERT( VarChar(20), ProjectID), '')
		FROM #baseProj	

		INSERT INTO SearchCriteria ([termSearchType],[terms],[institution],[piLastName],[piFirstName],[piORCiD],[awardCode],
			[yearList], [cityList],[stateList],[countryList],[incomeGroupList],[regionList],[fundingOrgList],[cancerTypeList],[projectTypeList],[CSOList], [FundingOrgTypeList], [ChildhoodCancerList], [InvestigatorType], [ProjectStatus], [ProjectFundingIDList])
			VALUES ( @termSearchType,@terms,@institution,@piLastName,@piFirstName,@piORCiD,@awardCode,@yearList,@cityList,@stateList,@countryList,@incomeGroupList,@regionList,
				@fundingOrgList,@cancerTypeList,@projectTypeList,@CSOList, @FundingOrgTypeList,	@ChildhoodCancerList, @InvestigatorType, CASE WHEN @isActive = 0 THEN 'Inactive' END, @projectFundingIDList)
									 
		SELECT @searchCriteriaID = SCOPE_IDENTITY()		

		INSERT INTO SearchResult (SearchCriteriaID, Results,ResultCount, TotalRelatedProjectCount, LastBudgetYear, IsEmailSent) VALUES ( @searchCriteriaID, @ProjectIDList, @ResultCount, @TotalRelatedProjectCount, @LastBudgetYear, 0)	
		INSERT INTO SearchResultProject (SearchCriteriaID, ProjectID) SELECT @searchCriteriaID AS SearchCriteriaID, ProjectID FROM #projFunding;
 
	END
	ELSE
	BEGIN
		UPDATE SearchResult SET Results = NULL,ResultCount=@ResultCount, TotalRelatedProjectCount=@TotalRelatedProjectCount, LastBudgetYear=@LastBudgetYear, IsEmailSent=0 WHERE SearchCriteriaID =0
	END
	
	
	--------------------------------------------------------------------
	-- Sort and Pagination
	--   Note: Return only base projects and projects' most recent funding
	--------------------------------------------------------------------vvvv
	SELECT base.ProjectID, base.AwardCode, base.projectfundingID AS LastProjectFundingID, f.Title, pi.LastName AS piLastName, pi.FirstName AS piFirstName,
	 pi.ORC_ID AS piORCiD, i.Name AS institution, f.Amount, i.City, i.State, i.country,  c.name as CountryName, o.FundingOrgID, o.Name AS FundingOrg, o.Abbreviation AS FundingOrgShort,
	 mm.MatchedFundingIDs  -- NCIATWP-11892: every matched Funding ID of the row's project (NULL unless searching by Funding IDs)
	FROM #baseProj base
		LEFT JOIN (SELECT ProjectID, STRING_AGG(CAST(ProjectFundingID AS VARCHAR(12)), ', ') WITHIN GROUP (ORDER BY ProjectFundingID) AS MatchedFundingIDs
			FROM (SELECT DISTINCT ProjectID, ProjectFundingID FROM #projFunding WHERE @projectFundingIDList IS NOT NULL) d GROUP BY ProjectID) mm ON mm.ProjectID = base.ProjectID
		JOIN (SELECT ProjectID, MIN(ProjectFundingID) AS ProjectFundingID FROM ProjectFunding WHERE IsActive = @isActive GROUP BY ProjectID) maxf ON base.ProjectID = maxf.ProjectID
		JOIN ProjectFunding f ON base.ProjectFundingID = f.ProjectFundingID
		JOIN FundingOrg o ON f.FundingOrgID = o.FundingOrgID
		JOIN (SELECT * FROM ProjectFundingInvestigator  WHERE IsPrincipalInvestigator = 1) pi ON pi.ProjectFundingID = base.ProjectFundingID
		JOIN Institution i ON pi.InstitutionID = i.InstitutionID
           JOIN Country c on c.Abbreviation = i.Country
	ORDER BY 
		CASE WHEN @SortCol = 'title ' AND @SortDirection = 'ASC ' THEN  LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(f.Title, CHAR(9), ''), CHAR(13), ''), CHAR(10), ''))) END ASC,
		CASE WHEN @SortCol = 'code ' AND @SortDirection = 'ASC' THEN base.AwardCode  END ASC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'ASC' THEN pi.LastName  END ASC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'ASC' THEN pi.FirstName  END ASC,
		CASE WHEN @SortCol = 'Inst ' AND @SortDirection = 'ASC' THEN i.Name  END ASC,
		CASE WHEN @SortCol = 'city ' AND @SortDirection = 'ASC' THEN i.City  END ASC,
		CASE WHEN @SortCol = 'state ' AND @SortDirection = 'ASC' THEN i.State  END ASC,
		CASE WHEN @SortCol = 'country' AND @SortDirection = 'ASC' THEN i.Country  END ASC,		
		CASE WHEN @SortCol = 'FO ' AND @SortDirection = 'ASC' THEN o.Abbreviation  END ASC,
		CASE WHEN @SortCol = 'title ' AND @SortDirection = 'DESC' THEN LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(f.Title, CHAR(9), ''), CHAR(13), ''), CHAR(10), ''))) END DESC,
		CASE WHEN @SortCol = 'code ' AND @SortDirection = 'DESC' THEN base.AwardCode  END DESC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'DESC' THEN pi.LastName  END DESC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'DESC' THEN pi.FirstName  END DESC,
		CASE WHEN @SortCol = 'Inst ' AND @SortDirection = 'DESC' THEN i.Name END DESC,
		CASE WHEN @SortCol = 'city ' AND @SortDirection = 'DESC' THEN i.City  END DESC,
		CASE WHEN @SortCol = 'state ' AND @SortDirection = 'DESC' THEN i.State  END DESC,
		CASE WHEN @SortCol = 'country' AND @SortDirection = 'DESC' THEN i.Country  END DESC,		
		CASE WHEN @SortCol = 'FO ' AND @SortDirection = 'DESC' THEN o.Abbreviation END DESC
	OFFSET ISNULL(@PageSize,50) * (ISNULL(@PageNumber, 1) - 1) ROWS
	FETCH NEXT 
		CASE WHEN @PageNumber IS NULL THEN 999999999 ELSE ISNULL(@PageSize,50)
		END ROWS ONLY


/************************/
GO
PRINT 'Deployed GetProjectsByCriteria'
GO

-- GetProjectsByInstitutions  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectsByInstitutions]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectsByInstitutions]
GO
CREATE PROCEDURE [dbo].[GetProjectsByInstitutions]    
@Institutions varchar(4000) = NULL   -- comma delimited string
AS


BEGIN
	
	SELECT * INTO #projs  FROM 
	(
		SELECT 
		AwardCode, AltAwardCode, ProjectTitle, ProjectStartDate, ProjectEndDate, TechAbstract, PublicAbstract,
			CASE IsPrincipalInvestigator
				WHEN 1 THEN PI ELSE NULL
			END AS PI,
			CASE IsPrincipalInvestigator
				WHEN 0 THEN PI ELSE NULL
			END AS Collaborator,
		Institution, [Institution CIty], [Institution Country], 
		CSOCode, CancerSite, ORC_ID, FundingOrg, FundingOrgType
		FROM
		(select f.Title AS ProjectTitle, p.AwardCode, f.AltAwardCode, p.ProjectStartDate, p.ProjectEndDate, a.TechAbstract, a.PublicAbstract, 
		CONCAT(pi.FirstName, ' ', pi.LastName) AS PI, pi.IsPrincipalInvestigator,
		i.Name AS Institution, i.City AS 'Institution CIty', i.Country AS 'Institution Country', 
		cso.CSOCode, ct.Name AS CancerSite, pi.ORC_ID, o.Name AS FundingOrg, o.Type AS FundingOrgType
		from project p
		join projectfunding f on p.projectid = f.projectid AND f.IsActive = 1
		join projectfundinginvestigator pi on f.ProjectFundingID = pi.ProjectFundingID
		join Institution i ON pi.InstitutionID = i.InstitutionID
		join FundingOrg o on f.fundingorgid = o.FundingOrgID
		join ProjectCSO cso ON cso.ProjectFundingID = f.ProjectFundingID
		join ProjectCancerType pct ON pct.ProjectFundingID = f.ProjectFundingID
		join CancerType ct ON ct.CancerTypeID = pct.CancerTypeID
		join ProjectAbstract a ON a.ProjectAbstractID = f.ProjectAbstractID
		where i.name in(
			'Fred Hutchinson Cancer Research Center', 
			'Oregon Health & Science University',
			'University of British Columbia', 
			'University of Washington',
			'British Columbia Cancer Research Centre',
			'BC Cancer Agency', 
			'BC Cancer Agency - Sindi Ahluwalia Hawkins Centre for the Southern Interior', 
			'BC Cancer Agency - Fraser Valley Cancer Centre', 
			'BC Cancer Agency - Vancouver Island Centre', 
			'BC Cancer Agency - Abbotsford Centre', 
			'BC Cancer Agency - Centre for the North')

		UNION

		select f.Title AS ProjectTitle, p.AwardCode, f.AltAwardCode, p.ProjectStartDate, p.ProjectEndDate, a.TechAbstract, a.PublicAbstract, 
		CONCAT(pi.FirstName, ' ', pi.LastName) AS PI, pi.IsPrincipalInvestigator,
		i.Name AS Institution, i.City AS 'Institution CIty', i.Country AS 'Institution Country', 
		cso.CSOCode, ct.Name AS CancerSite, pi.ORC_ID, o.Name AS FundingOrg, o.Type AS FundingOrgType
		from project p
		join projectfunding f on p.projectid = f.projectid AND f.IsActive = 1
		join projectfundinginvestigator pi on f.ProjectFundingID = pi.ProjectFundingID
		join Institution i ON pi.InstitutionID = i.InstitutionID
		join FundingOrg o on f.fundingorgid = o.FundingOrgID
		join ProjectCSO cso ON cso.ProjectFundingID = f.ProjectFundingID
		join ProjectCancerType pct ON pct.ProjectFundingID = f.ProjectFundingID
		join CancerType ct ON ct.CancerTypeID = pct.CancerTypeID
		join ProjectAbstract a ON a.ProjectAbstractID = f.ProjectAbstractID
		where i.name in(
			'Fred Hutchinson Cancer Research Center', 
			'Oregon Health & Science University',
			'University of British Columbia', 
			'University of Washington',
			'British Columbia Cancer Research Centre',
			'BC Cancer Agency', 
			'BC Cancer Agency - Sindi Ahluwalia Hawkins Centre for the Southern Interior', 
			'BC Cancer Agency - Fraser Valley Cancer Centre', 
			'BC Cancer Agency - Vancouver Island Centre', 
			'BC Cancer Agency - Abbotsford Centre', 
			'BC Cancer Agency - Centre for the North')
		 and pi.IsPrincipalInvestigator = 0) tmp		 
	) projs
	ORDER BY AwardCode, AltAwardCode, PI

	-- Concate multiple values by AwardCode
	SELECT AwardCode, 
		STUFF(
		(SELECT DISTINCT ', ' + AltAwardCode FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS AltID,

		MAX(ProjectTitle) AS ProjectTitle,

		MIN(ProjectStartDate) AS ProjectStartDate,

		MAX(ProjectEndDate) AS ProjectEndDate,

		MAX(FundingOrg) AS FundingOrg,

		MAX(FundingOrgType) AS FundingOrgType,

		MAX(TechAbstract) AS TechAbstract,

		MAX(PublicAbstract) AS PublicAbstract,
	
		MAX(PI) AS PI,
		
		STUFF(
		(SELECT DISTINCT ', ' + Collaborator FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS Collaborators,

		STUFF(
		(SELECT DISTINCT ', ' + [ORC_ID] FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS [ORC_IDs],

		STUFF(
		(SELECT DISTINCT ', ' + Institution FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS Institutions,

		STUFF(
		(SELECT DISTINCT ', ' + [Institution City] FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS [Institution Citys],

		STUFF(
		(SELECT DISTINCT ', ' + [Institution Country] FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS [Institution Countries],

		STUFF(
		(SELECT DISTINCT ', ' + CSOCode FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS csos,

		STUFF(
		(SELECT DISTINCT ', ' + CancerSite FROM #projs
		WHERE AwardCode = p.AwardCode 
		FOR XML PATH ('')), 1,2, ''
		) AS sites
	
	FROM #projs AS p
	GROUP BY AwardCode

END
GO
PRINT 'Deployed GetProjectsByInstitutions'
GO

-- GetProjectsBySearchID  (from database/MSSQL/Schema/ICRP_Optimized_data.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetProjectsBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetProjectsBySearchID]
GO
CREATE PROCEDURE [dbo].[GetProjectsBySearchID]
    @PageSize int = 50, -- return all by default
	@PageNumber int = 1, -- return all results by default; otherwise pass in the page number
	@SortCol varchar(50) = 'title', -- Ex: 'title', 'pi', 'code', 'inst', 'FO',....
	@SortDirection varchar(4) = 'ASC',  -- 'ASC' or 'DESC'
    @SearchID INT,
	@ResultCount INT OUTPUT  -- return the searchID		
AS   
	DECLARE @isActive BIT = CASE WHEN EXISTS (SELECT 1 FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND ProjectStatus = 'Inactive') THEN 0 ELSE 1 END  -- NCIATWP-11796: this search's mode (Inactive only for Manager searches)
	-- NCIATWP-11892 (option A): a search by Funding IDs shows the matched sub-project(s), not the lowest Funding ID
	DECLARE @fundingIDs VARCHAR(4000) = (SELECT ProjectFundingIDList FROM SearchCriteria WHERE SearchCriteriaID = @SearchID AND @SearchID > 0)
	SELECT ProjectID, ProjectFundingID INTO #matched FROM ProjectFunding
	WHERE @fundingIDs IS NOT NULL AND IsActive = @isActive AND ProjectFundingID IN (SELECT [VALUE] FROM dbo.ToIntTable(@fundingIDs))

	------------------------------------------------------
	-- Get saved search results by searchID
	------------------------------------------------------	
	DECLARE @Result TABLE (
		ProjectID INT NOT NULL
	)

    -- Insert distinct ProjectID values into the table variable
    INSERT INTO @Result (ProjectID)
    SELECT DISTINCT srp.ProjectID
    FROM SearchResultProject srp
    WHERE srp.SearchCriteriaID = @SearchID;

	DECLARE @ProjectIDs VARCHAR(max) 
	IF @SearchID = 0
	BEGIN
        INSERT INTO @Result SELECT DISTINCT ProjectID From vwActiveProjects
		SELECT @ResultCount = COUNT(*) FROM @Result
	END
	ELSE
	BEGIN
		SELECT @ResultCount=ResultCount, @ProjectIDs = Results FROM SearchResult WHERE SearchCriteriaID = @SearchID		
		-- count only projects that are still visible (a status change may have hidden some since this search was saved)
		IF EXISTS (SELECT 1 FROM @Result)
			SELECT @ResultCount = COUNT(*) FROM @Result r JOIN (SELECT ProjectID FROM vwActiveProjects WHERE @isActive = 1 UNION ALL SELECT ProjectID FROM Project WHERE @isActive = 0 AND IsActive = 0) a ON a.ProjectID = r.ProjectID
	END

	SELECT ProjectID INTO #base FROM @Result

	--------------------------------------------------------------------
	-- Sort and Pagination
	--   Note: Return only base projects and projects' most recent funding
	--------------------------------------------------------------------
	SELECT r.ProjectID, p.AwardCode, minf.projectfundingID AS LastProjectFundingID,LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(f.Title, CHAR(9), ''), CHAR(13), ''), CHAR(10), ''))) AS Title, pi.LastName AS piLastName, pi.FirstName AS piFirstName, pi.ORC_ID AS piORCiD, i.Name AS institution, 
		f.Amount, i.City, i.State, i.country, c.name as CountryName, o.FundingOrgID, o.Name AS FundingOrg, o.Abbreviation AS FundingOrgShort,
		mm.MatchedFundingIDs  -- NCIATWP-11892: every matched Funding ID of the row's project (NULL unless searching by Funding IDs)
	FROM #base r
		JOIN Project p ON r.ProjectID = p.ProjectID
		JOIN (SELECT ProjectID, MIN(ProjectFundingID) AS ProjectFundingID FROM ProjectFunding f WHERE IsActive = @isActive
			AND (@fundingIDs IS NULL OR ProjectFundingID IN (SELECT ProjectFundingID FROM #matched)) GROUP BY ProjectID) minf ON r.ProjectID = minf.ProjectID
		LEFT JOIN (SELECT ProjectID, STRING_AGG(CAST(ProjectFundingID AS VARCHAR(12)), ', ') WITHIN GROUP (ORDER BY ProjectFundingID) AS MatchedFundingIDs
			FROM #matched GROUP BY ProjectID) mm ON mm.ProjectID = r.ProjectID
		JOIN ProjectFunding f ON minf.ProjectFundingID = f.projectFundingID
		JOIN  (SELECT * FROM ProjectFundingInvestigator WHERE IsPrincipalInvestigator = 1) pi ON f.projectFundingID = pi.projectFundingID
		JOIN Institution i ON i.InstitutionID = pi.InstitutionID
		JOIN FundingOrg o ON o.FundingOrgID = f.FundingOrgID
		 JOIN Country c on c.Abbreviation = i.Country
	ORDER BY 
		CASE WHEN @SortCol = 'title' AND @SortDirection = 'ASC' THEN  LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(f.Title, CHAR(9), ''), CHAR(13), ''), CHAR(10), '')))  END ASC, --title ASC
		CASE WHEN @SortCol = 'code ' AND @SortDirection = 'ASC' THEN p.AwardCode  END ASC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'ASC' THEN pi.LastName  END ASC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'ASC' THEN pi.FirstName  END ASC,
		CASE WHEN @SortCol = 'Inst ' AND @SortDirection = 'ASC' THEN i.Name  END ASC,
		CASE WHEN @SortCol = 'city ' AND @SortDirection = 'ASC' THEN i.City  END ASC,
		CASE WHEN @SortCol = 'state ' AND @SortDirection = 'ASC' THEN i.State  END ASC,
		CASE WHEN @SortCol = 'country' AND @SortDirection = 'ASC' THEN i.Country  END ASC,
		CASE WHEN @SortCol = 'FO ' AND @SortDirection = 'ASC' THEN o.Abbreviation  END ASC,
		CASE WHEN @SortCol = 'title' AND @SortDirection = 'DESC' THEN  LTRIM(RTRIM(REPLACE(REPLACE(REPLACE(f.Title, CHAR(9), ''), CHAR(13), ''), CHAR(10), '')))  END DESC,
		CASE WHEN @SortCol = 'code ' AND @SortDirection = 'DESC' THEN p.AwardCode  END DESC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'DESC' THEN pi.LastName  END DESC,
		CASE WHEN @SortCol = 'pi ' AND @SortDirection = 'DESC' THEN pi.FirstName  END DESC,
		CASE WHEN @SortCol = 'Inst ' AND @SortDirection = 'DESC' THEN i.Name END DESC,
		CASE WHEN @SortCol = 'city ' AND @SortDirection = 'DESC' THEN i.City  END DESC,
		CASE WHEN @SortCol = 'state ' AND @SortDirection = 'DESC' THEN i.State  END DESC,
		CASE WHEN @SortCol = 'country' AND @SortDirection = 'DESC' THEN i.Country  END DESC,
		CASE WHEN @SortCol = 'FO ' AND @SortDirection = 'DESC' THEN o.Abbreviation  END DESC
	OFFSET ISNULL(@PageSize,50) * (ISNULL(@PageNumber, 1) - 1) ROWS
	FETCH NEXT 
		CASE WHEN @PageNumber IS NULL THEN 999999999 ELSE ISNULL(@PageSize,50)
		END ROWS ONLY
    											  
/******************************/
GO
PRINT 'Deployed GetProjectsBySearchID'
GO

-- GetSearchCriteriaBySearchID  (from database/MSSQL/Schema/ICRP_StoredProcedures.sql)
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
IF OBJECT_ID(N'[dbo].[GetSearchCriteriaBySearchID]', N'P') IS NOT NULL DROP PROCEDURE [dbo].[GetSearchCriteriaBySearchID]
GO
CREATE PROCEDURE [dbo].[GetSearchCriteriaBySearchID]
    @SearchID INT
AS  

DECLARE @SearchCriteria TABLE
(
	[Name] varchar(50),
	[Value] varchar(250)
)

IF @SearchID = 0
BEGIN
	SELECT * FROM @SearchCriteria
END
ELSE
BEGIN
	DECLARE @filterList varchar(2000)

	SELECT * INTO #criteria FROM SearchCriteria WHERE SearchCriteriaID = @SearchID
	IF EXISTS (SELECT * FROM #criteria WHERE ProjectStatus = 'Inactive')  -- NCIATWP-11796: Manager search for inactive projects
		INSERT INTO @SearchCriteria SELECT 'Project Status:', 'Inactive' FROM #criteria
	IF EXISTS (SELECT * FROM #criteria WHERE ProjectFundingIDList IS NOT NULL)  -- NCIATWP-11892
		INSERT INTO @SearchCriteria SELECT 'Funding ID(s):', LEFT(ProjectFundingIDList, 250) FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE TermSearchType IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Term Search Type:', TermSearchType FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE Terms IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Terms:', Terms FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE ProjectTypeList IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Project Type(s):', ProjectTypeList FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE AwardCode IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Award Code:', AwardCode FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE Institution IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Institution:', Institution FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE piLastName IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'PI Last Name:', piLastName FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE piFirstName IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'PI First Name:', piFirstName FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE piORCiD IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'PI ORCiD', piORCiD FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE YearList IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Year(s):', YearList FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE CityList IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'City:', CityList FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE StateList IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'State:', StateList FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE CountryList IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Country(ies):', CountryList FROM #criteria

	IF EXISTS (SELECT * FROM #criteria WHERE IncomeGroupList IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Income Group(s):', IncomeGroupList FROM #criteria

	SELECT @filterList= RegionList FROM #criteria
	IF @filterList IS NOT NULL
	BEGIN
		INSERT INTO @SearchCriteria VALUES ('Region(s):', '')
		INSERT INTO @SearchCriteria SELECT '', Name FROM lu_Region WHERE RegionID IN (SELECT * FROM dbo.ToIntTable(@filterList))
	END

	IF EXISTS (SELECT * FROM #criteria WHERE FundingOrgTypeList IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Funding Org Type(s):', FundingOrgTypeList FROM #criteria	


	SELECT @filterList= FundingOrgList FROM #criteria
	IF @filterList IS NOT NULL
	BEGIN
		INSERT INTO @SearchCriteria VALUES ('Funding Organization(s):', '')
		INSERT INTO @SearchCriteria SELECT '', SponsorCode + ' - ' + Name FROM FundingOrg WHERE FundingOrgID IN (SELECT * FROM dbo.ToIntTable(@filterList))
	END

	SELECT @filterList= ChildhoodCancerList FROM #criteria
	IF @filterList IS NOT NULL
	BEGIN
		INSERT INTO @SearchCriteria VALUES ('Childhood Cancer Type(s):', '')
		INSERT INTO @SearchCriteria SELECT '', '' + ChildhoodCancerType FROM lu_ChildhoodCancer WHERE ChildhoodCancerID IN (SELECT * FROM dbo.ToIntTable(@filterList))
	END

	IF EXISTS (SELECT * FROM #criteria WHERE [InvestigatorType] IS NOT NULL)
		INSERT INTO @SearchCriteria SELECT 'Investigator Search Type:', [InvestigatorType] FROM #criteria

	SELECT @filterList= CancerTypeList FROM #criteria
	IF @filterList IS NOT NULL
	BEGIN
		INSERT INTO @SearchCriteria VALUES ('Cancer Type(s):', '')
		INSERT INTO @SearchCriteria SELECT '', Name FROM CancerType WHERE CancerTypeID IN (SELECT * FROM dbo.ToIntTable(@filterList))
	END

	SELECT @filterList= CSOList FROM #criteria
	IF @filterList IS NOT NULL
	BEGIN
		INSERT INTO @SearchCriteria VALUES ('CSO(s):', '')
		INSERT INTO @SearchCriteria SELECT '', Name FROM CSO WHERE Code IN (SELECT * FROM dbo.ToStrTable(@filterList))
	END

		select * from @SearchCriteria
END
GO
PRINT 'Deployed GetSearchCriteriaBySearchID'
GO


/* ======================================================================
   Step 9 of 9: verification
   ====================================================================== */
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
PRINT '--- replaced procedures: expect 33 changed since the baseline was taken in step 1';
SELECT COUNT(*) AS replaced FROM sys.procedures
WHERE SCHEMA_NAME(schema_id) = 'dbo' AND name IN (N'AddNewSearchBySearchID',N'GetMapCitiesBySearchID',N'GetMapCountriesBySearchID',N'GetMapInstitutionsBySearchID',N'GetMapRegionsBySearchID',N'GetProjectAwardStatsBySearchID',N'GetProjectAwardStatsBySearchIDBase',N'GetProjectCSOStatsBySearchID',N'GetProjectCSOStatsBySearchIDBase',N'GetProjectCSOandCancerTypeExportsBySearchID',N'GetProjectCSOsBySearchID',N'GetProjectCancerTypeStatsBySearchID',N'GetProjectCancerTypeStatsBySearchIDBase',N'GetProjectCancerTypesBySearchID',N'GetProjectChildhoodCancerStatsBySearchID',N'GetProjectChildhoodCancerStatsBySearchIDBase',N'GetProjectCollaboratorsBysearchID',N'GetProjectCountryStatsBySearchID',N'GetProjectCountryStatsBySearchIDBase',N'GetProjectDetail',N'GetProjectExportsBySearchID',N'GetProjectExportsSingleBySearchID',N'GetProjectFundingOrgStatsBySearchID',N'GetProjectFundingOrgStatsBySearchIDBase',N'GetProjectInstitutionStatsBySearchID',N'GetProjectInstitutionStatsBySearchIDBase',N'GetProjectSearchSummaryBySearchID',N'GetProjectTypeStatsBySearchID',N'GetProjectTypeStatsBySearchIDBase',N'GetProjectsByCriteria',N'GetProjectsByInstitutions',N'GetProjectsBySearchID',N'GetSearchCriteriaBySearchID')
  AND modify_date >= (SELECT MIN(saved_at) FROM dbo.ReleaseBackup_NCIATWP11791);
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
PRINT '=== NCIATWP-11791 apply finished ===';
GO
