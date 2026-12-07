import React, { Component } from 'react';
import DataTable from './DataTable';
import './ProjectViewComponent.css';

class ProjectViewComponent extends Component {

  /**
   * @typedef apiResults
   * @type {Object}
   * @property {Object[]} project_details Project details
   * @property {Object[]} project_funding_details Project funding details
   * @property {Object[]} cancer_types Project cancer types
   * @property {Object[]} cso_research_areas Project CSO research areas
   */

  /** @type {apiResults} */
  apiResults = {
    project_details: [
      {
        project_title: null,
        project_start_date: null,
        project_end_date: null,
        technical_abstract: null,
        public_abstract: null,
        funding_mechanism: null,
      }
    ],
    project_funding_details: [
      {
        project_funding_id: null,
        project_title: null,
        pi_last_name: null,
        pi_first_name: null,
        institution: null,
        city: null,
        state: null,
        country: null,
        award_type: null,
        alt_award_code: null,
        funding_organization: null,
        budget_start_date: null,
        budget_end_date: null,
      }
    ],
    cancer_types: [
      {
        cancer_type: null,
        cancer_type_url: null,
      }
    ],
    cso_research_areas: [
      {
        cso_code: null,
        cso_category: null,
        cso_name: null,
        cso_short_name: null
      }
    ]
  }

  constructor(props) {
    super(props);
    this.state = {
      results: null,
      loading: true,
      error: false,
      inactive: false,
      // ICRP Manager tools (NCIATWP-11797)
      pending: {},
      showInactive: false,   // "Show inactive sub-projects" starts unticked (Luba, 2026-12-04)
      saving: false,
      saveMessage: null,
      saveError: null,
    }
    this.updateResults(props.project);
  }

  async updateResults(project) {
    try {
      let endpoint = `${this.props.source}/project/get/${project}`;
      // send the session cookie: the server decides by role what this page may show (NCIATWP-11799)
      let response = await fetch(endpoint, { credentials: 'same-origin' });

      /** @type {apiResults} */
      let results = await response.json();

      // non-managers get only this flag for a project the public doesn't see
      if (results.project_inactive) {
        this.setState({
          loading: false,
          inactive: true,
          results: results,
        });
        return;
      }

      this.setState({
        loading: false,
        results: results,
      });
    }
    catch (exception) {
      console.error(exception);
      this.setState({
        loading: false,
        error: true,
      })
    }
  }

