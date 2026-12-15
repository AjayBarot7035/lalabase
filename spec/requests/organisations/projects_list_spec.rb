# frozen_string_literal: true

require 'rails_helper'

# The projects page (Organisations::ProjectsController#index): the list of the projects of one
# organisation, with the figures of the overview's project table, a search, three tabs, sortable
# columns and a pin in every row. The fourth tab, the archive of an account admin:
# spec/requests/organisations/archives_spec.rb.
#
# What this spec holds is who sees which project: the page lists the reader's projects by the
# policy scope and no other, in the page, in the answer of a search and in the answer of a pin.
# What a figure counts is pinned where its list is read
# (spec/requests/organisations/overview_projects_table_spec.rb); the rules of the list state stand
# in spec/services/projects/listing_spec.rb.
RSpec.describe 'The projects page', :ci_guard, type: :request do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:admin) { create(:user) }
  let(:alpha) { new_project('Alpha') }
  let(:beta) { new_project('Beta') }
  let(:closed_to_reader) { new_project('Geheim') }
  let(:archived) { new_project('Abgelegt') }
  let(:foreign) { new_project('Fremd', in_organisation: other_organisation) }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause do
      [alpha, beta, closed_to_reader, archived].each { |project| status_field(project) }
      make_token_owner_a_member(reader, organisation, projects: [alpha, beta, archived])
      archived.update_columns(archived_at: 1.day.ago)
      create(:membership, user: admin, organisation: organisation, role: create(:admin_role, organisation: organisation),
                          active: true)
      # The reader works in a second organisation as well: its project is theirs to see there,
      # and never on this page.
      ActsAsTenant.with_tenant(other_organisation) do
        status_field(foreign)
        make_token_owner_a_member(reader, other_organisation, projects: [foreign])
      end
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def new_project(name, in_organisation: organisation)
    ActsAsTenant.with_tenant(in_organisation) { create(:project, organisation: in_organisation, name: name) }
  end

  def status_field(project)
    allowed_values = [['Open', ['is_new']], ['Done', ['is_completed']]].map do |value, functions|
      { 'value' => value, 'labels' => { 'de' => value }, 'system_functions' => functions }
    end
    create(:ticket_attribute_definition, project: project, name: 'status', field_type: 'select', system: true,
                                         options: { 'allowed_values' => allowed_values })
  end

  def ticket(project, status, due_date: nil, updated_at: nil)
    Prosopite.pause do
      attributes = { 'status' => status, 'due_date' => due_date&.iso8601 }.compact
      create(:ticket, project: project, organisation: organisation, custom_attributes: attributes).tap do |created|
        created.update_columns(updated_at: updated_at) if updated_at
      end
    end
  end

  def pin(user, project)
    user.sidebar_pins.pin_project!(organisation, project.id)
  end

  # The page as a document. Every negative claim below stands on a page that answered 200.
  def page_for(user, params = {}, headers: {})
    sign_in user
    get organisation_projects_path(organisation, params), headers: headers
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def listed(doc)
    doc.css('tr[data-project-row] td[data-column="name"] a').map { |link| link.text.strip }
  end

  def row(doc, project)
    doc.at_css("tr[data-project-row='#{project.id}']") || raise("no row for #{project.name}")
  end

  def tab_counts(doc)
    doc.css('[data-projects-tab]').to_h { |tab| [tab['data-projects-tab'], tab.at_css('.people-pill__count').text.to_i] }
  end

  describe 'who sees which project' do
    it 'lists the projects the reader works in, and no other' do
      doc = page_for(reader)

      expect(listed(doc)).to eq(%w[Alpha Beta])
      expect(doc.at_css('[data-projects-table]')).to be_present
      expect(response.body).not_to include('Geheim')
      expect(response.body).not_to include('Abgelegt')
      expect(response.body).not_to include('Fremd')
    end

    # The search of the head offers an account admin the archived projects as well, on every
    # page: what this page lists is asked of its own content.
    it 'lists every active project for an account admin, and no archived one' do
      doc = page_for(admin)

      expect(listed(doc)).to contain_exactly('Alpha', 'Beta', 'Geheim')
      expect(doc.at_css('main').text).to include('Geheim')
      expect(doc.at_css('main').text).not_to include('Abgelegt')
      expect(response.body).not_to include('Fremd')
    end

    it 'finds no project the reader may not see through the search' do
      doc = page_for(reader, { q: 'Geheim' })

      expect(listed(doc)).to be_empty
      expect(doc.at_css('[data-projects-empty="no-hits"]')).to be_present
      expect(tab_counts(doc)).to eq('all' => 0, 'pinned' => 0, 'open' => 0)
    end

    it 'does not show a pin the reader holds on a project that was closed to them since' do
      pin(reader, closed_to_reader)

      doc = page_for(reader, { show: 'pinned' })

      expect(listed(doc)).to be_empty
      expect(tab_counts(doc)['pinned']).to eq(0)
    end

    it 'answers a member without any project with the empty list, never a refusal' do
      loner = create(:user)
      Prosopite.pause { make_token_owner_a_member(loner, organisation) }

      doc = page_for(loner)

      expect(doc.at_css('[data-projects-empty="no-projects"]')).to be_present
      expect(doc.at_css('[data-projects-table]')).to be_nil
      expect(response.body).not_to include('Alpha')
    end

    it 'sends somebody who is not signed in to the sign-in' do
      get organisation_projects_path(organisation)

      expect(response).to redirect_to(new_user_session_path)
    end
  end

  describe 'a row' do
    it 'names the project with a link to it, and its open and overdue tickets' do
      Prosopite.pause do
        ticket(alpha, 'Open', due_date: Date.current - 1)
        ticket(alpha, 'Open')
        ticket(alpha, 'Done')
      end

      doc = page_for(reader)
      alpha_row = row(doc, alpha)

      expect(alpha_row.at_css('td[data-column="name"] a')['href']).to eq(organisation_project_path(organisation, alpha))
      expect(alpha_row.at_css('td[data-column="open"] a').text.strip).to eq('2')
      expect(alpha_row.at_css('td[data-column="overdue"] a').text.strip).to eq('1')
      expect(row(doc, beta).at_css('td[data-column="open"] a')).to be_nil
    end

    it 'marks a project with unread inbox rows, and no other' do
      Prosopite.pause { unread_ticket_rows(recipient: reader, project: alpha, count: 2) }

      doc = page_for(reader)

      marker = row(doc, alpha).at_css('[data-unread-marker="dot"]')
      expect(marker['aria-label']).to eq(I18n.t('views.organisations.projects.index.unread', count: 2, locale: :de))
      expect(row(doc, beta).at_css('[data-unread-marker]')).to be_nil
    end

    it 'says whether the project is pinned, and what a click on the pin does' do
      pin(reader, beta)

      doc = page_for(reader)

      pinned = row(doc, beta).at_css('[data-project-pin]')
      loose = row(doc, alpha).at_css('[data-project-pin]')
      expect([pinned['data-project-pin'], pinned['aria-pressed'], pinned['aria-label']])
        .to eq(['pinned', 'true', I18n.t('navigation.unpin_project', locale: :de)])
      expect([loose['data-project-pin'], loose['aria-pressed'], loose['aria-label']])
        .to eq(['unpinned', 'false', I18n.t('navigation.pin_project', locale: :de)])
    end

    # The eye looks for the project first: the pin beside its name, not across the whole row.
    it 'has the pin in front of the name, in the head and in every row' do
      doc = page_for(reader)

      expect(row(doc, alpha).css('td').first(2).pluck('data-column')).to eq(%w[pin name])
      heads = doc.css('[data-projects-table] thead th')
      expect(heads.first.text.strip).to eq(I18n.t('views.organisations.projects.index.pin_column', locale: :de))
      expect(heads[1].at_css('[data-projects-sort]')['data-projects-sort']).to eq('name')
    end

    # The type of "Alle Meetings": the font of the page, digits of one width. Mono is the heads'.
    it 'writes the figures and the date in the font of the page' do
      ticket(alpha, 'Open', due_date: Date.current - 1)

      row = row(page_for(admin), alpha)

      expect(row.css('[class~="font-mono"]')).to be_empty
      expect(row.css('td[data-column]').select { |cell| cell['class'].split.include?('tabular-nums') }.pluck('data-column'))
        .to eq(%w[open overdue unbilled last_activity])
    end

    # A phone keeps the pin, the name and the two counts; head and cells hide together.
    it 'hides the hours and the date on a narrow screen, and nothing else' do
      doc = page_for(admin)

      hidden_cells = row(doc, alpha).css('td').select { |cell| cell['class'].split.include?('hidden') }
      expect(hidden_cells.pluck('data-column')).to eq(%w[unbilled last_activity])
      expect(hidden_cells.map { |cell| cell['class'] }).to all(include('sm:table-cell'))
      hidden_heads = doc.css('[data-projects-table] thead th').select { |head| head['class'].split.include?('hidden') }
      expect(hidden_heads.map { |head| head.at_css('[data-projects-sort]')['data-projects-sort'] }).to eq(%w[unbilled activity])
    end

    describe 'the date of the last activity' do
      before { ticket(alpha, 'Open', updated_at: Time.utc(2026, 3, 4, 12)) }

      def last_activity(doc)
        row(doc, alpha).at_css('td[data-column="last_activity"]').text.strip
      end

      it 'is written as the language of the page writes a date' do
        expect(last_activity(page_for(reader))).to start_with('04.03.2026')

        reader.update!(language_preference: 'en')
        expect(last_activity(page_for(reader))).to start_with('2026-03-04')
      end

      it 'follows the date format the reader chose' do
        reader.update!(preferences: reader.preferences.merge('date_display' => { 'global_format' => 'international' }))

        expect(last_activity(page_for(reader))).to start_with('2026-03-04')
      end
    end
  end

  describe 'the hours not billed' do
    it 'have a column for a reader with time access' do
      expect(page_for(admin).at_css('[data-projects-sort="unbilled"]')).to be_present
    end

    it 'have none for a reader without it' do
      doc = page_for(reader)

      expect(doc.at_css('[data-projects-sort="name"]')).to be_present
      expect(doc.at_css('[data-projects-sort="unbilled"]')).to be_nil
      expect(doc.at_css('td[data-column="unbilled"]')).to be_nil
    end
  end

  describe 'the tabs, the search and the order' do
    before do
      pin(reader, beta)
      ticket(alpha, 'Open', updated_at: 2.days.ago)
    end

    it 'opens with the pinned projects first' do
      expect(listed(page_for(reader))).to eq(%w[Beta Alpha])
    end

    it 'sorts all rows by a column asked for, and marks its head' do
      doc = page_for(reader, { sort: 'name' })

      expect(listed(doc)).to eq(%w[Alpha Beta])
      expect(doc.css('[data-projects-sort][aria-current="true"]').pluck('data-projects-sort')).to eq(['name'])
    end

    it 'narrows to a tab and counts every tab' do
      doc = page_for(reader, { show: 'pinned' })

      expect(listed(doc)).to eq(%w[Beta])
      expect(tab_counts(doc)).to eq('all' => 2, 'pinned' => 1, 'open' => 1)
      expect(doc.at_css('[data-projects-tab="pinned"]')['aria-selected']).to eq('true')
      expect(listed(page_for(reader, { show: 'open' }))).to eq(%w[Alpha])
    end

    it 'narrows by the search and carries the term in the tabs and the column heads' do
      doc = page_for(reader, { q: 'bet' })

      expect(listed(doc)).to eq(%w[Beta])
      expect(doc.at_css('[data-projects-tab="pinned"]')['href']).to include('q=bet')
      expect(doc.at_css('[data-projects-sort="name"]')['href']).to include('q=bet')
    end

    it 'says so where a tab holds nothing' do
      reader.sidebar_pins.unpin_project!(organisation, beta.id)

      doc = page_for(reader, { show: 'pinned' })

      expect(doc.at_css('[data-projects-empty="pinned"]').text)
        .to include(I18n.t('views.organisations.projects.index.empty_tab.pinned', locale: :de))
    end

    # The search form keeps the tab, so a search from "Angepinnt" is the common way in. A term
    # that matches outside the tab is no "nothing matches": the page says where the hits are.
    it 'points to the hits under "Alle" where the search matches only outside the tab' do
      doc = page_for(reader, { show: 'pinned', q: 'alp' })

      expect(listed(doc)).to be_empty
      expect(doc.at_css('[data-projects-empty="no-hits"]')).to be_nil
      hint = doc.at_css('[data-projects-empty="no-hits-in-tab"]')
      expect(hint.text).to include(I18n.t('views.organisations.projects.index.no_hits_in_tab', query: 'alp', locale: :de))
      expect(hint.at_css('a')['href']).to eq(organisation_projects_path(organisation, q: 'alp'))
    end

    it 'says that nothing matches only where no project matches at all' do
      doc = page_for(reader, { show: 'pinned', q: 'zzz' })

      expect(doc.at_css('[data-projects-empty="no-hits"]').text)
        .to include(I18n.t('views.organisations.projects.index.no_hits_title', query: 'zzz', locale: :de))
      expect(doc.at_css('[data-projects-empty="no-hits-in-tab"]')).to be_nil
    end

    it 'takes a parameter that is no text for none' do
      doc = page_for(reader, { q: ['bet'], show: { tab: 'pinned' }, sort: ['name'] })

      expect(listed(doc)).to eq(%w[Beta Alpha])
    end

    it 'draws the tabs again with the answer to a search, and only then' do
      page_for(reader, { q: 'bet' }, headers: { 'Turbo-Frame' => ProjectsListing::LIST_FRAME_ID })
      expect(response.body).to include(%(<turbo-stream action="replace" target="#{ProjectsListing::TABS_ID}">))

      page_for(reader, { q: 'bet' })
      expect(response.body).not_to include('<turbo-stream')
    end
  end

  describe 'the tools of the head' do
    it 'offers a new project to an account admin, and nothing else' do
      links = page_for(admin).css('.people-head a')

      expect(links.pluck('href')).to eq([new_organisation_project_path(organisation)])
    end

    it 'offers nothing to a member who may not create a project' do
      doc = page_for(reader)

      expect(doc.at_css('.people-head')).to be_present
      expect(doc.css('.people-head a')).to be_empty
    end
  end

  describe 'the row "Projekte" of the sidebar' do
    def sidebar_row(doc)
      doc.at_css(%(aside#sidebar a[href="#{organisation_projects_path(organisation)}"]))
    end

    it 'leads here and is marked while the list is open' do
      row = sidebar_row(page_for(reader))

      expect(row.text.strip).to eq(I18n.t('navigation.projects', locale: :de))
      expect(row['class']).to include('sidebar-row--active')
    end

    it 'is not marked inside a project' do
      sign_in reader
      get organisation_project_path(organisation, alpha)
      expect(response).to have_http_status(:ok)

      row = sidebar_row(Nokogiri::HTML(response.body))
      expect(row).to be_present
      expect(row['class']).not_to include('sidebar-row--active')
    end

    it 'does not stand for somebody who reads no project and may create none' do
      loner = create(:user)
      Prosopite.pause { make_token_owner_a_member(loner, organisation) }

      doc = page_for(loner)

      expect(doc.at_css('aside#sidebar')).to be_present
      expect(sidebar_row(doc)).to be_nil
    end
  end

  describe 'a pin set from a row' do
    def pin_from_page(user, project, state = {}, turbo: true)
      sign_in user
      headers = turbo ? { 'Accept' => 'text/vnd.turbo-stream.html' } : {}
      patch organisation_sidebar_pins_path(organisation_id: organisation.id),
            params: { project_id: project.id, list: ProjectsListing::PIN_SOURCE }.merge(state), headers: headers
    end

    def stream_targets
      Nokogiri::HTML.fragment(response.body).css('turbo-stream').pluck('target')
    end

    def stream(target)
      Nokogiri::HTML.fragment(response.body).at_css(%(turbo-stream[target="#{target}"] template)).inner_html
    end

    it 'pins the project and draws the sidebar, the tabs and the list again' do
      pin_from_page(reader, alpha)

      expect(response).to have_http_status(:ok)
      expect(reader.reload.sidebar_pins.project_pinned?(organisation, alpha.id)).to be true
      expect(stream_targets).to eq(['sidebar-project-list', ProjectsListing::TABS_ID, ProjectsListing::LIST_FRAME_ID])
      list = Nokogiri::HTML.fragment(stream(ProjectsListing::LIST_FRAME_ID))
      expect(list.at_css("tr[data-project-row='#{alpha.id}'] [data-project-pin]")['data-project-pin']).to eq('pinned')
      expect(list.at_css("turbo-frame##{ProjectsListing::LIST_FRAME_ID}")['target']).to eq('_top')
    end

    it 'draws the list in the state the row stood in: on "Angepinnt" an unpinned row goes' do
      pin(reader, alpha)
      pin(reader, beta)

      pin_from_page(reader, alpha, { show: 'pinned', sort: 'name' })

      list = Nokogiri::HTML.fragment(stream(ProjectsListing::LIST_FRAME_ID))
      expect(list.css('tr[data-project-row] td[data-column="name"] a').map { |link| link.text.strip }).to eq(%w[Beta])
      tabs = Nokogiri::HTML.fragment(stream(ProjectsListing::TABS_ID))
      expect(tabs.at_css('[data-projects-tab="pinned"] .people-pill__count').text.to_i).to eq(1)
      expect(tabs.at_css('[data-projects-tab="open"]')['href']).to include('sort=name')
    end

    # The row can be stale: a pin set in the sidebar of the same page, or in another tab, does not
    # draw the list again. Its button names what it does ("anpinnen"), and the click has to do
    # that, never the opposite.
    it 'sends the state the row offers, and the endpoint sets that state instead of toggling' do
      doc = page_for(reader)
      form = row(doc, alpha).at_css('form')
      expect(form.at_css('input[name="pinned"]')['value']).to eq('1')

      # Alpha pinned first, so it stands behind beta: pinned again, it would move to the front.
      pin(reader, alpha)
      pin(reader, beta)
      pin_from_page(reader, alpha, { pinned: '1' })

      expect(reader.reload.sidebar_pins.pins_for(organisation)['projects']).to eq([beta.id.to_s, alpha.id.to_s])
      list = Nokogiri::HTML.fragment(stream(ProjectsListing::LIST_FRAME_ID))
      expect(list.at_css("tr[data-project-row='#{alpha.id}'] [data-project-pin]")['data-project-pin']).to eq('pinned')
      expect(list.at_css("tr[data-project-row='#{alpha.id}'] input[name='pinned']")['value']).to eq('0')

      reader.sidebar_pins.unpin_project!(organisation, alpha.id)
      pin_from_page(reader, alpha, { pinned: '0' })

      expect(reader.reload.sidebar_pins.project_pinned?(organisation, alpha.id)).to be false
    end

    it 'changes nothing for a value that names no state, where a toggle would guess' do
      pin(reader, alpha)

      # Five requests in a row: Prosopite would take the same lookups of each for one N+1.
      Prosopite.pause do
        ['true', '', 'x'].each { |value| pin_from_page(reader, alpha, { pinned: value }) }
        pin_from_page(reader, alpha, { pinned: ['0'] })
        pin_from_page(reader, beta, { pinned: { 'state' => '1' } })
      end

      expect(reader.reload.sidebar_pins.pins_for(organisation)['projects']).to eq([alpha.id.to_s])
    end

    it 'names in the answer no project the reader may not see' do
      pin_from_page(reader, alpha)

      expect(response.body).to include('Beta')
      expect(response.body).not_to include('Geheim')
      expect(response.body).not_to include('Abgelegt')
      expect(response.body).not_to include('Fremd')
    end

    it 'refuses the pin of a project the reader may not see, and pins nothing' do
      pin_from_page(reader, closed_to_reader)

      expect(response).to have_http_status(:not_found)
      expect(reader.reload.sidebar_pins.pins_for(organisation)['projects']).to be_empty
    end

    it 'draws only the sidebar for a pin set in the sidebar' do
      sign_in reader
      patch organisation_sidebar_pins_path(organisation_id: organisation.id),
            params: { project_id: alpha.id }, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(stream_targets).to eq(['sidebar-project-list'])
    end

    it 'leads back to the list in its state without Turbo' do
      pin_from_page(reader, alpha, { show: 'open', q: 'alp' }, turbo: false)

      expect(response).to redirect_to(organisation_projects_path(organisation, q: 'alp', show: 'open'))
    end
  end
end
