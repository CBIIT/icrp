-- Find demo candidates on a tier: READ-ONLY, changes nothing.
--   scripts/local-db-run-sql-tier.sh --tier qa scripts/local-db/release-11791/find-demo-projects.sql
--
-- The demo needs one base project with several Active sub-projects, modest in size, so the
-- browser steps stay quick and the before/after screenshots stay readable.
-- Title lives on ProjectFunding (see GetProjectDetail), not on ProjectAbstract.
SET NOCOUNT ON;
USE icrp_data;
GO
PRINT '=== Base projects with 2 to 5 Active sub-projects, all currently Active ===';
PRINT '    Pick one for the inactivate / re-activate steps, and note its sample sub-project id';
PRINT '    for the Project Details tick-box steps. Prefer a short award code and a short title.';
SELECT TOP 15
       p.ProjectID                              AS base_project_id,
       CAST(p.AwardCode AS VARCHAR(20))         AS award_code,
       x.active_sub_projects,
       x.sample_sub_project_id,
       CAST(LEFT(t.Title, 55) AS VARCHAR(55))   AS title
FROM dbo.Project p
CROSS APPLY (SELECT COUNT(*) AS active_sub_projects, MIN(f.ProjectFundingID) AS sample_sub_project_id
             FROM dbo.ProjectFunding f
             WHERE f.ProjectID = p.ProjectID AND f.IsActive = 1) x
OUTER APPLY (SELECT TOP 1 f2.Title FROM dbo.ProjectFunding f2
             WHERE f2.ProjectID = p.ProjectID AND f2.IsActive = 1
             ORDER BY f2.ProjectFundingID) t
WHERE p.IsActive = 1 AND x.active_sub_projects BETWEEN 2 AND 5
ORDER BY x.active_sub_projects DESC, p.ProjectID;
GO
PRINT '=== Sanity: nothing is inactive on this tier yet (both expect 0) ===';
SELECT (SELECT COUNT(*) FROM dbo.Project WHERE IsActive = 0)        AS inactive_projects,
       (SELECT COUNT(*) FROM dbo.ProjectFunding WHERE IsActive = 0) AS inactive_sub_projects;
GO