  /**
   * The Award Funding table. For an ICRP Manager viewing an active project (NCIATWP-11797) it also has an Active
   * column: a read-only row for the base project's own status, and a checkbox per sub-project.
   */
  buildTable(results) {
    let table = {
      columns: [
        {
          label: 'Title',
          value: 'project_title',
          link: 'project_funding_url',
          tooltip: 'Title of Award',
          external: false,
        },
        {
          label: 'Category',
          value: 'project_category',
          tooltip: 'A project may be a Parent Project, Supplement, or Sub-Project',
        },
        {
          label: 'Funding Org.',
          value: 'funding_organization',
          tooltip: 'Funding Organization of Award (abbreviated name shown)',
        },
        {
          label: 'Alt Award Code',
          value: 'alt_award_code',
          tooltip: 'Full award code/grant number',
        },
        {
          label: 'Award Funding Period',
          value: 'award_funding_period',
          tooltip: 'The award has been funded through these dates. Some projects receive funding for multiple years and some projects receive funding one year at a time.',
        },
        {
          label: 'PI',
          value: 'pi_name',
          tooltip: 'Principal Investigator',
          link: 'pi_orcid_url',
          external: true,
          imageSrc: 'https://orcid.org/sites/default/files/images/orcid_16x16.png',
          imageFlag: 'link',
        },
        {
          label: 'Collabos.',
          value: 'collaborator_count',
          tooltip: 'Collaborators Count',
          link: 'collaborator_url',
          external: true,
        },
        {
          label: 'Institution',
          value: 'institution',
          tooltip: 'PI Institution',
        },
        {
          label: 'Region',
          value: 'region',
          tooltip: 'Region of Principal Investigator',
        },
        {
          label: 'Location',
          value: 'location',
          tooltip: 'City and Country of Principal Investigator',
        },
      ],

      data: results.project_funding_details.map(row => ({
        project_title: row.project_title,
        project_funding_url: `${this.props.source}/project/funding-details/${row.project_funding_id}`,
        project_category: row.award_type,
        funding_organization: row.funding_organization,
        alt_award_code: row.alt_award_code,
        award_funding_period: row.budget_start_date || row.budget_end_date
          ? `${row.budget_start_date || 'N/A'} to ${row.budget_end_date || 'N/A'}`
          : 'N/A',
        pi_name: [row.pi_last_name, row.pi_first_name].filter(e => e && e.length).join(', '),
        pi_orcid_url: row.pi_orcid ? `http://orcid.org/${row.pi_orcid}` : null,
        collaborator_count: row.collaborator_count,
        collaborator_url: row.collaborator_count ? `/map/people/${row.project_funding_id}` : null,
        institution: row.institution,
        region: row.region,
        location: [row.city, row.state, row.country].filter(e => e && e.length).join(', '),
        // ICRP Managers only (NCIATWP-11797): the sub-project's status, who changed it and when
        project_funding_id: row.project_funding_id,
        is_active: row.is_active,
        status_updated_by: row.status_updated_by,
        status_updated_date: row.status_updated_date,
      }))
    }

    let status = results.is_manager ? results.project_status : null;
    if (status && status.is_active) {
      let rows = table.data;
      if (!this.state.showInactive) {
        rows = rows.filter(row => row.is_active);
      }
      let baseRow = {
        is_base_row: true,
        project_title: `Base project ${(results.project_details[0] || {}).award_code || ''}`,
        project_category: 'Base project',
        is_active: status.is_active,
      };
      table.columns = [{
        label: 'Active',
        value: 'is_active',
        tooltip: 'Uncheck to hide a sub-project from the public, then click Update. The base project row is read-only.',
        render: row => this.renderStatusCell(row),
      }].concat(table.columns);
      table.data = [baseRow].concat(rows);
    }
    return table;
  }

  renderStatusCell(row) {
    if (row.is_base_row) {
      return <input type="checkbox" className="base-project-status" checked={ !!row.is_active } disabled
        title="The base project's status. Change it from the Search page." />;
    }
    let id = row.project_funding_id;
    return <input type="checkbox" className="funding-status" data-funding-id={ id }
      checked={ this.isChecked(row) }
      disabled={ this.state.saving }
      onChange={ e => this.toggleFunding(id, e.target.checked) }
      title={ row.status_updated_date
        ? `Last changed ${row.status_updated_date} by ${row.status_updated_by || 'unknown'}`
        : 'Status never changed' } />;
  }

  isChecked(row) {
    let id = row.project_funding_id;
    return this.state.pending.hasOwnProperty(id) ? this.state.pending[id] : !!row.is_active;
  }

  toggleFunding(id, checked) {
    let pending = Object.assign({}, this.state.pending);
    let saved = this.state.results.project_funding_details.filter(row => row.project_funding_id === id)[0];
    if (saved && !!saved.is_active === checked) {
      delete pending[id];
    } else {
      pending[id] = checked;
    }
    this.setState({ pending: pending, saveMessage: null, saveError: null });
  }

