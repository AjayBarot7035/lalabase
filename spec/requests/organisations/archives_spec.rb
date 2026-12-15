# frozen_string_literal: true

require 'rails_helper'

# The archive of the projects: the tab "Archiviert" of the projects page, the one place that
# leads back out of it. Without it archiving is a one-way door: the sidebar and every other tab
# leave archived projects out, so nobody would find the project to restore.
#
# It was a page of the management area until 2026-12-15 (Organisations::ArchivesController);
# its address leads to the tab.
#
# What this file pins, and why each one is load-bearing:
#   - the gate is ACCOUNT ADMIN, the same one ProjectPolicy#unarchive? demands. A weaker
#     gate would list archived projects to people ProjectPolicy#show? hides them from.
#     Everybody else has no such tab, and its address shows them the plain list.
#   - the empty state, because a blank section is the failure mode nobody reports.
#   - a nil `archived_by`, because it is a NORMAL state (optional association, and
#     unarchive! clears it), not an exotic one.
#   - tenant isolation.
RSpec.describe 'The archived tab of the projects page', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:member_role) { create(:role, organisation: organisation, title: 'Standard User', is_default: true) }

  let(:admin) { create(:user) }
  let(:member) { create(:user) }

  let!(:admin_membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: admin, organisation: organisation, role: admin_role, active: true)
    end
  end

  let!(:archived_project) do
    ActsAsTenant.with_tenant(organisation) do
      project = create(:project, organisation: organisation, name: 'Projekt Archiviert')
      project.archive!(admin)
      project
    end
  end

  let!(:active_project) do
    ActsAsTenant.with_tenant(organisation) do
      create(:project, organisation: organisation, name: 'Projekt Aktiv')
    end
  end

  before { ActsAsTenant.current_tenant = organisation }

  def archived_tab_path(**params)
    organisation_projects_path(organisation, show: 'archived', **params)
  end

  def page_at(path)
    get path
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  # The names of the table alone: the sidebar and the search of the head name projects as well.
  def listed(doc)
    doc.css('tr[data-archived-project-row] td[data-column="name"] a').map { |link| link.text.strip }
  end

  describe 'for an account admin' do
    before { sign_in admin }

    it 'is the last tab, with its count, and lists the archived project alone' do
      doc = page_at(archived_tab_path)

      tabs = doc.css('[data-projects-tab]')
      expect(tabs.pluck('data-projects-tab')).to eq(%w[all pinned open archived])
      expect(tabs.last['aria-selected']).to eq('true')
      expect(tabs.last.at_css('.people-pill__count').text).to eq('1')
      expect(listed(doc)).to eq(['Projekt Archiviert'])
      expect(doc.at_css('[data-projects-table]')).to be_nil
      expect(doc.at_css(%(a[href="#{unarchive_organisation_project_path(organisation, archived_project)}"]))).to be_present
      expect(response.body).not_to include(unarchive_organisation_project_path(organisation, active_project))
    end

    # The other side of the tab: "Alle" holds the active projects, and the archived one is
    # counted on its own tab alone.
    it 'keeps the archived project off "Alle"' do
      doc = page_at(organisation_projects_path(organisation))

      expect(doc.css('tr[data-project-row] td[data-column="name"] a').map { |link| link.text.strip }).to eq(['Projekt Aktiv'])
      expect(listed(doc)).to be_empty
      expect(doc.at_css('[data-projects-tab="all"] .people-pill__count').text).to eq('1')
      expect(doc.at_css('[data-projects-tab="archived"] .people-pill__count').text).to eq('1')
    end

    # Without any project, "Alle" says there is none yet; the archived tab still speaks of the
    # archive, not of the organisation.
    it 'says that nothing is archived where the organisation has no project at all' do
      empty = create(:organisation)
      ActsAsTenant.with_tenant(empty) do
        create(:membership, user: admin, organisation: empty, role: create(:admin_role, organisation: empty), active: true)
      end

      expect(page_at(organisation_projects_path(empty)).at_css('[data-projects-empty="no-projects"]')).to be_present
      doc = page_at(organisation_projects_path(empty, show: 'archived'))
      expect(doc.at_css('[data-projects-tab="archived"]')['aria-selected']).to eq('true')
      expect(doc.at_css('[data-projects-empty="archived"]')).to be_present
      expect(doc.at_css('[data-projects-empty="no-projects"]')).to be_nil
    end

    it 'links the row to the project settings, where deletion lives, and offers no pin' do
      row = page_at(archived_tab_path).at_css("tr[data-archived-project-row='#{archived_project.id}']")

      expect(row.at_css('td[data-column="name"] a')['href']).to eq(edit_organisation_project_path(organisation, archived_project))
      expect(row.at_css('[data-project-pin]')).to be_nil
    end

    it 'says when the project was archived, by the date alone, and by whom' do
      archived_project.update!(archived_at: Time.zone.local(2026, 3, 4, 15, 30))
      admin.update!(preferences: admin.preferences.merge('date_display' => { 'global_format' => 'international' }))

      row = page_at(archived_tab_path).at_css("tr[data-archived-project-row='#{archived_project.id}']")

      date = row.at_css('td[data-column="archived_at"]')
      expect(date.text.strip).to eq('2026-03-04')
      expect(date['title']).to include('15:30')
      expect(row.at_css('td[data-column="archived_by"]').text).to include(admin.first_name)
    end

    # The whole point of the tab, walked end to end: find it again, bring it back,
    # and the row is gone. Anything less proves the list renders, not that it works.
    it 'restores from here and drops the row afterwards' do
      patch unarchive_organisation_project_path(organisation, archived_project)
      expect(archived_project.reload.archived?).to be false

      doc = page_at(archived_tab_path)
      expect(listed(doc)).to be_empty
      expect(doc.at_css('[data-projects-empty="archived"]').text)
        .to include(I18n.t('views.organisations.projects.index.empty_tab.archived', locale: :de))
    end

    # archived_by is optional and unarchive! clears it, so nil is a normal state, not a
    # corrupt one. The name seam renders the unknown-user label for it; a raw
    # display_name call here would raise on exactly this row.
    it 'renders the unknown-user label where the archiving user is gone' do
      archived_project.update!(archived_by: nil)

      doc = page_at(archived_tab_path)

      expect(listed(doc)).to eq(['Projekt Archiviert'])
      expect(doc.at_css('td[data-column="archived_by"]').text).to include(I18n.t('views.helpers.application.unknown_user'))
    end

    it 'lists the most recently archived project first, whatever the order of the other tabs' do
      ActsAsTenant.with_tenant(organisation) do
        create(:project, organisation: organisation, name: 'Altes Projekt').tap do |project|
          project.archive!(admin)
          project.update!(archived_at: 3.days.ago)
        end
      end

      expect(listed(page_at(archived_tab_path(sort: 'name')))).to eq(['Projekt Archiviert', 'Altes Projekt'])
    end

    it 'never shows an archived project of another organisation' do
      other_org = create(:organisation)
      ActsAsTenant.with_tenant(other_org) do
        create(:membership, user: admin, organisation: other_org, role: create(:admin_role, organisation: other_org), active: true)
        create(:project, organisation: other_org, name: 'Fremdes Projekt').archive!(admin)
      end

      # Both halves on purpose: a bare absence check would also pass on a page that
      # renders nothing at all.
      expect(listed(page_at(archived_tab_path))).to eq(['Projekt Archiviert'])
      expect(response.body).not_to include('Fremdes Projekt')
    end

    it 'is searched like the other tabs, and the count follows' do
      ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Werft').archive!(admin) }

      doc = page_at(archived_tab_path(q: 'werf'))

      expect(listed(doc)).to eq(['Werft'])
      expect(doc.at_css('[data-projects-tab="archived"] .people-pill__count').text).to eq('1')
      expect(doc.at_css('[data-projects-tab="all"]')['href']).to eq(organisation_projects_path(organisation, q: 'werf'))
    end

    # A search for a project that was archived is the way somebody misses it.
    it 'is where a search points that finds nothing among the active projects' do
      doc = page_at(organisation_projects_path(organisation, q: 'archiviert'))

      hint = doc.at_css('[data-projects-empty="no-hits-in-tab"] a')
      expect(hint['href']).to eq(archived_tab_path(q: 'archiviert'))
      expect(hint.text).to eq('Den Treffer unter „Archiviert“ zeigen')
    end

    it 'points back to "Alle" where the search matches only an active project' do
      doc = page_at(archived_tab_path(q: 'aktiv'))

      expect(doc.at_css('[data-projects-empty="no-hits-in-tab"] a')['href']).to eq(organisation_projects_path(organisation, q: 'aktiv'))
    end

    it 'stands in the app, not in the management area' do
      doc = page_at(archived_tab_path)

      expect(doc.at_css('#sidebar [data-management-nav]')).to be_nil
      expect(doc.at_css(%(#sidebar a[href="#{organisation_projects_path(organisation)}"]))['class']).to include('sidebar-row--active')
    end

    it 'answers the old address of the archive' do
      get "/org/#{organisation.id}/archives"
      expect(response).to redirect_to(archived_tab_path)
    end
  end

  # ProjectPolicy#archive? passes a project lead as well: somebody who may archive a project
  # still has no archive to read.
  describe 'for a member without account-admin rights' do
    before do
      ActsAsTenant.with_tenant(organisation) do
        create(:membership, user: member, organisation: organisation, role: member_role, active: true)
        create(:permission, role: member_role, category: 'projects', action: 'change_project_properties')
        [active_project, archived_project].each do |project|
          create(:project_permission, user: member, project: project, tickets_access: 'read_write')
        end
      end
      sign_in member
    end

    it 'does not exist: its address shows the plain list, without the tab and without a name' do
      doc = page_at(archived_tab_path)

      expect(doc.css('[data-projects-tab]').pluck('data-projects-tab')).to eq(%w[all pinned open])
      expect(doc.at_css('[data-projects-tab="all"]')['aria-selected']).to eq('true')
      expect(doc.css('tr[data-project-row] td[data-column="name"] a').map { |link| link.text.strip }).to eq(['Projekt Aktiv'])
      expect(response.body).not_to include('Projekt Archiviert')
    end

    it 'is no place a search points to' do
      doc = page_at(organisation_projects_path(organisation, q: 'archiviert'))

      expect(doc.at_css('[data-projects-empty="no-hits"]')).to be_present
      expect(doc.at_css('[data-projects-empty="no-hits-in-tab"]')).to be_nil
    end

    it 'does not come with the answer to a pin that names it' do
      patch organisation_sidebar_pins_path(organisation_id: organisation.id),
            params: { project_id: active_project.id, list: ProjectsListing::PIN_SOURCE, show: 'archived' },
            headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(ProjectsListing::TABS_ID)
      expect(response.body).not_to include('data-projects-tab="archived"')
      expect(response.body).not_to include('Projekt Archiviert')
    end
  end
end
