<?php

namespace Drupal\db_search_api;

use PDO;
use Drupal\Component\Utility\Html;
use Symfony\Component\HttpFoundation\JsonResponse;

/**
 * Who may see inactive projects in Search and Analyze (NCIATWP-11796).
 *
 * The visibility mode is always decided here, on the server, from the current
 * user's roles: only the ICRP Manager role may search for inactive projects.
 * Everyone else (anonymous users, Partners and administrators) always gets
 * Active, whatever the request asks for.
 */
class ProjectStatusAccess {

  const ACTIVE = 'Active';
  const INACTIVE = 'Inactive';

  /**
   * Whether the current user has the ICRP Manager role.
   */
  public static function isManager(): bool {
    return in_array('manager', \Drupal::currentUser()->getRoles(), TRUE);
  }

  /**
   * The mode to search in: Inactive only when a Manager asks for it.
   *
   * @param mixed $requested
   *   The project_status value from the request ('active' or 'inactive').
   */
  public static function resolveSearchMode($requested): string {
    return self::isManager() && strcasecmp(trim((string) $requested), self::INACTIVE) === 0
      ? self::INACTIVE
      : self::ACTIVE;
  }

  /**
   * Whether the current user may open a saved search.
   *
   * Search IDs are sequential, so a non-manager must not be able to open a
   * Manager's search for inactive projects by guessing its ID.
   *
   * @param \PDO $pdo
   *   A connection to icrp_data.
   * @param mixed $search_id
   *   The saved search ID; 0 or less is the default (unfiltered, active) search.
   */
  public static function canViewSearch(PDO $pdo, $search_id): bool {
    return self::isManager() || !self::isInactiveSearch($pdo, $search_id);
  }

  /**
   * Whether a saved search was built in Inactive mode (a Manager's search).
   *
   * @param \PDO $pdo
   *   A connection to icrp_data (not icrp_dataload, which has no such column).
   * @param mixed $search_id
   *   The saved search ID.
   */
  public static function isInactiveSearch(PDO $pdo, $search_id): bool {
    $search_id = intval($search_id);
    if ($search_id <= 0) {
      return FALSE;
    }
    $stmt = $pdo->prepare('SELECT ProjectStatus FROM SearchCriteria WHERE SearchCriteriaID = :search_id');
    $stmt->bindValue(':search_id', $search_id, PDO::PARAM_INT);
    $stmt->execute();
    return $stmt->fetchColumn() === self::INACTIVE;
  }

  /**
   * Cleans a list of IDs typed by a Manager (NCIATWP-11892): keeps whole
   * numbers only, removes duplicates and returns them comma-separated, or NULL
   * when there are none. Accepts commas, spaces or line breaks between IDs.
   *
   * @param mixed $raw
   *   The text from the request.
   * @param int $max
   *   Most IDs kept.
   */
  public static function sanitizeIdList($raw, int $max = 1000): ?string {
    if (!is_string($raw) || trim($raw) === '') {
      return NULL;
    }
    preg_match_all('/\d+/', $raw, $matches);
    $kept = [];
    $length = 0;
    foreach (array_unique($matches[0]) as $digits) {
      $id = ltrim($digits, '0');
      // Whole numbers that fit SQL Server's INT, and a list that fits the 4000-character column
      if ($id === '' || strlen($id) > 10 || (int) $id > 2147483647) {
        continue;
      }
      if (count($kept) >= $max || $length + strlen($id) + 1 > 4000) {
        break;
      }
      $kept[] = $id;
      $length += strlen($id) + 1;
    }
    return $kept ? implode(',', $kept) : NULL;
  }

  /**
   * What non-managers see instead of an inactive project (Luba, 2026-11-16).
   */
  const INACTIVE_MESSAGE = 'This project is no longer active.';