  /**
   * Saves the changed sub-project statuses (NCIATWP-11797). The server records who and when, and allows ICRP
   * Managers only. If no sub-project would stay active, the whole base project is inactivated too, after the
   * Manager confirms (Luba, 2026-12-03); it then comes back only through Re-activate on the Search page.
   */
  async saveStatuses() {
    let pending = this.state.pending;
    let ids = Object.keys(pending).map(id => parseInt(id, 10));
    if (!ids.length || this.state.saving) {
      return;
    }
    let activeAfter = this.state.results.project_funding_details
      .filter(row => pending.hasOwnProperty(row.project_funding_id) ? pending[row.project_funding_id] : !!row.is_active)
      .length;
    let inactivateProject = activeAfter === 0;
    if (inactivateProject && !window.confirm('By inactivating all award funding, you also inactivate the Project, so '
        + 'it will not display in the search results. click OK to Continue or Cancel to exit the change.')) {
      return;   // nothing saved; the checkboxes stay as the Manager left them
    }

    this.setState({ saving: true, saveMessage: null, saveError: null });
    let remaining = Object.assign({}, pending);
    let changed = 0;
    let saveMessage = null, saveError = null;
    try {
      let tokenResponse = await fetch('/session/token', { credentials: 'same-origin' });
      let token = await tokenResponse.text();
      for (let active of [true, false]) {
        let group = ids.filter(id => pending[id] === active);
        if (!group.length) {
          continue;
        }
        let response = await fetch('/api/database/project_funding_status', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token },
          body: JSON.stringify({ project_funding_ids: group, active: active }),
        });
        if (!response.ok) {
          throw new Error(`Status change failed (${response.status})`);
        }
        let result = await response.json();
        changed += result.sub_projects_updated || 0;
        group.forEach(id => { delete remaining[id]; });   // saved: no longer pending
      }
      saveMessage = `Saved: ${changed} sub-project status change${changed === 1 ? '' : 's'}.`;

