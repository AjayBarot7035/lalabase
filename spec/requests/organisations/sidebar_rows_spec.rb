# frozen_string_literal: true

require 'rails_helper'

# What: the rows of the sidebar inside an organisation, read from the rendered page in order.
#       On top the search field (one button that opens the search layer), then what comes to
#       the reader (overview, notifications, messages, the assistant), a hairline, then the
#       areas across the projects (the projects themselves, times, meetings, people).
# Why:  the order and the hairline depend on rights and switches; each mix below is drawn and
#       read as a list. A pin of the search stored before pinning left stays in the
#       preferences and changes nothing.
RSpec.describe 'The rows of the sidebar inside an organisation', type: :request do
  let(:organisation) do
    create(:organisation, assistant_enabled: true, ai_enabled: true,
                          ai_provider: 'openai', ai_access_token: 'sk-org-own-1234567890abcdef')
  end
  let(:user) { create(:user) }
  let!(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  after { ActsAsTenant.current_tenant = nil }

  def role_with(*grants, admin: false)
    ActsAsTenant.with_tenant(organisation) do
      role = if admin
               create(:admin_role, organisation: organisation)
             else
               create(:role, organisation: organisation, title: "Role #{SecureRandom.hex(3)}")
             end
      grants.each { |category, action| create(:permission, role: role, category: category, action: action, allowed: true) }
      role
    end
  end

  def sign_in_member(role)
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
    sign_in user
  end

  def every_row_member
    sign_in_member(role_with(%w[assistant use_assistant], admin: true))
  end

  def sidebar(locale: 'de', headers: {})
    get organisation_notifications_path(organisation, state_filters: %w[read unread], locale: locale), headers: headers
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def notifications_href
    organisation_notifications_path(organisation_id: organisation.id)
  end

  # The block of the app rows: the parent of the list that holds the notifications row,
  # which every member who has the block sees.
  def rows_block(doc)
    link = doc.at_css(%(#sidebar a.sidebar-row[href="#{notifications_href}"]))
    expect(link).to be_present
    link.ancestors('ul').first.parent
  end

  # The rows of the block in order, a hairline as "|". A row's label is the text of its
  # link or button without what is hidden from a screen reader (icons, shortcut labels)
  # and without a trailing count.
  def rows(doc)
    rows_block(doc).element_children.flat_map do |child|
      case child.name
      when 'hr' then ['|']
      when 'ul' then child.css('> li').map { |li| row_label(li) }
      else []
      end
    end
  end

  def row_label(item)
    control = item.at_css('a, button').dup
    control.css('[aria-hidden="true"]').each(&:remove)
    control.text.squish.sub(/\s*\d+\z/, '')
  end

  def words(key, locale = :de)
    I18n.t(key, locale: locale)
  end

  def field
    words('navigation.search_placeholder')
  end

  def overview = words('navigation.org_dashboard')
  def notifications = I18n.t('navigation.notifications_label', count: 0, locale: :de)
  def messages = words('navigation.conversations')
  def assistant = words('navigation.assistant')
  def projects = words('navigation.projects')
  def times = words('navigation.times')
  def meetings = words('navigation.all_meetings')
  def people = words('navigation.people')

  describe 'the search field' do
    %w[de en].each do |locale|
      it "is one button on top that opens the search layer, with the words and both shortcut labels (#{locale})" do
        every_row_member

        doc = sidebar(locale: locale)

        item = doc.at_css('#sidebar li#global-search-nav')
        expect(item).to be_present
        expect(rows_block(doc).at_css('li')).to eq(item)
        buttons = item.css('button')
        expect(buttons.size).to eq(1)
        button = buttons.first
        expect(button['type']).to eq('button')
        expect(button['data-action']).to eq('search-overlay#open')
        expect(button['aria-keyshortcuts']).to eq('Meta+K Control+K')
        expect(button['aria-haspopup']).to eq('dialog')
        expect(button['title']).to be_nil
        expect(button.at_css('.nav-search__label')&.text&.squish).to eq(I18n.t('navigation.search_placeholder', locale: locale))
        expect(button.css('kbd').map { |key| [key['data-keys-for'], key.text.squish, key['aria-hidden']] })
          .to contain_exactly(%w[apple ⌘K true], ['other', 'Ctrl K', 'true'])
        expect(item.css('form, input, select, textarea, a')).to be_empty
        expect(doc.at_css('#global-search-inline-bar')).to be_nil
      end
    end

    it 'has words of its own in English (a missing text falls back to German without a sound)' do
      expect(words('navigation.search_placeholder', :en)).not_to eq(words('navigation.search_placeholder', :de))
    end

    it 'is missing for a member who may not search, whose block still stands' do
      sign_in_member(role_with(%w[assistant use_assistant]))

      doc = sidebar

      expect(rows(doc)).to eq([notifications, messages, assistant])
      expect(doc.at_css('li#global-search-nav')).to be_nil
      expect(doc.at_css('[data-action="search-overlay#open"]')).to be_nil
    end
  end

  describe 'the order' do
    it 'reads field, overview, notifications, messages, assistant, hairline, projects, times, meetings, people' do
      every_row_member

      doc = sidebar

      expect(rows(doc)).to eq([field, overview, notifications, messages, assistant, '|', projects, times, meetings, people])
      hairlines = rows_block(doc).css('hr')
      expect(hairlines.size).to eq(1)
      expect(hairlines.first['class'].split).to contain_exactly('mx-3', 'my-2', 'border-cream-300')
    end

    it 'puts the hairline right after the messages when there is no assistant' do
      organisation.update!(assistant_enabled: false)
      every_row_member

      expect(rows(sidebar)).to eq([field, overview, notifications, messages, '|', projects, times, meetings, people])
    end

    it 'draws no hairline for a member with no row below it' do
      sign_in_member(role_with(%w[assistant use_assistant]))

      doc = sidebar

      expect(rows(doc)).to eq([notifications, messages, assistant])
      expect(rows_block(doc).css('hr')).to be_empty
    end

    it 'draws the hairline for a member with one row below it' do
      sign_in_member(role_with(%w[people view_people]))

      expect(rows(sidebar)).to eq([notifications, messages, '|', people])
    end

    # Each row below the hairline on its own: the second list stands only when one of them does,
    # so a condition left out of that test would take a member's only row away.
    it 'draws the hairline over the projects when they are the only row below it' do
      sign_in_member(role_with)
      ActsAsTenant.with_tenant(organisation) do
        create(:project_permission, user: user, project: project, tickets_access: 'read_only')
      end

      expect(rows(sidebar)).to eq([field, notifications, messages, '|', projects])
    end

    # The row stands for whoever gets the projects section below it: a member who reads no
    # project and may create one has the section for its "+", and so the row.
    it 'draws the projects row for a member who reads no project and may create one' do
      sign_in_member(role_with(%w[projects create_new_projects]))

      expect(rows(sidebar)).to eq([notifications, messages, '|', projects])
    end

    # Times without a project to read: a time permission alone opens no area of the project.
    it 'draws the hairline over the times when they are the only row below it' do
      sign_in_member(role_with)
      ActsAsTenant.with_tenant(organisation) do
        create(:time_session_permission, user: user, project: project, can_view_own: true)
      end

      expect(rows(sidebar)).to eq([field, overview, notifications, messages, '|', times])
    end

    # Meetings are read through a project, and whoever reads a project has the projects row:
    # the meetings are never alone below the hairline.
    it 'draws the meetings below the projects for a member who reads the meetings of a project' do
      sign_in_member(role_with)
      ActsAsTenant.with_tenant(organisation) do
        create(:project_permission, user: user, project: project, tickets_access: 'read_only', meetings_access: 'read_only')
      end

      expect(rows(sidebar)).to eq([field, notifications, messages, '|', projects, meetings])
    end
  end

  describe 'the hooks and targets of the rows' do
    it 'keeps every target, icon and hook in the new order' do
      other = create(:organisation)
      ActsAsTenant.with_tenant(other) do
        create(:membership, user: user, organisation: other, role: create(:admin_role, organisation: other), active: true)
      end
      every_row_member

      block = rows_block(sidebar)

      targets = block.css('a.sidebar-row').to_h { |link| [link['href'], link.at_css('i')['class'][/bi-[\w-]+/]] }
      expect(targets).to eq(
        organisation_root_path(organisation_id: organisation.id) => 'bi-speedometer2',
        notifications_href => 'bi-bell',
        organisation_conversations_path(organisation_id: organisation.id) => 'bi-chat',
        organisation_projects_path(organisation_id: organisation.id) => 'bi-grid',
        organisation_time_sessions_path(organisation_id: organisation.id) => 'bi-clock-history',
        organisation_meetings_path(organisation_id: organisation.id) => 'bi-chat-quote',
        organisation_people_path(organisation_id: organisation.id) => 'bi-people'
      )
      trigger = block.at_css('li > button#assistant-panel-trigger')
      expect(trigger['data-controller']).to eq('assistant-trigger')
      expect(trigger['data-action']).to eq('click->assistant-trigger#toggle')
      expect(trigger['title']).to eq("#{assistant} (⌘J)")
      expect(trigger['aria-expanded']).to eq('false')
      expect(trigger['class'].split).not_to include('sidebar-row--active')
      expect(trigger.at_css('i.bi-stars')).to be_present
      expect(block.at_css(%(a.sidebar-row[href="#{notifications_href}"] turbo-frame#nav_notifications_count))).to be_present
      expect(block.css('a.sidebar-row__across').map { |link| link['href'] })
        .to contain_exactly(all_inboxes_path, all_conversations_path, all_people_path)
      expect(block.css('a.sidebar-row__action').map { |link| link['href'] })
        .to eq([new_organisation_project_path(organisation_id: organisation.id)])
    end

    # The inbox and the conversations are two lists of one kind in two rows: the sidebar
    # says which of them is open.
    {
      'the inbox' => [:organisation_notifications_path, { state_filters: %w[read unread] }, :organisation_notifications_path],
      'the list of the conversations' => [:organisation_conversations_path, {}, :organisation_conversations_path],
      'the form of a new conversation' => [:new_organisation_conversation_path, {}, :organisation_conversations_path]
    }.each do |label, (page, parameters, marked)|
      it "marks the row of #{label}, and no other" do
        every_row_member

        get public_send(page, organisation, **parameters)

        expect(response).to have_http_status(:ok)
        expect(Nokogiri::HTML(response.body).css('#sidebar a.sidebar-row--active').pluck('href')).to eq([public_send(marked, organisation)])
      end
    end

    it 'draws the assistant row open while the panel is open' do
      every_row_member
      # A request header, as in assistant_panel_spec: the jar does not exist before the first request.
      open_panel = { 'Cookie' => "#{AssistantPanelState::COOKIE_NAME}=1:380" }

      trigger = rows_block(sidebar(headers: open_panel)).at_css('li > button#assistant-panel-trigger')

      expect(trigger['aria-expanded']).to eq('true')
      expect(trigger['class'].split).to include('sidebar-row--active')
      expect(trigger['title']).to eq("#{assistant} (⌘J)")
    end
  end

  # The row "Projekte" names the projects and carries the way to a new one (user, 2026-12-11).
  # Until then a label "PROJEKTE" with a + stood over the list below the rows, and the sidebar
  # said "Projekte" twice.
  describe 'the plus of the projects row and the line under the rows' do
    def projects_item(doc)
      link = rows_block(doc).at_css(%(a.sidebar-row[href="#{organisation_projects_path(organisation_id: organisation.id)}"]))
      expect(link).to be_present
      link.parent
    end

    def project_list(doc) = doc.at_css('#sidebar #sidebar-project-list')

    %w[de en].each do |locale|
      it "is a link of its own beside the row, named for what it creates (#{locale})" do
        every_row_member

        item = projects_item(sidebar(locale: locale))

        expect(item['class'].split).to include('sidebar-item--action')
        plus = item.css('> a.sidebar-row__action')
        expect(plus.size).to eq(1)
        expect(plus.first['href']).to eq(new_organisation_project_path(organisation_id: organisation.id))
        expect([plus.first['aria-label'], plus.first['title']]).to all(eq(I18n.t('navigation.new_project', locale: locale)))
        expect(plus.first.text.squish).to eq('')
        expect(plus.first.at_css('i.bi-plus-lg[aria-hidden="true"]')).to be_present
        # Beside the row's link, never inside it: a link inside a link is no valid markup.
        expect(item.css('> a.sidebar-row a')).to be_empty
      end
    end

    it 'is missing for a member who reads a project and may create none, whose row stands' do
      sign_in_member(role_with)
      ActsAsTenant.with_tenant(organisation) do
        create(:project_permission, user: user, project: project, tickets_access: 'read_only')
      end

      doc = sidebar
      item = projects_item(doc)

      expect(item['class'].to_s.split).not_to include('sidebar-item--action')
      expect(item.css('a').size).to eq(1)
      expect(doc.css(%(#sidebar a[href="#{new_organisation_project_path(organisation_id: organisation.id)}"]))).to be_empty
    end

    it 'sets the projects apart with a dashed line, without a label and without a plus of their own' do
      every_row_member

      list = project_list(sidebar)

      expect(list.at_css(%(li[data-project-id="#{project.id}"]))).to be_present
      lines = list.css('hr[data-sidebar-projects-divider]')
      expect(lines.size).to eq(1)
      expect(lines.first['class'].split).to include('border-dashed')
      expect(list.css('.section-label')).to be_empty
      expect(list.css(%(a[href="#{new_organisation_project_path(organisation_id: organisation.id)}"]))).to be_empty
      expect(list.text).not_to include(projects)
    end

    it 'draws no line for a member who reads no project and may create none' do
      sign_in_member(role_with(%w[assistant use_assistant]))

      list = project_list(sidebar)

      expect(list).to be_present
      expect(list.css('hr')).to be_empty
      expect(list.text.squish).to eq('')
    end
  end

  describe 'a pin of the search stored before pinning left' do
    let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

    before do
      every_row_member
      stored = { 'sidebar_pins' => { organisation.id.to_s => { 'global' => ['search'] } } }
      user.update!(preferences: user.preferences.merge(stored))
    end

    it 'draws the field and no form among the rows' do
      doc = sidebar

      expect(doc.at_css('#sidebar li#global-search-nav button.nav-search')).to be_present
      expect(doc.at_css('#global-search-inline-bar')).to be_nil
      expect(rows_block(doc).css('form')).to be_empty
      expect(doc.css('#sidebar input[name="power_search_query"]')).to be_empty
      expect(rows(doc).first).to eq(field)
    end

    it 'lets a project be pinned and unpinned, and leaves the stored value where it was' do
      patch organisation_sidebar_pins_path(organisation_id: organisation.id), params: { project_id: project.id }, headers: turbo
      expect(response).to have_http_status(:ok)
      expect(user.reload.sidebar_pins.project_pinned?(organisation, project.id)).to be true

      patch organisation_sidebar_pins_path(organisation_id: organisation.id), params: { project_id: project.id }, headers: turbo
      expect(response).to have_http_status(:ok)
      expect(user.reload.sidebar_pins.project_pinned?(organisation, project.id)).to be false
      expect(user.preferences.dig('sidebar_pins', organisation.id.to_s, 'global')).to eq(['search'])
    end
  end

  it 'has no route at the old address of the pin' do
    expect(Rails.application.routes.recognize_path("/org/#{organisation.id}/sidebar_pins", method: :patch))
      .to include(controller: 'organisations/sidebar_pins', action: 'update')
    expect { Rails.application.routes.recognize_path("/org/#{organisation.id}/search_pin", method: :patch) }.to raise_error(ActionController::RoutingError)
  end
end