  /**
   * A base/parent project's status (NCIATWP-11799), or NULL if there's no such project.
   *
   * @param \PDO $pdo
   *   A connection to icrp_data.
   * @param mixed $project_id
   *   The ProjectID.
   *
   * @return array|null
   *   is_active, is_visible (whether the public sees it: active, with at least one active sub-project or none at all,
   *   the rule behind vwActiveProjects), updated_by and updated_date (YYYY-MM-DD; both NULL if never changed).
   */
  public static function projectStatus(PDO $pdo, $project_id): ?array {
    $stmt = $pdo->prepare('SELECT p.IsActive, p.StatusUpdatedBy, p.StatusUpdatedDate,
        CASE WHEN EXISTS (SELECT 1 FROM vwActiveProjects v WHERE v.ProjectID = p.ProjectID) THEN 1 ELSE 0 END AS IsVisible
      FROM Project p WHERE p.ProjectID = :project_id');
    $stmt->bindValue(':project_id', intval($project_id), PDO::PARAM_INT);
    $stmt->execute();
    $row = $stmt->fetch(PDO::FETCH_ASSOC);
    return $row ? [
      'is_active' => (bool) $row['IsActive'],
      'is_visible' => (bool) $row['IsVisible'],
      'updated_by' => $row['StatusUpdatedBy'],
      'updated_date' => self::formatDate($row['StatusUpdatedDate']),
    ] : NULL;
  }

  /**
   * The statuses of a project's sub-projects (NCIATWP-11797), keyed by ProjectFundingID.
   *
   * @param \PDO $pdo
   *   A connection to icrp_data.
   * @param mixed $project_id
   *   The ProjectID.
   *
   * @return array
   *   ProjectFundingID => is_active, updated_by, updated_date (YYYY-MM-DD; both NULL if never changed).
   */
  public static function fundingStatuses(PDO $pdo, $project_id): array {
    $stmt = $pdo->prepare('SELECT ProjectFundingID, IsActive, StatusUpdatedBy, StatusUpdatedDate
      FROM ProjectFunding WHERE ProjectID = :project_id');
    $stmt->bindValue(':project_id', intval($project_id), PDO::PARAM_INT);
    $stmt->execute();
    $statuses = [];
    foreach ($stmt->fetchAll(PDO::FETCH_ASSOC) as $row) {
      $statuses[(int) $row['ProjectFundingID']] = [
        'is_active' => (bool) $row['IsActive'],
        'updated_by' => $row['StatusUpdatedBy'],
        'updated_date' => self::formatDate($row['StatusUpdatedDate']),
      ];
    }
    return $statuses;
  }

  /**
   * One sub-project's status (NCIATWP-11798), or NULL if there's no such sub-project.
   *
   * @param \PDO $pdo
   *   A connection to icrp_data.
   * @param mixed $funding_id
   *   The ProjectFundingID.
   *
   * @return array|null
   *   is_active, updated_by, updated_date: the sub-project's own status, shown to Managers; and is_visible: whether
   *   the public may see it, which also requires its base project to be active. Status changes keep an inactive
   *   project's sub-projects inactive, but a data upload can add a new (active by default) sub-project to it.
   */
  public static function fundingStatus(PDO $pdo, $funding_id): ?array {
    $stmt = $pdo->prepare('SELECT f.IsActive, f.StatusUpdatedBy, f.StatusUpdatedDate,
        CASE WHEN f.IsActive = 1 AND p.IsActive = 1 THEN 1 ELSE 0 END AS IsVisible
      FROM ProjectFunding f JOIN Project p ON p.ProjectID = f.ProjectID
      WHERE f.ProjectFundingID = :funding_id');
    $stmt->bindValue(':funding_id', intval($funding_id), PDO::PARAM_INT);
    $stmt->execute();
    $row = $stmt->fetch(PDO::FETCH_ASSOC);
    return $row ? [
      'is_active' => (bool) $row['IsActive'],
      'is_visible' => (bool) $row['IsVisible'],
      'updated_by' => $row['StatusUpdatedBy'],
      'updated_date' => self::formatDate($row['StatusUpdatedDate']),
    ] : NULL;
  }

  /**
   * The page non-managers get instead of an inactive project or sub-project.
   *
   * Never cached, because a Manager can change the status at any time.
   *
   * @param string $title
   *   The page heading.
   */
  public static function inactivePage(string $title): array {
    \Drupal::service('page_cache_kill_switch')->trigger();
    return [
      '#markup' => '<div class="native-font"><h1 class="h1">' . Html::escape($title) . '</h1>'
        . '<p class="project-inactive-message margin-top">' . self::INACTIVE_MESSAGE . '</p></div>',
      '#cache' => ['max-age' => 0],
    ];
  }

  /**
   * A SQL Server datetime as YYYY-MM-DD, or NULL.
   */
  private static function formatDate($value): ?string {
    if ($value === NULL || $value === '') {
      return NULL;
    }
    if ($value instanceof \DateTimeInterface) {
      return $value->format('Y-m-d');
    }
    return substr((string) $value, 0, 10);
  }

  /**
   * The response for a non-manager asking for a Manager's inactive search.
   */
  public static function forbiddenResponse(): JsonResponse {
    return new JsonResponse(['error' => 'This search is not available.'], 403);
  }

}
