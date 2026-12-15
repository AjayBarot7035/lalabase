# frozen_string_literal: true

require 'rails_helper'

# What: the lane of an organisation's inbox for a row that is not about a ticket. A row about
#       a project reports one of its events, and Inbox::LaneKind says what the lane shows for
#       it: a note in a nested frame drawn by the note's own controller, a card for an event
#       without a display (a new member) or with a deleted object, and the old notice for a
#       subject the lane does not know.
# Why:  until S4 every such row left the page for the project, whatever it was about. The
#       lane now shows what belongs to another area, so this file pins who decides: the row is
#       there by the rule of the notifications (the area of the EVENT), the object by its own
#       policy, asked before anything of it is drawn; the inbox renders nothing of a note
#       itself. Also pinned: "what was new" names every event of a project row and none of an
#       area the person may not read, and the head of an open note or card row gets its new
#       buttons like a ticket's. Plan: cross_org_inbox_s4_plan.md §5.
RSpec.describe 'The lane of the inbox for the kinds of things', :ci_guard, type: :request do
  before { Prosopite.pause } # pre-existing N+1 in the render path
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:user) { create(:user, first_name: 'Lea', last_name: 'Leser') }
  let(:colleague) { create(:user, first_name: 'Kai', last_name: 'Kollege') }
  let(:role) { create(:admin_role, organisation: organisation) }
  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
    end
  end
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Portal') } }
  let(:note) do
    ActsAsTenant.with_tenant(organisation) do
      create(:note, project: project, organisation: organisation, creator: colleague, title: 'Protokoll Kickoff')
    end
  end
  let(:frame) { { 'Turbo-Frame' => 'ticket_pane' } }

  before do
    sign_in user
    ActsAsTenant.current_tenant = organisation
  end

  after { ActsAsTenant.current_tenant = nil }

  def event_row(action, **options)
    project_event_row(organisation, project, action, recipient: user, actor: colleague, **options)
  end

  def note_row(**options)
    event_row('note_created', secondary: note, parameters: { 'note_title' => note.title }, **options)
  end

  def lane(notification, **query)
    get organisation_notifications_path(organisation, state_filters: %w[read unread], notification: notification.id, **query),
        headers: frame
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body)
  end

  def words(key)
    I18n.t("views.organisations.notifications.actions.#{key}")
  end

  def note_page
    organisation_project_note_path(organisation, project, note)
  end

  describe 'a row about a new note' do
    let!(:row) { note_row }

    it 'answers the chrome of the lane and a frame that loads the note from its own controller' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(response.body).not_to include('<html', 'id="inbox_master_list"')
      # The chrome: the project, the actions on the notification, the way out, the read timer.
      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      expect(pane.css('#inbox_pane_status_pills button').map { |button| button.text.squish })
        .to eq([words(:mark_read), words(:archive)])
      expect(pane.css('[data-lane-close]').size).to eq(1)
      timer = pane.at_css('[data-controller="pane-mark-read-delay"]')
      expect(timer['data-pane-mark-read-delay-url-value']).to eq(mark_read_organisation_notification_path(organisation, row))

      # The body: one frame with the note's own frame address, and nothing of the note itself.
      inner = pane.at_css('turbo-frame#ticket_display_frame')
      path, query = inner['src'].split('?')
      expect(path).to eq(note_page)
      expect(Rack::Utils.parse_query(query)).to eq('frame' => 'content', 'frame_id' => 'ticket_display_frame')
      expect(inner.children.text.strip).to eq('')
      expect(pane.at_css('.note-content')).to be_nil
      expect(pane.at_css('[data-inbox-event-card]')).to be_nil
    end

    it 'links the head to the page of the note, in its own words' do
      link = lane(row).at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')

      expect(link['href']).to eq(note_page)
      expect(link['target']).to eq('_top')
      expect(link.text.squish).to eq(I18n.t('views.organisations.notifications.pane.open_full_view_of.note'))
    end

    it 'draws no read timer for a row that is read' do
      row.update!(state: :read, read_at: Time.current)
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_present
      expect(pane.at_css('[data-controller="pane-mark-read-delay"]')).to be_nil
    end

    it 'marks the open row in the list and keeps its title' do
      stream = lane(row).at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      redrawn = Nokogiri::HTML.fragment(stream.at_css('template').inner_html)

      expect(redrawn.at_css('.inbox-row')['class']).to include('selected-row')
      expect(redrawn.at_css('.inbox-row__title').text).to eq('Protokoll Kickoff')
    end

    it 'keeps the project as the title of the open row when the row is a bundle in the list' do
      event_row('member_added', parameters: { 'user_name' => 'Kai Kollege' }, created_at: 2.hours.ago)
      stream = lane(row).at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      redrawn = Nokogiri::HTML.fragment(stream.at_css('template').inner_html)

      expect(redrawn.at_css('.inbox-row__title').text).to eq('Portal')
    end

    # Review S4a round 1: the bundle of the open row is the bundle of the LIST the address
    # names. Narrowed to one type, the row stands for one event although the project has two.
    it 'keeps the title of the note on the open row when the list is narrowed to its one event' do
      event_row('member_added', parameters: { 'user_name' => 'Kai Kollege' }, created_at: 2.hours.ago)
      row.update!(event_type: 'document_added')

      narrowed = lane(row, event_type: 'document_added')
      stream = narrowed.at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      expect(Nokogiri::HTML.fragment(stream.at_css('template').inner_html).at_css('.inbox-row__title').text)
        .to eq('Protokoll Kickoff')

      whole = lane(row)
      stream = whole.at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      expect(Nokogiri::HTML.fragment(stream.at_css('template').inner_html).at_css('.inbox-row__title').text).to eq('Portal')
    end

    it 'answers the unauthorized pane when the policy of the note refuses, in the words of a note' do
      # No real state reaches this: the row is visible by the notes area of the note's
      # project, which is what NotePolicy#show? asks too. The refusal is therefore stubbed at
      # the policy, and the example proves the loader asks it before anything is drawn.
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      allow_any_instance_of(NotePolicy).to receive(:show?).and_return(false)

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(controller.instance_variable_get(:@pane_state)).to eq(:unauthorized)
      expect(pane.at_css('.inbox-lane-notice__title').text)
        .to eq(I18n.t('views.organisations.notifications.pane.unauthorized_title_of.note'))
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(response.body).not_to include(note_page)
    end

    it 'answers the gone card and no frame once the note is deleted' do
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      ActsAsTenant.with_tenant(organisation) { note.destroy! }

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="gone"]')
      expect(card.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.event_card.gone.title'))
      expect(card.at_css('.inbox-lane-notice__body').text).to include('Kai Kollege', 'Protokoll Kickoff')
      expect(card.css('a').map { |a| a['href'] }).to eq([organisation_project_path(organisation, project)])
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      # The chrome stays: the row can still be read and archived.
      expect(pane.css('#inbox_pane_status_pills button').size).to eq(2)
      expect(pane.at_css('#inbox_pane_status_pills a')).to be_nil
    end

    it 'answers the gone card when the activity of the event is gone (retention)' do
      lost = event_row('note_created', parameters: { 'note_title' => 'Altes Protokoll' }, activity: false)

      pane = lane(lost).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('[data-inbox-event-card="gone"]')).to be_present
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end
  end

  # S4b: the document is the second kind with a display of its own.
  describe 'a row about a new document' do
    let(:document) { titled_document(organisation, project, 'Angebot', creator: colleague) }
    let!(:row) { event_row('document_created', secondary: document, parameters: { 'document_title' => 'Angebot' }) }

    def document_page
      organisation_project_document_path(organisation, project, document)
    end

    it 'answers the chrome of the lane and a frame that loads the document from its own controller' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      expect(pane.css('#inbox_pane_status_pills button').map { |button| button.text.squish })
        .to eq([words(:mark_read), words(:archive)])
      inner = pane.at_css('turbo-frame#ticket_display_frame')
      path, query = inner['src'].split('?')
      expect(path).to eq(document_page)
      expect(Rack::Utils.parse_query(query)).to eq('frame' => 'content', 'frame_id' => 'ticket_display_frame')
      expect(inner.children.text.strip).to eq('')
      expect(pane.at_css('.document-content')).to be_nil
      expect(pane.at_css('[data-inbox-event-card]')).to be_nil
    end

    it 'restores a preview through the document controller' do
      version = document.current_version
      inner = lane(row, preview: version.id).at_css('turbo-frame#ticket_display_frame')
      expect(inner['src']).to eq(preview_organisation_project_document_path(
                                   organisation, project, document, version_id: version.id, frame: 'content', frame_id: 'ticket_display_frame'
                                 ))
      get inner['src'], headers: { 'Turbo-Frame' => 'ticket_display_frame' }
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css('.document-preview [data-lane-title]').text).to include('angebot.txt')
    end

    it 'ignores a preview belonging to another document and malformed preview values' do
      other = titled_document(organisation, project, 'Andere Datei', creator: colleague)
      [other.current_version_id, SecureRandom.uuid, { id: document.current_version_id }].each do |preview|
        inner = lane(row, preview: preview).at_css('turbo-frame#ticket_display_frame')
        expect(inner['src']).to eq(organisation_project_document_path(
                                     organisation, project, document, frame: 'content', frame_id: 'ticket_display_frame'
                                   ))
      end
    end

    it 'links the head to the page of the document, in its own words' do
      link = lane(row).at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')

      expect(link['href']).to eq(document_page)
      expect(link.text.squish).to eq(I18n.t('views.organisations.notifications.pane.open_full_view_of.document'))
    end

    # Probes B15 to B17 (S4b): the words of a document are its own, in both languages. Literal
    # texts on purpose: a comparison with I18n.t would follow a copy of the note's text.
    it 'has its own words for the link and the refusal, in German and in English' do
      texts = %i[de en].index_with do |locale|
        %w[open_full_view_of unauthorized_title_of].map do |key|
          I18n.t("views.organisations.notifications.pane.#{key}.document", locale: locale, fallback: false, raise: true)
        end
      end

      expect(texts).to eq(de: ['Datei öffnen', 'Kein Zugriff auf diese Datei'], en: ['Open file', 'No access to this file'])
    end

    it 'shows the title of the document on the row of the list' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread])

      title = Nokogiri::HTML(response.body).at_css(".inbox-row[data-notification-id='#{row.id}'] .inbox-row__title")
      expect(title.text).to eq('Angebot')
    end

    it 'answers the gone card and no frame once the document is deleted' do
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      delete_document(organisation, document, by: colleague)

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="gone"]')
      expect(card.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.event_card.gone.title'))
      expect(card.at_css('.inbox-lane-notice__body').text)
        .to include("Kai Kollege #{I18n.t('views.organisations.notifications.pane.event_card.document_created.what')}", 'Angebot')
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(response.body).not_to include(document_page)
    end

    it 'answers the unauthorized pane when the policy of the document refuses, in the words of a document' do
      # Stubbed, as for the note: the row and the document ask the same area of the same project.
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      allow_any_instance_of(DocumentPolicy).to receive(:show?).and_return(false)

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('.inbox-lane-notice__title').text)
        .to eq(I18n.t('views.organisations.notifications.pane.unauthorized_title_of.document'))
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(response.body).not_to include(document_page)
    end
  end

  describe 'a row about a new member' do
    let!(:row) { event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }) }

    it 'answers the card: who did what, the name from the payload and one link' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="member_added"]')
      expect(card.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.event_card.member_added.title'))
      body = card.at_css('.inbox-lane-notice__body').text
      expect(body).to include("Kai Kollege #{I18n.t('views.organisations.notifications.pane.event_card.member_added.what')}", 'Mia Neu')
      expect(card.css('a').map { |a| [a['href'], a['target']] }).to eq([[organisation_project_path(organisation, project), '_top']])

      # In the chrome of the lane, with the actions on the notification and no link of the head.
      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      expect(pane.css('#inbox_pane_status_pills button').map { |button| button.text.squish })
        .to eq([words(:mark_read), words(:archive)])
      expect(pane.at_css('#inbox_pane_status_pills a')).to be_nil
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
      expect(pane.at_css('[data-controller="pane-mark-read-delay"]')).to be_present
    end

    it 'gives an event nobody has worded the default card, with the project in its title' do
      imported = event_row('codebase_imported')

      card = lane(imported).at_css('[data-inbox-event-card="default"]')

      expect(card.at_css('.inbox-lane-notice__title').text)
        .to eq(I18n.t('views.organisations.notifications.pane.event_card.default.title', project: 'Portal'))
      expect(card.css('a').map { |a| a['href'] }).to eq([organisation_project_path(organisation, project)])
    end
  end

  # S4c: the meeting is the third kind with a display of its own.
  describe 'a row about a new meeting' do
    let(:meeting) do
      ActsAsTenant.with_tenant(organisation) do
        create(:meeting, project: project, organisation: organisation, creator: colleague, title: 'Kickoff Portal')
      end
    end
    let!(:row) { event_row('meeting_created', secondary: meeting, parameters: { 'meeting_title' => 'Kickoff Portal' }) }

    def meeting_page(in_project = project)
      organisation_project_meeting_path(organisation, in_project, meeting)
    end

    it 'answers the chrome of the lane and a frame that loads the meeting from its own controller' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      expect(pane.css('#inbox_pane_status_pills button').map { |button| button.text.squish })
        .to eq([words(:mark_read), words(:archive)])
      inner = pane.at_css('turbo-frame#ticket_display_frame')
      path, query = inner['src'].split('?')
      expect(path).to eq(meeting_page)
      expect(Rack::Utils.parse_query(query)).to eq('frame' => 'content', 'frame_id' => 'ticket_display_frame')
      expect(inner.children.text.strip).to eq('')
      expect(pane.at_css('#meeting-header')).to be_nil
      expect(pane.at_css('[data-inbox-event-card]')).to be_nil
    end

    it 'links the head to the page of the meeting, in its own words' do
      link = lane(row).at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')

      expect(link['href']).to eq(meeting_page)
      expect(link['target']).to eq('_top')
      expect(link.text.squish).to eq(I18n.t('views.organisations.notifications.pane.open_full_view_of.meeting'))
    end

    # Literal texts on purpose: a comparison with I18n.t would follow a copy of another kind.
    it 'has its own words for the link and the refusal, in German and in English' do
      texts = %i[de en].index_with do |locale|
        %w[open_full_view_of unauthorized_title_of].map do |key|
          I18n.t("views.organisations.notifications.pane.#{key}.meeting", locale: locale, fallback: false, raise: true)
        end
      end

      expect(texts).to eq(de: ['Meeting öffnen', 'Kein Zugriff auf dieses Meeting'],
                          en: ['Open meeting', 'No access to this meeting'])
    end

    it 'follows a meeting that moved into another project the reader may read' do
      elsewhere = ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Lager') }
      ActsAsTenant.with_tenant(organisation) { meeting.update_column(:project_id, elsewhere.id) }

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('turbo-frame#ticket_display_frame')['src'].split('?').first).to eq(meeting_page(elsewhere))
      expect(pane.at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')['href']).to eq(meeting_page(elsewhere))
    end

    it 'answers the gone card and no frame once the meeting is deleted' do
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      ActsAsTenant.with_tenant(organisation) { meeting.destroy! }

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="gone"]')
      expect(card.at_css('.inbox-lane-notice__body').text)
        .to include("Kai Kollege #{I18n.t('views.organisations.notifications.pane.event_card.meeting_created.what')}", 'Kickoff Portal')
      expect(card.css('a').map { |a| a['href'] }).to eq([organisation_project_path(organisation, project)])
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end

    context 'for a person who may read the meetings of this project only' do
      let(:role) { create(:role, organisation: organisation) }
      let(:elsewhere) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Geheimprojekt') } }

      before do
        ActsAsTenant.with_tenant(organisation) do
          create(:project_permission, user: user, project: project, meetings_access: 'read_only')
        end
      end

      it 'answers the frame while the meeting is in that project' do
        expect(lane(row).at_css('turbo-frame#ticket_display_frame')['src'].split('?').first).to eq(meeting_page)
      end

      it 'answers "no access" for a meeting moved into a project the reader cannot read, and names nothing of it' do
        ActsAsTenant.with_tenant(organisation) { meeting.update_column(:project_id, elsewhere.id) }

        pane = lane(row).at_css('turbo-frame#ticket_pane')

        expect(controller.instance_variable_get(:@pane_state)).to eq(:unauthorized)
        expect(pane.at_css('.inbox-lane-notice__title').text)
          .to eq(I18n.t('views.organisations.notifications.pane.unauthorized_title_of.meeting'))
        expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
        expect(response.body).not_to include(meeting_page(elsewhere), elsewhere.id, 'Geheimprojekt')
      end

      # The head an action on the open row draws again links to the object's page: it is
      # drawn only for an object the lane would show (InboxLane#lane_kind_for_head).
      it 'names nothing of it in the head an action on the open row draws again' do
        referer = "http://www.example.com#{organisation_notifications_path(organisation, state_filters: %w[read unread], notification: row.id)}"
        stream = { 'Accept' => 'text/vnd.turbo-stream.html', 'Referer' => referer }
        patch mark_read_organisation_notification_path(organisation, row), headers: stream
        expect(Nokogiri::HTML(response.body).at_css('turbo-stream[target="inbox_pane_status_pills"] a.inbox-lane-actions__open')['href'])
          .to eq(meeting_page)
        ActsAsTenant.with_tenant(organisation) { meeting.update_column(:project_id, elsewhere.id) }

        patch mark_unread_organisation_notification_path(organisation, row), headers: stream

        expect(response).to have_http_status(:ok)
        expect(row.reload).to be_state_queued
        expect(response.body).not_to include(meeting_page(elsewhere), elsewhere.id, 'Geheimprojekt')
      end
    end
  end

  # S4d: a ticket created in the project, moved in or moved out is shown inline, like a
  # ticket row: the inbox renders the ticket itself, under the ticket's own policy.
  describe 'a row about a ticket of a project event' do
    let(:ticket) do
      ActsAsTenant.with_tenant(organisation) do
        create(:ticket, project: project, organisation: organisation, title: 'Login bricht ab')
      end
    end
    let!(:row) { event_row('ticket_created', secondary: ticket, parameters: { 'ticket_title' => ticket.title }) }

    def ticket_page(in_project = project)
      organisation_project_ticket_path(organisation, in_project, ticket)
    end

    def redrawn_row(doc)
      stream = doc.at_css("turbo-stream[action='replace'][target='notification_#{row.id}']")
      Nokogiri::HTML.fragment(stream.at_css('template').inner_html)
    end

    it 'answers the ticket inline in the chrome of the lane, with its reply field and its read timer' do
      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(controller.instance_variable_get(:@pane_state)).to eq(:ticket)
      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Portal')
      display = pane.at_css('turbo-frame#ticket_display_frame')
      expect(display['src']).to be_nil
      expect(display.text).to include('Login bricht ab')
      expect(pane.at_css("#new-post-composer-#{ticket.id}")).to be_present
      expect(pane.at_css('[data-inbox-event-card]')).to be_nil
      expect(pane.at_css('.inbox-lane-content')['data-controller']).to eq('ticket-pane-links')
      timer = pane.at_css('[data-controller="pane-mark-read-delay"]')
      expect(timer['data-pane-mark-read-delay-url-value']).to eq(mark_read_organisation_notification_path(organisation, row))
      link = pane.at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')
      expect(link['href']).to eq(ticket_page)
      expect(link.text.squish).to eq(I18n.t('views.organisations.notifications.pane.open_full_view'))
    end

    %w[ticket_moved_in ticket_moved_out].each do |action|
      it "answers the ticket of #{action} inline as well" do
        moved = event_row(action, secondary: ticket, parameters: { 'ticket_title' => ticket.title })

        pane = lane(moved).at_css('turbo-frame#ticket_pane')

        expect(pane.at_css('turbo-frame#ticket_display_frame').text).to include('Login bricht ab')
        expect(pane.at_css("#new-post-composer-#{ticket.id}")).to be_present
      end
    end

    it 'shows the title of the ticket on the row of one event, and the project on a bundle' do
      expect(redrawn_row(lane(row)).at_css('.inbox-row__title').text).to eq('Login bricht ab')

      event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }, created_at: 2.hours.ago)

      expect(redrawn_row(lane(row)).at_css('.inbox-row__title').text).to eq('Portal')
    end

    # A ticket moved into another project the reader may read: the lane follows it, as it
    # follows a moved meeting. The head names the project it is in now.
    it 'follows a ticket that moved out into a project the reader may read' do
      elsewhere = ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Lager') }
      moved = event_row('ticket_moved_out', secondary: ticket, parameters: { 'ticket_title' => ticket.title })
      ActsAsTenant.with_tenant(organisation) { ticket.update_column(:project_id, elsewhere.id) }

      pane = lane(moved).at_css('turbo-frame#ticket_pane')

      expect(pane.at_css('.inbox-lane-head__project').text).to eq('Lager')
      expect(pane.at_css('#inbox_pane_status_pills a.inbox-lane-actions__open')['href']).to eq(ticket_page(elsewhere))
      expect(pane.at_css('turbo-frame#ticket_display_frame').text).to include('Login bricht ab')
    end

    it 'answers the gone card once the ticket is deleted' do
      expect(lane(row).at_css('turbo-frame#ticket_display_frame')).to be_present
      ActsAsTenant.with_tenant(organisation) { ticket.destroy! }

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="gone"]')
      expect(card.at_css('.inbox-lane-notice__body').text).to include('Login bricht ab')
      expect(card.css('a').map { |a| a['href'] }).to eq([organisation_project_path(organisation, project)])
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end

    context 'for a person who may read the tickets of this project only' do
      let(:role) { create(:role, organisation: organisation) }
      let(:elsewhere) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Geheimprojekt') } }
      let(:third) { create(:user, first_name: 'Tom', last_name: 'Dritter') }

      before do
        ActsAsTenant.with_tenant(organisation) do
          create(:project_permission, user: user, project: project, tickets_access: 'read_write')
          create(:membership, user: third, organisation: organisation, role: role, active: true)
          create(:membership, user: colleague, organisation: organisation, role: role, active: true)
          create(:post, ticket: ticket, user: colleague, organisation: organisation, content: '<div>Fuer alle sichtbar</div>')
          create(:post, ticket: ticket, user: colleague, organisation: organisation, is_private: true,
                        visible_to_user_id: third.id, content: '<div>Nur fuer Dritte</div>')
        end
      end

      it 'shows no private comment of somebody else, beside the public one, in the lane and in its timeline' do
        doc = lane(row)
        expect(doc.at_css('turbo-frame#ticket_display_frame').text).to include('Login bricht ab')
        expect(response.body).not_to include('Nur fuer Dritte')

        timeline = doc.at_css('turbo-frame[id^="ticket-timeline-"]')
        get timeline['src'], headers: { 'Turbo-Frame' => timeline['id'] }
        expect(response).to have_http_status(:ok)
        expect(response.body).to include('Fuer alle sichtbar')
        expect(response.body).not_to include('Nur fuer Dritte')
      end

      it 'answers the ticket while it is in that project' do
        expect(lane(row).at_css('turbo-frame#ticket_display_frame').text).to include('Login bricht ab')
      end

      it 'answers "no access" for a ticket moved out into a project the reader cannot read, and names nothing of it' do
        moved = event_row('ticket_moved_out', secondary: ticket, parameters: { 'ticket_title' => ticket.title })
        expect(lane(moved).at_css('turbo-frame#ticket_display_frame')).to be_present
        ActsAsTenant.with_tenant(organisation) { ticket.update_column(:project_id, elsewhere.id) }

        pane = lane(moved).at_css('turbo-frame#ticket_pane')

        expect(controller.instance_variable_get(:@pane_state)).to eq(:unauthorized)
        expect(pane.at_css('.inbox-lane-notice__title').text)
          .to eq(I18n.t('views.organisations.notifications.pane.unauthorized_title'))
        expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
        expect(response.body).not_to include(ticket_page(elsewhere), elsewhere.id, 'Geheimprojekt')
      end

      # The loader knows the project the ticket is in now before it asks the policy. The whole
      # page (the shell, the list, the lane) is drawn with that in reach and names none of it.
      it 'names nothing of that project on the whole page either, not only in the lane' do
        moved = event_row('ticket_moved_out', secondary: ticket, parameters: { 'ticket_title' => ticket.title })
        address = organisation_notifications_path(organisation, state_filters: %w[read unread], notification: moved.id)
        get address
        expect(Nokogiri::HTML(response.body).at_css('#ticket_pane turbo-frame#ticket_display_frame').text).to include('Login bricht ab')
        ActsAsTenant.with_tenant(organisation) { ticket.update_column(:project_id, elsewhere.id) }

        get address

        expect(response).to have_http_status(:ok)
        page = Nokogiri::HTML(response.body)
        expect(page.at_css("#inbox_master_list [data-notification-id='#{moved.id}']")).to be_present
        expect(page.at_css('#ticket_pane .inbox-lane-notice__title').text)
          .to eq(I18n.t('views.organisations.notifications.pane.unauthorized_title'))
        expect(response.body).not_to include(elsewhere.id, 'Geheimprojekt')
      end

      it 'names nothing of it in the head an action on the open row draws again' do
        moved = event_row('ticket_moved_out', secondary: ticket, parameters: { 'ticket_title' => ticket.title })
        referer = "http://www.example.com#{organisation_notifications_path(organisation, state_filters: %w[read unread], notification: moved.id)}"
        stream = { 'Accept' => 'text/vnd.turbo-stream.html', 'Referer' => referer }
        patch mark_read_organisation_notification_path(organisation, moved), headers: stream
        expect(Nokogiri::HTML(response.body).at_css('turbo-stream[target="inbox_pane_status_pills"] a.inbox-lane-actions__open')['href'])
          .to eq(ticket_page)
        ActsAsTenant.with_tenant(organisation) { ticket.update_column(:project_id, elsewhere.id) }

        patch mark_unread_organisation_notification_path(organisation, moved), headers: stream

        expect(response).to have_http_status(:ok)
        expect(moved.reload).to be_state_queued
        expect(response.body).to include('inbox_master_list')
        expect(response.body).not_to include(ticket_page(elsewhere), elsewhere.id, 'Geheimprojekt')
      end
    end
  end

  # S4d: a bulk run over several tickets gets one card, in the activity feed's own sentence.
  describe 'a row about a bulk run' do
    def bulk_row(action, parameters)
      event_row(action, parameters: parameters, event_type: 'tickets_bulk_changed')
    end

    it 'answers the bulk card with the sentence of the feed, from the payload, and the project as its link' do
      row = bulk_row('tickets_bulk_moved', 'count' => 4, 'target' => 'Lager', 'changes' => 'nach Lager verschoben')

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      card = pane.at_css('[data-inbox-event-card="bulk"]')
      expect(card.at_css('.inbox-lane-notice__title').text).to eq('Mehrere Tickets in Portal')
      expect(card.at_css('.inbox-lane-notice__body').text).to start_with('Kai Kollege · 4 Tickets nach „Lager“ verschoben · ')
      expect(card.css('a').map { |a| [a['href'], a['target']] }).to eq([[organisation_project_path(organisation, project), '_top']])
      expect(pane.at_css('#inbox_pane_status_pills a')).to be_nil
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end

    it 'says it in English for a reader who reads English' do
      user.update!(language_preference: 'en')
      row = bulk_row('tickets_bulk_deleted', 'count' => 1, 'numbers' => '#7')

      card = lane(row).at_css('[data-inbox-event-card="bulk"]')

      expect(card.at_css('.inbox-lane-notice__title').text).to eq('Several tickets in Portal')
      expect(card.at_css('.inbox-lane-notice__body').text).to include('1 ticket deleted')
      expect(card.at_css('a').text).to eq('Go to project')
    end

    # The sentence names the other project of a move, and a project is named by its members.
    it 'shows a project name written like markup as text' do
      row = bulk_row('tickets_bulk_moved', 'count' => 2, 'target' => '<b id="lager">Lager</b>')

      card = lane(row).at_css('[data-inbox-event-card="bulk"]')

      expect(card.at_css('.inbox-lane-notice__body').text).to include('2 Tickets nach „<b id="lager">Lager</b>“ verschoben')
      expect(card.at_css('b')).to be_nil
    end

    # What this holds is that the lane is drawn: a row is opened by a click, and a card that
    # raised would answer it with an error page. How such a run is counted is the feed's own
    # (TimelineHelper#timeline_bulk_sentence reads a count it cannot read as 0), so the line is
    # held to the person and the kind of run, not to a number.
    it 'draws the card for a count that is no number, and for a payload whose parameters are missing or no hash' do
      row = bulk_row('tickets_bulk_deleted', 'count' => 'viele')
      shapes = [row.payload, row.payload.except('parameters'), row.payload.merge('parameters' => %w[count 2])]

      shapes.each do |payload|
        row.update_column(:payload, payload)

        card = lane(row).at_css('[data-inbox-event-card="bulk"]')

        expect(card.at_css('.inbox-lane-notice__title').text).to eq('Mehrere Tickets in Portal')
        expect(card.at_css('.inbox-lane-notice__body').text).to start_with('Kai Kollege · ').and include('gelöscht')
      end
    end
  end

  describe 'a row about a subject without an entry' do
    it 'answers the notice with the link to the full view, as before' do
      person = ActsAsTenant.with_tenant(organisation) { create(:person, organisation: organisation) }
      row = ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: user, organisation: organisation, notifiable: person, channel: 'in_app', state: :delivered)
      end

      pane = lane(row).at_css('turbo-frame#ticket_pane')

      expect(controller.instance_variable_get(:@pane_state)).to eq(:non_ticket)
      expect(pane.at_css('.inbox-lane-notice__title').text).to eq(I18n.t('views.organisations.notifications.pane.non_ticket_title'))
      expect(pane.at_css('a.inbox-lane-notice__link')['href']).to start_with(open_organisation_notification_path(organisation, row))
      expect(pane.at_css('#inbox_pane_status_pills')).to be_nil
      expect(pane.at_css('turbo-frame#ticket_display_frame')).to be_nil
    end
  end

  # A row about a conversation is no row of this inbox: the conversation stands in the
  # list of the conversations (Inbox::ListedElsewhere), and the lane of
  # this inbox answers the missing lane for its row, for ?conversation= and for
  # ?new=conversation, whoever asks. A page that names one of them is led to that list
  # (spec/requests/inbox_conversation_doors_spec.rb).
  describe 'a row about a conversation' do
    let(:lane_frame) { 'turbo-frame#ticket_pane' }

    def missing?(answer)
      answer.at_css("#{lane_frame} .inbox-lane-notice__title")&.text == I18n.t('views.organisations.notifications.pane.missing_title')
    end

    it 'answers the missing lane to an account admin who does not take part, for a row that exists' do
      _own_row, conversation = conversation_notification_row(organisation: organisation, recipient: colleague, author: colleague)
      foreign = ActsAsTenant.with_tenant(organisation) do
        Notification.create!(organisation: organisation, recipient: user, actor: colleague, notifiable: conversation,
                             project: nil, event_type: 'conversation_posted', channel: 'in_app', priority: 'normal', score: 30,
                             group_count: 1, first_event_at: Time.current, happened_at: Time.current, last_event_at: Time.current,
                             payload: { 'post_ids' => [] }, group_key: "conversation:#{conversation.id}:probe",
                             dedupe_fingerprint: SecureRandom.hex(16))
      end
      expect(Notification.exists?(foreign.id)).to be(true)

      expect(missing?(lane(foreign))).to be(true)
      expect(response.body).not_to include(conversation.id)
    end

    it 'answers ?conversation= of somebody else and of nothing with the missing lane' do
      _row, conversation = conversation_notification_row(organisation: organisation, recipient: colleague, author: colleague)
      expect(Conversation.visible_to(colleague).exists?(conversation.id)).to be(true)

      [conversation.id, 'no-uuid', SecureRandom.uuid].each do |id|
        get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: id), headers: frame
        expect(missing?(Nokogiri::HTML(response.body))).to be(true), id
        expect(response.body).not_to include(conversation.id)
      end
    end

    it 'leads a page to the conversation of the row, not to ?conversation=, when the address names both' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      _other_row, other = conversation_notification_row(organisation: organisation, recipient: user, author: colleague, title: 'Zweite')

      get organisation_notifications_path(organisation, state_filters: %w[read unread], notification: row.id, conversation: other.id)

      expect(response).to have_http_status(:see_other)
      expect(response.location).to end_with(organisation_conversations_path(organisation, conversation: conversation.id))
      expect(response.location).not_to include(other.id)
    end

    it 'answers the missing lane for the row of the person, and for ?conversation= of their own conversation' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      expect(missing?(lane(row))).to be(true)
      expect_no_trace_of_conversation(response.body, conversation)

      get organisation_notifications_path(organisation, state_filters: %w[read unread], conversation: conversation.id), headers: frame
      expect(missing?(Nokogiri::HTML(response.body))).to be(true)
    end

    # A tab that was open before may still hold a reply or the form in its lane: the page
    # keeps the question before typed text is lost, and the lane parameters it knew.
    it 'keeps the draft guard and the lane parameters of the page' do
      get organisation_notifications_path(organisation, state_filters: %w[read unread])
      page = Nokogiri::HTML(response.body).at_css('.inbox-page')
      expect(page['data-controller'].split).to include('lane-draft-guard')
      expect(page['data-lane-draft-guard-question-value']).to eq(I18n.t('views.organisations.notifications.pane.discard_draft'))

      lane_params = JSON.parse(page['data-lane-params'])
      # The settings of the notifications stand in the lane as well (?settings=1).
      expect(lane_params).to include('selection' => %w[notification conversation settings], 'form' => %w[new])
    end

    # A tab that was open before may still hold a conversation in the lane of this inbox,
    # and asks for this redraw once the read of what it showed is booked. The answer is
    # the list as it is now: no row of the conversation, the number of the list, and the
    # head of the lane with its way to the conversation.
    it 'draws the list again as a stream for a tab that still holds the conversation open, without a row of it, and changes nothing' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      ticket_row = unread_ticket_rows(recipient: user, project: project, count: 1).first
      before = row.reload.attributes

      get row_organisation_notification_path(organisation, row, state_filters: %w[read unread]),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/vnd.turbo-stream.html')
      answer = Nokogiri::HTML(response.body)
      list = answer.at_css('turbo-stream[action="replace"][target="inbox_master_list"] template')
      expect(list.at_css("[data-notification-id='#{ticket_row.id}']")).to be_present
      expect(list.at_css("[data-notification-id='#{row.id}']")).to be_nil
      expect(answer.at_css('turbo-stream[action="replace"][target="inbox_unread_count"] template #inbox_unread_count').text.strip).to eq('1')
      head = answer.at_css('turbo-stream[action="replace"][targets] template #inbox_pane_status_pills')
      expect(head.at_css('a.inbox-lane-actions__open')['href']).to eq(organisation_conversation_path(organisation, conversation))
      expect(row.reload.attributes).to eq(before)
      expect(list.to_html).not_to include(conversation.id)
    end

    it 'keeps every list page that tab had loaded, and the head follows the state of the row' do
      stub_const('Inbox::MasterListPresenter::PAGE_SIZE', 2)
      row, = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      row.update!(state: :read, read_at: Time.current)
      ticket_rows = unread_ticket_rows(recipient: user, project: project, count: 3)

      get row_organisation_notification_path(organisation, row, state_filters: %w[read unread], view_mode: 'chronological', page: 1, through_page: 2),
          headers: { 'Accept' => 'text/vnd.turbo-stream.html' }

      expect(response).to have_http_status(:ok)
      answer = Nokogiri::HTML(response.body)
      list = answer.at_css('turbo-stream[target="inbox_master_list"] template')
      expect(list.css('[data-notification-item]').pluck('data-notification-item')).to match_array(ticket_rows.map(&:id))
      scroller = list.at_css('#inbox_master_list')
      expect(scroller['data-neo-endless-scroll-first-page-value']).to eq('1')
      expect(scroller['data-neo-endless-scroll-page-value']).to eq('2')
      expect(answer.at_css('#inbox_unread_count').text.strip).to eq('3')
      head_stream = answer.at_css('turbo-stream[targets]')
      expect(head_stream['targets']).to eq("#inbox_pane_status_pills[data-notification-id='#{row.id}']")
      head = head_stream.at_css('template #inbox_pane_status_pills')
      expect(head.text).to include(words(:mark_unread))
      expect(head.text).not_to include(words(:mark_read))
    end

    it 'answers the row of somebody else, and a row the person no longer reads, like no row' do
      own, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)
      theirs, = conversation_notification_row(organisation: organisation, recipient: colleague, author: colleague, title: 'Fremd')
      stream = { 'Accept' => 'text/vnd.turbo-stream.html' }
      get row_organisation_notification_path(organisation, own), headers: stream
      expect(response).to have_http_status(:ok)

      get row_organisation_notification_path(organisation, theirs), headers: stream
      expect(response).to have_http_status(:not_found)

      ActsAsTenant.with_tenant(organisation) { ConversationParticipant.where(conversation: conversation, user: user).delete_all }
      get row_organisation_notification_path(organisation, own), headers: stream
      expect(response).to have_http_status(:not_found)
    end

    it 'answers the frame of the conversation with the id the lane holds and its name, like the registry walk' do
      _row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      get Inbox::ObjectFrame.path(conversation, organisation: organisation.id, project: nil), headers: { 'Turbo-Frame' => 'ticket_display_frame' }

      expect(response).to have_http_status(:ok)
      answer = Nokogiri::HTML(response.body)
      expect(answer.at_css('turbo-frame#ticket_display_frame [data-lane-title]').text).to include(conversation.title)
      expect(response.body).not_to include('<html')
    end
  end

  # Every entry of the registry that promises a display has the road for it: the object's own
  # controller answers its frame address with the frame the lane holds. The example walks the
  # registry, so an entry without that road is red.
  describe 'the registry against the controllers' do
    let(:objects) do
      { Note => note, Document => titled_document(organisation, project, 'Angebot', creator: colleague),
        Meeting => ActsAsTenant.with_tenant(organisation) { create(:meeting, project: project, organisation: organisation, title: 'Kickoff') } }
    end

    # Where each display writes the title of its object. The meeting's own head names it in
    # its heading, not in a [data-lane-title] of the knowledge displays.
    let(:title_css) { Hash.new('[data-lane-title]').merge(Meeting => '#meeting-header h2') }

    it 'has an object of this spec for every entry with a display' do
      displays = Inbox::LaneKind::REGISTRY.select { |_klass, entry| entry.body == :frame }.keys

      expect(displays).not_to be_empty
      expect(displays - objects.keys).to eq([])
    end

    Inbox::LaneKind::REGISTRY.select { |_klass, entry| entry.body == :frame }.each_key do |klass|
      it "answers the frame of a #{klass.name} with the id the lane holds and the object's title" do
        object = objects.fetch(klass)
        address = Inbox::ObjectFrame.path(object, organisation: organisation.id, project: project.id)

        get address, headers: { 'Turbo-Frame' => 'ticket_display_frame' }

        expect(response).to have_http_status(:ok)
        answer = Nokogiri::HTML(response.body)
        expect(answer.at_css('turbo-frame#ticket_display_frame')).to be_present
        expect(answer.at_css("turbo-frame#ticket_display_frame #{title_css[klass]}").text).to include(object.title)
        expect(response.body).not_to include('<html')
      end
    end
  end

  # Probe A15 (S4a): the activity page of a project shows the object of an event in the same
  # frame, and it asks the same builder for the address. A second list of classes there would
  # drift from the one the inbox reads.
  describe 'the one builder of the frame address' do
    it 'is what the activity page of a project loads its lane from' do
      activity = project_event(organisation, project, 'note_created', actor: colleague, secondary: note,
                                                                      parameters: { 'note_title' => note.title })
      allow(Inbox::ObjectFrame).to receive(:path).and_call_original
      allow(Inbox::ObjectFrame).to receive(:path).with(note, organisation: organisation, project: project)
                                                 .and_return('/the-one-builder-answered')

      get organisation_project_activities_path(organisation, project, activity_id: activity.id)

      expect(response).to have_http_status(:ok)
      frame = Nokogiri::HTML(response.body).at_css('turbo-frame#ticket_display_frame')
      expect(frame['src']).to eq('/the-one-builder-answered')
    end
  end

  describe '"what was new"' do
    def lines(doc)
      doc.css('.inbox-new-activity__item').map { |item| item.text.squish }
    end

    it 'lists every unread event of a project row and names the object of each' do
      meeting = ActsAsTenant.with_tenant(organisation) { create(:meeting, project: project, organisation: organisation, title: 'Kickoff') }
      event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }, created_at: 3.hours.ago)
      event_row('meeting_created', secondary: meeting, parameters: { 'meeting_title' => 'Kickoff' }, created_at: 2.hours.ago)
      newest = note_row(created_at: 1.hour.ago)

      found = lines(lane(newest))

      card = 'views.organisations.notifications.pane.event_card'
      expect(found.size).to eq(3)
      expect(found[0]).to include('Kai Kollege', I18n.t("#{card}.note_created.what"), 'Protokoll Kickoff')
      expect(found[1]).to include('Kai Kollege', I18n.t("#{card}.meeting_created.what"), 'Kickoff')
      expect(found[2]).to include('Kai Kollege', I18n.t("#{card}.member_added.what"), 'Mia Neu')
      # Plain lines, no links.
      expect(lane(newest).css('.inbox-new-activity a')).to be_empty
    end

    # Probe A06 (S4a): the block reads the row's own subject, not every subject of its type.
    it 'lists the events of this project only, not those of another project' do
      other_project = ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Lager') }
      project_event_row(organisation, other_project, 'note_created', recipient: user, actor: colleague,
                                                                     parameters: { 'note_title' => 'Inventur Lager' }, activity: false)
      mine = note_row

      found = lines(lane(mine))

      expect(found.size).to eq(1)
      expect(found.first).to include('Protokoll Kickoff')
      expect(response.body).not_to include('Inventur Lager')
    end

    it 'lists the notifications of this ticket only, not those of another ticket' do
      ticket_row = lambda do |title|
        ActsAsTenant.with_tenant(organisation) do
          ticket = create(:ticket, project: project, organisation: organisation, title: title)
          create(:notification, recipient: user, actor: colleague, organisation: organisation, project: project,
                                notifiable: ticket, event_type: 'ticket_commented', channel: 'in_app', state: :delivered)
        end
      end
      ticket_row.call('Zahlung pruefen')
      mine = ticket_row.call('Login bricht ab')

      doc = lane(mine)

      expect(doc.at_css('turbo-frame#ticket_pane').text).to include('Login bricht ab')
      expect(lines(doc).size).to eq(1)
    end

    it 'leaves out a read event' do
      event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }, state: :read, read_at: 1.hour.ago)
      newest = note_row

      expect(lines(lane(newest)).size).to eq(1)
    end

    context 'for a person who may not read the tickets area' do
      let(:role) { create(:role, organisation: organisation) }

      before do
        ActsAsTenant.with_tenant(organisation) do
          create(:project_permission, user: user, project: project, notes_access: 'read_only', tickets_access: 'no_access')
        end
      end

      it 'names the note and leaves the moved ticket out, in the block and in the list' do
        moved = event_row('ticket_moved_in', parameters: { 'ticket_title' => 'GEHEIMES TICKET', 'ticket_number' => 7 },
                                             created_at: 30.minutes.ago)
        newest = note_row(created_at: 1.hour.ago)

        doc = lane(newest)

        expect(lines(doc).size).to eq(1)
        expect(lines(doc).first).to include('Protokoll Kickoff')
        expect(response.body).not_to include('GEHEIMES TICKET')

        get organisation_notifications_path(organisation, state_filters: %w[read unread])
        list = Nokogiri::HTML(response.body)
        expect(list.css('.inbox-row').map { |row| row['data-notification-id'] }).to eq([newest.id])
        expect(response.body).not_to include('GEHEIMES TICKET', moved.id)
      end
    end

    it 'lists the notifications of a ticket for a ticket row, and no event of its project' do
      ticket = ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, organisation: organisation, title: 'Login bricht ab') }
      ticket_row = ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: user, actor: colleague, organisation: organisation, project: project,
                              notifiable: ticket, event_type: 'ticket_commented', channel: 'in_app', state: :delivered)
      end
      note_row

      found = lines(lane(ticket_row))

      expect(found.size).to eq(1)
      expect(found.first).to include('Kai Kollege', I18n.t('views.organisations.notifications.event_short.ticket_commented'))
      expect(found.first).not_to include('Protokoll Kickoff')
    end

    # S4d: the row of a ticket event is filed under the project. Its lane shows the ticket,
    # and its block still lists the project's unread events, as for a note: the rows filed
    # under the ticket itself belong to the ticket's own row.
    it 'lists the events of the project for the ticket of a project event, and no row filed under that ticket' do
      ticket = ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, organisation: organisation, title: 'Login bricht ab') }
      ActsAsTenant.with_tenant(organisation) do
        create(:notification, recipient: user, actor: colleague, organisation: organisation, project: project,
                              notifiable: ticket, event_type: 'ticket_commented', channel: 'in_app', state: :delivered)
      end
      event_row('member_added', parameters: { 'user_name' => 'Mia Neu' }, created_at: 2.hours.ago)
      newest = event_row('ticket_created', secondary: ticket, parameters: { 'ticket_title' => ticket.title }, created_at: 1.hour.ago)

      doc = lane(newest)
      found = lines(doc)

      expect(doc.at_css('turbo-frame#ticket_display_frame').text).to include('Login bricht ab')
      expect(found.size).to eq(2)
      expect(found[0]).to include('Kai Kollege', 'Login bricht ab')
      expect(found[1]).to include('Kai Kollege', I18n.t('views.organisations.notifications.pane.event_card.member_added.what'), 'Mia Neu')
      expect(found.join).not_to include(I18n.t('views.organisations.notifications.event_short.ticket_commented'))
    end
  end

  # An action on the open row swaps the head's buttons and nothing else of the lane: the
  # frame of a note would load again, and a draft in it would be lost.
  describe 'an action on the open row' do
    def stream_patch(path, open:)
      referer = "http://www.example.com#{organisation_notifications_path(organisation, state_filters: %w[read unread], notification: open.id)}"
      patch path, headers: { 'Accept' => 'text/vnd.turbo-stream.html', 'Referer' => referer }
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    def pills_of(doc)
      stream = doc.at_css("turbo-stream[action='replace'][target='inbox_pane_status_pills']")
      stream && Nokogiri::HTML.fragment(stream.at_css('template').inner_html)
    end

    it 'swaps the head of an open note row to its new state and does not replace the lane' do
      row = note_row

      doc = stream_patch(mark_read_organisation_notification_path(organisation, row), open: row)

      pills = pills_of(doc)
      expect(pills.css('button').map { |button| button.text.squish }).to eq([words(:mark_unread), words(:archive)])
      expect(pills.at_css('a.inbox-lane-actions__open')['href']).to eq(note_page)
      expect(doc.css("turbo-stream[target='ticket_pane'], turbo-stream[target='ticket_display_frame']")).to be_empty
      expect(row.reload).to be_state_read
    end

    it 'swaps the head of an open card row and does not replace the lane' do
      row = event_row('member_added', parameters: { 'user_name' => 'Mia Neu' })

      doc = stream_patch(archive_organisation_notification_path(organisation, row), open: row)

      pills = pills_of(doc)
      expect(pills.css('button').map { |button| button.text.squish }).to eq([words(:unarchive)])
      expect(pills.at_css('a')).to be_nil
      expect(doc.css("turbo-stream[target='ticket_pane']")).to be_empty
    end

    # Review round 5 (finding 8): the head of an open conversation, drawn again after an action
    # on its row, keeps its way to the conversation (lane_kind_for_head resolves the kind
    # through the read rule), as it does above the organisations.
    it 'swaps the head of an open conversation row with its way to the conversation' do
      row, conversation = conversation_notification_row(organisation: organisation, recipient: user, author: colleague)

      doc = stream_patch(mark_read_organisation_notification_path(organisation, row), open: row)

      pills = pills_of(doc)
      expect(pills.css('button').map { |button| button.text.squish }).to eq([words(:mark_unread), words(:archive)])
      expect(pills.at_css('a.inbox-lane-actions__open')['href']).to eq(organisation_conversation_path(organisation, conversation))
      expect(doc.css("turbo-stream[target='ticket_pane'], turbo-stream[target='ticket_display_frame']")).to be_empty
    end

    it 'leaves the head alone when the acted row is not the open one' do
      open_row = note_row
      other = event_row('member_added', parameters: { 'user_name' => 'Mia Neu' })
      other.update!(notifiable: ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation, name: 'Lager') })

      doc = stream_patch(mark_read_organisation_notification_path(organisation, other), open: open_row)

      expect(doc.at_css("turbo-stream[target='inbox_master_list']")).to be_present
      expect(pills_of(doc)).to be_nil
    end
  end

  # Lea is a member of Nord and of Süd, an organisation nobody ever switched anything on
  # in. A row of Süd is no row of its inbox and leads to the list of the conversations of
  # Süd, as a row of Nord does.
  describe 'a row about a conversation in an organisation nobody switched on' do
    let(:sued) { create(:organisation, name: 'Süd GmbH') }
    let(:stream) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

    before do
      ActsAsTenant.with_tenant(sued) do
        create(:membership, user: user, organisation: sued, role: create(:admin_role, organisation: sued), active: true)
      end
    end

    def missing?(answer)
      answer.at_css('turbo-frame#ticket_pane .inbox-lane-notice__title')&.text ==
        I18n.t('views.organisations.notifications.pane.missing_title')
    end

    def sued_lane(**query)
      get organisation_notifications_path(sued, state_filters: %w[read unread], **query), headers: frame
      expect(response).to have_http_status(:ok)
      Nokogiri::HTML(response.body)
    end

    it 'answers the missing lane for its row, and lists the row nowhere in its inbox' do
      sued_row, sued_conversation = conversation_notification_row(organisation: sued, recipient: user, author: colleague,
                                                                  title: 'Lager Süd')

      expect(missing?(sued_lane(notification: sued_row.id))).to be(true)
      expect_no_trace_of_conversation(response.body, sued_conversation)

      get organisation_notifications_path(sued, state_filters: %w[read unread])
      expect(response).to have_http_status(:ok)
      expect(Nokogiri::HTML(response.body).at_css("[data-notification-id='#{sued_row.id}']")).to be_nil
      # The full page links the list of the conversations in its sidebar, so only the
      # conversation itself is asked for here.
      expect(response.body).not_to include(sued_conversation.title)
      expect(response.body).not_to include(sued_conversation.id)
    end

    it 'answers the row redraw, and leads its row to the list of the conversations' do
      sued_row, = conversation_notification_row(organisation: sued, recipient: user, author: colleague, title: 'Lager Süd')
      expect(ActsAsTenant.with_tenant(sued) { Notification.exists?(sued_row.id) }).to be(true)

      get row_organisation_notification_path(sued, sued_row), headers: stream
      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq('text/vnd.turbo-stream.html')

      get open_organisation_notification_path(sued, sued_row)
      expect(response).to have_http_status(:see_other)
      expect(response.location).to end_with(organisation_conversations_path(sued, conversation: sued_row.notifiable_id))
    end

    it 'leads a page that names ?conversation= or ?new=conversation to the list of the conversations' do
      _row, sued_conversation = conversation_notification_row(organisation: sued, recipient: colleague, author: user,
                                                              title: 'Lager Süd')

      get organisation_notifications_path(sued, state_filters: %w[read unread], conversation: sued_conversation.id)
      expect(response).to have_http_status(:see_other)
      expect(response.location).to end_with(organisation_conversations_path(sued, conversation: sued_conversation.id))
      get organisation_notifications_path(sued, state_filters: %w[read unread], new: 'conversation')
      expect(response).to have_http_status(:see_other)
      expect(response.location).to end_with(organisation_conversations_path(sued, new: 'conversation'))

      expect(missing?(sued_lane(conversation: sued_conversation.id))).to be(true)
      expect(missing?(sued_lane(new: 'conversation'))).to be(true)
    end
  end

  describe 'the actor avatar' do
    it 'is drawn on the row the lane draws again' do
      row = note_row
      redrawn = lane(row).at_css(%(turbo-stream[action="replace"][target="notification_#{row.id}"] template))

      expect(redrawn.at_css('.inbox-row__title')).to be_present
      expect(redrawn.at_css('.neo-user-avatar')).to be_present
    end
  end
end
