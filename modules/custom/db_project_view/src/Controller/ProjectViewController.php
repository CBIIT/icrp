<?php
/**
 * @file
 * Contains \Drupal\db_project_view\Controller\ProjectViewController.
 */
namespace Drupal\db_project_view\Controller;
use Drupal\Core\Controller\ControllerBase;
use Symfony\Component\HttpFoundation\Request;
use Symfony\Component\HttpFoundation\Response;
use Symfony\Component\HttpFoundation\JsonResponse;
use Drupal\db_search_api\ProjectStatusAccess;
use PDO;

class ProjectViewController extends ControllerBase {

  /** Field mappings of database results to template variables */
  const FIELD_MAP = [
    'project_details' => [
      'Title' => 'project_title',
      'AwardCode' => 'award_code',
      'ProjectStartDate' => 'project_start_date',
      'ProjectEndDate' => 'project_end_date',
      "IsChildhood" => 'is_childhood',
      'TechAbstract' => 'technical_abstract',
      'PublicAbstract' => 'public_abstract',
      'FundingMechanism' => 'funding_mechanism',
      'LastProjectFundingID' => 'project_funding_id',
    ],
    'project_funding_details' => [
      'ProjectFundingID' => 'project_funding_id',
      'title' => 'project_title',
      'piLastName' => 'pi_last_name',
      'piFirstName' => 'pi_first_name',
      'ORC_ID' => 'pi_orcid',
      'CollabCount' => 'collaborator_count',
      'Institution' => 'institution',
      'City' => 'city',
      'State' => 'state',
      'Country' => 'country',
      'Region' => 'region',
      'Category' => 'award_type',
      'AltAwardCode' => 'alt_award_code',
      'FundingOrganization' => 'funding_organization',
      'BudgetStartDate' => 'budget_start_date',
      'BudgetEndDate' => 'budget_end_date',
    ],
    'cancer_types' => [
      'CancerType' => 'cancer_type',
      'Description' => 'description',
      'ICRPCode' => 'icrp_code',
      'ICD10CodeInfo' => 'icd10_code',
      'SiteURL' => 'cancer_type_url',
    ],
    'cso_research_areas' => [
      'CSOCode' => 'cso_code',
      'CategoryName' => 'cso_category',
      'CSOName' => 'cso_name',
      'ShortName' => 'cso_short_name'
    ],
  ];


  const FUNDING_FIELD_MAP = [
    'project_funding_details' => [
      'Title' => 'project_title',
      'piName' => 'pi_name',
      'ORC_ID' => 'pi_orcid',
      'IsPrincipalInvestigator' => 'is_pi',
      'Institution' => 'institution',
      'City' => 'city',
      'State' => 'state',
      'Country' => 'country',
      'Latitude' => 'lat',
      'Longitude' => 'long',
      'Region' => 'region',
      'Category' => 'award_type',
      'AltAwardCode' => 'alt_award_code',
      'FundingOrg' => 'funding_organization',
      'BudgetStartDate' => 'budget_start_date',
      'BudgetEndDate' => 'budget_end_date',
      'Amount' => 'funding_amount',
      'TechAbstract' => 'technical_abstract',
      'PublicAbstract' => 'public_abstract',
      'Source_ID' => 'source_id',
      'currency' => 'currency',
      'MechanismCode' => 'mechanism_code',
      'MechanismTitle' => 'mechanism_title',
      'FundingMechanism' => 'funding_mechanism',
      'FundingContact' => 'funding_contact',
    ],
    'cancer_types' => [
      'CancerType' => 'cancer_type',
      'Description' => 'description',
      'ICRPCode' => 'icrp_code',
      'ICD10CodeInfo' => 'icd10_code',
      'SiteURL' => 'cancer_type_url',
    ],
    'cso_research_areas' => [
      'CSOCode' => 'cso_code',
      'CategoryName' => 'cso_category',
      'CSOName' => 'cso_name',
      'ShortName' => 'cso_short_name'
    ],

  ];

  public static function get_dsn($cfg): string {
    $dsn = [
      'Server' => "$cfg[host],$cfg[port]",
      'Database' => $cfg['database'],
    ] + ($cfg['dsnOptions'] ?? []);  

    $dsnString = join(';', array_map(
      fn($k, $v) => "$k=$v", 
      array_keys($dsn), 
      array_values($dsn)
    ));

    return "$cfg[driver]:$dsnString";
  }