      if (inactivateProject) {
        // no active sub-project is left: inactivate the base project too (records who and when; NCIATWP-11922)
        let response = await fetch('/api/database/project_status', {
          method: 'POST',
          credentials: 'same-origin',
          headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token },
          body: JSON.stringify({ project_ids: [parseInt(this.props.project, 10)], active: false }),
        });
        if (!response.ok) {
          throw new Error(`Project status change failed (${response.status})`);
        }
        saveMessage = 'All award funding is inactive, so the project was inactivated too. It no longer displays in '
          + 'the search results; re-activate it from an Inactive search on the Search page.';
      }
    }
    catch (exception) {
      console.error(exception);
      saveError = 'Some statuses could not be saved; the table shows what is saved now. Please try again.';
    }
    // reload what the server has, then show it with only the unsaved changes still pending
    await this.updateResults(this.props.project);
    this.setState({ saving: false, pending: remaining, saveMessage: saveMessage, saveError: saveError });
  }

  componentDidUpdate() {
    // this.appendGoogleTranslateScript();
  }

  appendGoogleTranslateScript() {
    window.googleTranslateElementInit =
    window.googleTranslateElementInit || function() {
      new window.google.translate.TranslateElement({
        pageLanguage: 'undefined',
        layout: window.google.translate.TranslateElement.InlineLayout.HORIZONTAL,
        autoDisplay: false,
        multilanguagePage: true
      }, 'google_translate_element');
    }

    let node = document.getElementById('google-translate-script');
    if (node)
      document.body.removeChild(node);

    let script = document.createElement('script');
    script.src = 'https://translate.google.com/translate_a/element.js?cb=googleTranslateElementInit';
    script.async = true;
    script.id = 'google-translate-script'
    document.body.appendChild(script);
  }

  render() {
    if (!this.state.loading && this.state.inactive) {
      return <div>
        <div className="relative">
          <h1 className="h1">{ this.props.title }</h1>
        </div>
        <p className="project-inactive-message margin-top">This project is no longer active.</p>
      </div>
    }

    if (!this.state.loading && this.state.results) {
      let project_details = this.state.results.project_details[0] || {};
      let cancer_types = this.state.results.cancer_types;
      let cso_research_areas = this.state.results.cso_research_areas;
      let table = this.buildTable(this.state.results);
      // ICRP Managers only: the base/parent project's status, who changed it and when (NCIATWP-11799)
      let status = this.state.results.is_manager ? this.state.results.project_status : null;

      return <div>

        <div className="relative">
          <h1 className="h1">{ this.props.title }</h1>
          {/* <div className="pull-right" id="google_translate_element" /> */}
        </div>

        <div className="margin-top">
          The project details page contains information on the Parent Project, as well as any related Supplements or Sub-Projects, for each year the project has been funded. Multiple records may be showing in the table below, and these can occur if the project is funded annually, and if the project has related subprojects or supplements (there will be a record for each year the project, sub-project or supplement is funded). Sub-projects or Supplements may have different Titles or PIs than the Parent Project, and are linked by a shared Award Code with the Parent Project. Users can “drill-through” to the project details page for each record in the table.
        </div>

        <hr />

        <dl className="dl-horizontal margin-bottom margin-top">

          {
            status && [
              <dt key="status-label">Status</dt>,
              <dd key="status-value" id="project-status">
                <b>{ status.is_active ? 'Active' : 'Inactive' }</b>
                {
                  status.is_active && !status.is_visible
                  ? ' (hidden from the public: none of its sub-projects is active)'
                  : ''
                }
              </dd>,
              <dt key="changed-label">Status Changed</dt>,
              <dd key="changed-value" id="project-status-changed">
                {
                  status.updated_date
                  ? `${status.updated_date} by ${status.updated_by || 'unknown'}`
                  : 'Never changed'
                }
              </dd>
            ]
          }

          <dt>Title</dt>
          <dd>{ project_details.project_title || 'N/A' }</dd>

          <dt>Award Code</dt>
          <dd>{ project_details.award_code || 'N/A' }</dd>

          <dt>Project Dates</dt>
          <dd>
          {
            (project_details.project_start_date || project_details.project_end_date)
            ? `${project_details.project_start_date || 'N/A'} to ${project_details.project_end_date || 'N/A'}`
            : 'N/A'
          }
          </dd>

          <dt>Childhood Cancer</dt>
          <dd>{{
            0: "No",
            1: "Yes",
            2: "Partially"
          }[parseInt(project_details.is_childhood)] || "N/A"}</dd>
        </dl>

        <hr />


        <h4 class="margin-top">Award Funding</h4>
        {
          // ICRP Manager tools for an active project (NCIATWP-11797)
          status && status.is_active &&
          <div className="funding-status-tools margin-bottom">
            <label style={{ fontWeight: 'normal', marginRight: 15 }}>
              <input type="checkbox" id="show-inactive-subprojects" style={{ marginRight: 5 }}
                checked={ this.state.showInactive }
                onChange={ e => this.setState({ showInactive: e.target.checked }) } />
              Show inactive sub-projects
            </label>
            <button type="button" className="btn btn-primary btn-sm funding-status-update"
              disabled={ !Object.keys(this.state.pending).length || this.state.saving }
              onClick={ () => this.saveStatuses() }>
              { this.state.saving ? 'Saving...' : 'Update' }
            </button>
            {
              this.state.saveMessage &&
              <div className="alert alert-success funding-status-message" style={{ marginTop: 10 }}>{ this.state.saveMessage }</div>
            }
            {
              this.state.saveError &&
              <div className="alert alert-danger funding-status-message" style={{ marginTop: 10 }}>{ this.state.saveError }</div>
            }
          </div>
        }
        {
          // after the last sub-project was unchecked the project is inactive: still tell the Manager what happened
          status && !status.is_active && this.state.saveMessage &&
          <div className="alert alert-success funding-status-message" style={{ marginBottom: 10 }}>{ this.state.saveMessage }</div>
        }
        <DataTable columns={ table.columns } data={ table.data }
          limit={ table.data.length && table.data[0].is_base_row ? 6 : 5 } />

        {
          project_details.technical_abstract &&
          <div className="margin-top">
            <h4 >Technical Abstract</h4>
            <div dangerouslySetInnerHTML={{ __html: project_details.technical_abstract }} />
            <hr />
          </div>
        }

        {
          project_details.public_abstract &&
          <div className="margin-top">
            <h4>Public Abstract</h4>
            <div dangerouslySetInnerHTML={{ __html: project_details.public_abstract }} />
            <hr />
          </div>
        }

        <h4 class="margin-top">Cancer Types</h4>
        <ul>
        {
          cancer_types.map((row, rowIndex) =>
            <li key={ rowIndex }>
            {
              row.cancer_type
            }
            </li>
          )
        }
        </ul>

        <hr />

        <h4>Common Scientific Outline (CSO) Research Areas</h4>
        <ul>
        {
          cso_research_areas.map((row, rowIndex) =>
            <li key={rowIndex}>
              <b>{ row.cso_code } { row.cso_category }</b> { row.cso_short_name }
            </li>
          )
        }
        </ul>
      </div>
    }

    return <div>Loading...</div>
  }
}

export default ProjectViewComponent;
