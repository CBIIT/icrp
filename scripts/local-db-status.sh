#!/usr/bin/env bash
# Show the Active/Inactive status of projects and their sub-projects in the LOCAL icrp_data (read-only).
#
# Usage: scripts/local-db-status.sh ID [ID ...]
#   Each ID is looked up as a ProjectID (parent: shows it and all its sub-projects) and as a ProjectFundingID
#   (shows that sub-project and its parent).
#   e.g. scripts/local-db-status.sh 340 347
set -euo pipefail
# shellcheck source=local-db/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/local-db/lib.sh"
[ $# -ge 1 ] || die "Usage: scripts/local-db-status.sh ID [ID ...]"
ids=""
for id in "$@"; do
  [[ "$id" =~ ^[0-9]+$ ]] || die "Not a whole number: $id"
  ids="${ids:+$ids,}$id"
done
require_docker
load_env
dc exec -T mssql sqlq -d icrp_data -W -Q "SET NOCOUNT ON;
SELECT p.ProjectID, CAST(p.AwardCode AS VARCHAR(20)) AS AwardCode,
  CASE p.IsActive WHEN 1 THEN 'Active' ELSE 'INACTIVE' END AS ParentStatus,
  f.ProjectFundingID, CAST(f.AltAwardCode AS VARCHAR(30)) AS SubProjectCode,
  CASE f.IsActive WHEN 1 THEN 'Active' ELSE 'INACTIVE' END AS SubProjectStatus,
  CAST(f.StatusUpdatedBy AS VARCHAR(30)) AS ChangedBy, CONVERT(VARCHAR(16), f.StatusUpdatedDate, 120) AS ChangedOn
FROM dbo.Project p
  JOIN dbo.ProjectFunding f ON f.ProjectID = p.ProjectID
WHERE p.ProjectID IN ($ids)
  OR p.ProjectID IN (SELECT ProjectID FROM dbo.ProjectFunding WHERE ProjectFundingID IN ($ids))
ORDER BY p.ProjectID, f.ProjectFundingID;" </dev/null