  /**
   * Returns a PDO connection to a database
   * @param $cfg - An associative array containing connection parameters
   *   driver:    DB Driver
   *   server:    Server Name
   *   database:  Database
   *   user:      Username
   *   password:  Password
   *
   * @return A PDO connection
   * @throws PDOException
   */
  function get_connection($config_key = 'icrp_database') {
    $cfg = \Drupal::config($config_key)->get();

    // default configuration options
    $cfg['options'] = [
      PDO::SQLSRV_ATTR_ENCODING    => PDO::SQLSRV_ENCODING_UTF8,
      PDO::ATTR_ERRMODE            => PDO::ERRMODE_EXCEPTION,
      PDO::ATTR_DEFAULT_FETCH_MODE => PDO::FETCH_ASSOC,
  //  PDO::ATTR_EMULATE_PREPARES   => false,
    ];

    // create new PDO object
    return new PDO(
      self::get_dsn($cfg),
      $cfg['username'],
      $cfg['password'],
      $cfg['options']
    );
  }

  /**
  * Adds CORS Headers to a response
  */
  public function add_cors_headers($response) {
    $response->headers->set('Access-Control-Allow-Headers', 'origin, content-type, accept');
    $response->headers->set('Access-Control-Allow-Origin', '*');
    $response->headers->set('Access-Control-Allow-Methods', 'POST, GET, PUT, DELETE, PATCH, OPTIONS');

    return $response;
  }

  public function get_project($project_id, $config_key = 'icrp_database') {
    $pdo = self::get_connection($config_key);

    $queries = [
      'project_details' => 'GetProjectDetail :project_id',
      'project_funding_details' => 'GetProjectFunding :project_id',
      'cancer_types' => 'GetProjectCancerType :project_funding_id',
      'cso_research_areas' => 'GetProjectCSO :project_funding_id',
    ];

    $stmt = $pdo->prepare($queries['project_details']);
    $stmt->execute([':project_id' => $project_id]);
    $project_funding_id = $stmt->fetch(PDO::FETCH_ASSOC)['LastProjectFundingID'];

    // map queries to return values
    return array_reduce(
      array_map(function($key, $value) use ($pdo, $project_id, $project_funding_id) {
        $stmt = $pdo->prepare($value);

        if (in_array($key, ['project_details', 'project_funding_details'])) {
          $stmt->execute([':project_id' => $project_id]);
        }

        elseif (in_array($key, ['cancer_types', 'cso_research_areas'])) {
          $stmt->execute([':project_funding_id' => $project_funding_id]);
        }

        // map the result of each query to each template key
        return [$key => array_map(function($row) use ($key) {

          // map each field in the row to a template variable
          return array_reduce(
            array_map(function($row_key, $row_value) use ($key) {
                return [self::FIELD_MAP[$key][$row_key] => $row_value];
            }, array_keys($row), $row)
          , 'array_merge', []);
        }, $stmt->fetchAll(PDO::FETCH_ASSOC))];
      }, array_keys($queries), $queries),
    'array_merge', []);
  }


  public function get_funding($funding_id, $config_key = 'icrp_database') {
    $pdo = self::get_connection($config_key);

    $queries = [
      'project_funding_details' => 'GetProjectFundingDetail :funding_id',
      'cso_research_areas' => 'GetProjectCSO :funding_id',
      'cancer_types' => 'GetProjectCancerType :funding_id',
    ];

    // map queries to return values
    $results = array_reduce(
      array_map(function($key, $value) use ($pdo, $funding_id) {
        $stmt = $pdo->prepare($value);
        $stmt->execute([':funding_id' => $funding_id]);
        // map the result of each query to each template key
        return [$key => array_map(function($row) use ($key) {

          // map each field in the row to a template variable
          return array_reduce(
            array_map(function($row_key, $row_value) use ($key) {
                return [self::FUNDING_FIELD_MAP[$key][$row_key] => $row_value];
            }, array_keys($row), $row)
          , 'array_merge', []);
        }, $stmt->fetchAll(PDO::FETCH_ASSOC))];
      }, array_keys($queries), $queries),
    'array_merge', []);
    $funding_details = $results['project_funding_details'];
    $results['project_funding_details'] = array_shift($funding_details);
    $results['collaborators'] = $funding_details;
    return $results;
  }



  public function getProjectDetailsContentDeprecated($project_id) {
    $results = self::get_visible_project($project_id);
    if (!empty($results['project_inactive'])) {
      return ProjectStatusAccess::inactivePage('Project Details');
    }
    \Drupal::service('page_cache_kill_switch')->trigger();  // the status can change at any time (NCIATWP-11799)
    return [
      '#theme' => 'db_project_view',
      '#project_details' => $results['project_details'][0],
      '#project_funding_details' => $results['project_funding_details'],
      '#cancer_types' => $results['cancer_types'],
      '#cso_research_areas' => $results['cso_research_areas'],
      '#attached' => [
        'library' => [
          'db_project_view/resources'
        ],
      ],
      '#cache' => [
        'max-age' => 0,
      ],
    ];
  }

  /**
   * Project data for the public Project Details page, by role (NCIATWP-11799).
   *
   * Non-managers get only ['project_inactive' => TRUE] for a project the public doesn't see (inactive, or active with
   * no active sub-projects), so none of its data leaves the server. Managers always get the data, plus the project's
   * status, who last changed it and when. 'is_manager' tells the page which tools to show.
   */
  public function get_visible_project($project_id): array {
    $is_manager = ProjectStatusAccess::isManager();
    $pdo = self::get_connection();
    $status = ProjectStatusAccess::projectStatus($pdo, $project_id);
    if ($status && !$status['is_visible'] && !$is_manager) {
      return ['project_inactive' => TRUE, 'is_manager' => FALSE];
    }
    $results = self::get_project($project_id);
    $results['is_manager'] = $is_manager;
    if ($status) {
      // Sub-projects (NCIATWP-11797): Managers see each one's status; everyone else sees active ones only
      $funding = ProjectStatusAccess::fundingStatuses($pdo, $project_id);
      $rows = [];
      foreach ($results['project_funding_details'] as $row) {
        // a row missing from the status list is treated as inactive (fail closed)
        $row_status = $funding[(int) $row['project_funding_id']] ?? ['is_active' => FALSE, 'updated_by' => NULL, 'updated_date' => NULL];
        if ($is_manager) {
          $row['is_active'] = $row_status['is_active'];
          $row['status_updated_by'] = $row_status['updated_by'];
          $row['status_updated_date'] = $row_status['updated_date'];
          $rows[] = $row;
        }
        elseif ($row_status['is_active']) {
          $rows[] = $row;
        }
      }
      $results['project_funding_details'] = $rows;
      if ($is_manager) {
        $results['project_status'] = $status;
      }
    }
    return $results;
  }










  public function getProjectDetails($project_id) {
    $results = self::get_visible_project($project_id);
    return self::add_cors_headers(new JsonResponse($results));
  }

  public function getProjectDetailsReview($project_id) {
    $results = self::get_project($project_id, 'icrp_load_database');
    return self::add_cors_headers(new JsonResponse($results));
  }


  public function getProjectDetailsContent($project_id) {
    return [
      '#type' => 'markup',
      '#theme' => 'project_view_component',
      '#project_id' => $project_id,
      '#data_title' => 'Project Details',
      '#data_source' => '',
      '#attached' => [
        'library' => [
          'db_project_view/project_view_resources'
        ],
      ],
    ];
  }

  public function getProjectDetailsReviewContent($project_id) {
    return [
      '#type' => 'markup',
      '#theme' => 'project_view_component',
      '#project_id' => $project_id,
      '#data_title' => 'Data Review - Project Details',
      '#data_source' => '/review',
      '#attached' => [
        'library' => [
          'db_project_view/project_view_resources'
        ],
      ],
    ];
  }

  public function getProjectFundingDetailsContent($project_id) {
    // An inactive sub-project is for ICRP Managers only; they also see its status (NCIATWP-11798)
    $status = ProjectStatusAccess::fundingStatus(self::get_connection(), $project_id);
    $is_manager = ProjectStatusAccess::isManager();
    if ($status && !$status['is_visible'] && !$is_manager) {
      return ProjectStatusAccess::inactivePage('Project Funding Details');
    }
    $results = self::get_funding($project_id);
    $show_orcid = count(array_filter(array_map(function($collaborator) {
      return $collaborator['pi_orcid'];
    }, $results['collaborators']))) > 0;
    \Drupal::service('page_cache_kill_switch')->trigger();
    return [
      '#theme' => 'db_funding_view',
      '#page_title' => 'Project Funding Details',
      '#funding_details' => $results['project_funding_details'],
      '#collaborators' => $results['collaborators'],
      '#cancer_types' => $results['cancer_types'],
      '#cso_research_areas' => $results['cso_research_areas'],
      '#project_id' => $project_id,
      '#show_orcid' => $show_orcid,
      '#funding_status' => $is_manager ? $status : NULL,
      '#attached' => [
        'library' => [
          'db_project_view/funding_view_resources'
        ],
      ],
      '#cache' => [
        'max-age' => 0,
      ],
    ];
  }

  public function getProjectFundingDetailsReviewContent($project_id) {
    $results = self::get_funding($project_id, 'icrp_load_database');
    $show_orcid = count(array_filter(array_map(function($collaborator) {
      return $collaborator['pi_orcid'];
    }, $results['collaborators']))) > 0;
    \Drupal::service('page_cache_kill_switch')->trigger();
    return [
      '#theme' => 'db_funding_view',
      '#page_title' => 'Data Review - Project Funding Details',
      '#funding_details' => $results['project_funding_details'],
      '#collaborators' => $results['collaborators'],
      '#cancer_types' => $results['cancer_types'],
      '#cso_research_areas' => $results['cso_research_areas'],
      '#project_id' => $project_id,
      '#show_orcid' => $show_orcid,
      '#attached' => [
        'library' => [
          'db_project_view/funding_view_resources'
        ],
      ],
      '#cache' => [
        'max-age' => 0,
      ],
    ];

  }




}
