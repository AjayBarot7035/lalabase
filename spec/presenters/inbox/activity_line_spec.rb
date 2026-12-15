# frozen_string_literal: true

require 'rails_helper'

# The actor of an inbox line is named like everywhere else (User#display_name):
# a member without a name never appears with the login address they hide
# (User::EmailDisplay).
RSpec.describe Inbox::ActivityLine, :ci_guard do
  def line_for(actor)
    described_class.new(instance_double(Notification, actor: actor))
  end

  it 'names the actor by name' do
    expect(line_for(build(:user, first_name: 'Nina', last_name: 'Beispiel')).actor_name).to eq('Nina Beispiel')
  end

  it 'never names a nameless actor by a hidden login address' do
    ghost = build(:user, first_name: nil, last_name: nil, email: 'ghost-login@example.com', email_visibility: 'none')

    expect(line_for(ghost).actor_name).to eq(I18n.t('users.unnamed'))
  end

  it 'names a nameless actor who shows a contact address by that address' do
    ghost = build(:user, first_name: nil, last_name: nil, email: 'ghost-login@example.com',
                         email_visibility: 'contact', contact_email: 'ghost.team@example.com')

    expect(line_for(ghost).actor_name).to eq('ghost.team')
  end

  describe '#short_label' do
    def ticket_line(type, payload = {})
      described_class.new(instance_double(Notification, actor: build(:user, first_name: 'Nina', last_name: 'Beispiel'),
                                                        notifiable_type: 'Ticket', event_type: type, payload: payload))
    end

    { 'ticket_commented' => ['+ Kommentar', '+ Comment'], 'ticket_assigned' => ['dir zugewiesen', 'assigned to you'],
      'ticket_unassigned' => ['hat dich entfernt', 'removed you'], 'ticket_blocker' => ['Blocker gemeldet', 'Blocker reported'],
      'mention' => ['erwähnt dich', 'mentioned you'], 'document_added' => ['+ Dokument', '+ Document'],
      'project_announcement' => %w[Ankündigung Announcement], 'system_message' => ['Systemnachricht', 'System message'] }.each do |type, (de, en)|
      it "words #{type} in both languages" do
        line = ticket_line(type, 'assignment_for_recipient' => true)
        expect(I18n.with_locale(:de) { line.short_label(single: true) }).to eq(de)
        expect(I18n.with_locale(:en) { line.short_label(single: true) }).to eq(en)
      end
    end

    it 'does not address watchers or guess who an older assignment was for' do
      [false, nil].each do |value|
        line = ticket_line('ticket_assigned', 'assignment_for_recipient' => value)
        expect(line.short_label(single: true)).to eq('Zuweisung')
        expect(line.row_sentence(single: true)).to eq('Nina Beispiel hat das Ticket zugewiesen')
      end
      expect(ticket_line('ticket_unassigned').short_label(single: true)).to eq('Zuweisung entfernt')
    end

    it 'shows the historical status label only for a single change and leaves the shared words alone' do
      params = { 'to_status' => 'done', 'to_status_label' => { 'de' => 'Fertig', 'en' => 'Complete' } }
      line = ticket_line('ticket_status_changed', 'parameters' => params)
      expect(line.short_label(single: true)).to eq('Status: Fertig')
      expect(line.row_sentence(single: true)).to eq('Nina Beispiel hat den Status geändert: Fertig')
      expect(line.who_did_what).to eq('Nina Beispiel hat den Status geändert')
      expect(I18n.with_locale(:en) { line.short_label(single: true) }).to eq('Status: Complete')
      expect(line.short_label(single: false)).to eq('Status geändert')
      expect(line.row_sentence(single: false)).not_to include('Fertig')
    end

    it 'never prints internal keys or malformed values' do
      [{ 'to_status' => 'done' }, { 'to_status_label' => [] }, { 'to_status_label' => '  ' }, nil].each do |params|
        expect(ticket_line('ticket_status_changed', 'parameters' => params).short_label(single: true)).to eq('Status geändert')
      end
    end

    it 'tells the affected reader that the ticket was assigned to or taken from them' do
      expect(ticket_line('ticket_assigned', 'assignment_for_recipient' => true).row_sentence(single: true))
        .to eq('Nina Beispiel hat dir das Ticket zugewiesen')
      expect(ticket_line('ticket_unassigned', 'assignment_for_recipient' => true).row_sentence(single: true))
        .to eq('Nina Beispiel hat dir das Ticket abgenommen')
    end

    it "takes the default language's status label when the reader's is missing" do
      line = ticket_line('ticket_status_changed', 'parameters' => { 'to_status_label' => { 'de' => 'Fertig', 'en' => '' } })
      expect(I18n.with_locale(:en) { line.short_label(single: true) }).to eq('Status: Fertig')
    end

    it 'folds field and watcher edits into one general edit, and names a created or moved ticket' do
      %w[custom_attributes_changed subscriber_added subscriber_removed].each do |action|
        expect(ticket_line('system_message', 'action' => action).short_label(single: true)).to eq('Ticket geändert')
      end
      expect(ticket_line('system_message', 'action' => 'created').short_label(single: true)).to eq('Ticket angelegt')
      expect(ticket_line('system_message', 'action' => 'moved').short_label(single: true)).to eq('Ticket verschoben')
    end

    it 'keeps a system message without an actor a system message, whatever its action' do
      line = described_class.new(instance_double(Notification, actor: nil, notifiable_type: 'Ticket',
                                                               event_type: 'system_message', payload: { 'action' => 'created' }))
      expect(line.short_label(single: true)).to eq('Systemnachricht')
    end

    it 'words a bulk change by its own sentence, not the event type' do
      line = ticket_line('tickets_bulk_changed')
      expect(line.short_label(single: true)).to eq('Tickets geändert')
      expect(line.row_sentence(single: true)).to eq('Nina Beispiel hat mehrere Tickets geändert')
    end

    it 'distinguishes a general edit and a priority change from their event types' do
      expect(ticket_line('ticket_status_changed', 'action' => 'updated').short_label(single: true)).to eq('Ticket geändert')
      expect(ticket_line('ticket_blocker', 'action' => 'priority_changed').short_label(single: true)).to eq('Priorität geändert')
      edit = ticket_line('system_message', 'action' => 'description_changed')
      expect(edit.short_label(single: true)).to eq('Beschreibung geändert')
      expect(edit.row_sentence(single: true)).to eq('Nina Beispiel hat die Beschreibung geändert')
    end
  end

  # The time of a line is when the row's latest event happened (happened_at): a row
  # created days ago whose latest event came a moment ago says so, and a row the fanout
  # wrote late (it arrived a moment ago, last_event_at) names the time of its event.
  describe '#time_ago' do
    include ActiveSupport::Testing::TimeHelpers

    def minutes_ago(count)
      I18n.t('views.common.relative_time_ago', time: I18n.t('datetime.distance_in_words.x_minutes', count: count))
    end

    # A row as the database hands it out, unsaved: only its times count here.
    def row_with(**times)
      ActsAsTenant.without_tenant { Notification.new(**times) }
    end

    it 'speaks of the latest event, not of the moment the row was created' do
      freeze_time do
        line = described_class.new(row_with(created_at: 3.days.ago, first_event_at: 3.days.ago,
                                            happened_at: 5.minutes.ago, last_event_at: 5.minutes.ago))

        expect(line.time_ago).to eq(minutes_ago(5))
      end
    end

    it 'speaks of when the latest event happened, not of when it reached the row' do
      freeze_time do
        line = described_class.new(row_with(created_at: 1.minute.ago, first_event_at: 40.minutes.ago,
                                            happened_at: 40.minutes.ago, last_event_at: 1.minute.ago))

        expect(line.time_ago).to eq(minutes_ago(40))
      end
    end

    # A row written before the column: last_event_at was the event's own time then.
    it 'takes last_event_at for a row without happened_at' do
      freeze_time do
        line = described_class.new(row_with(created_at: 3.days.ago, first_event_at: 3.days.ago,
                                            happened_at: nil, last_event_at: 5.minutes.ago))

        expect(line.time_ago).to eq(minutes_ago(5))
      end
    end
  end

  # S4: a notification about a PROJECT reports one of its events, and the line reads what the
  # event is about from the payload the fanout wrote. Nothing but the notification is read.
  describe 'an event on a project' do
    def event_line(action, parameters = {}, notifiable_type: 'Project', event_type: 'project_announcement', actor: build(:user, first_name: 'Kai', last_name: 'Kollege'))
      described_class.new(instance_double(Notification, actor: actor, notifiable_type: notifiable_type, event_type: event_type,
                                                        payload: { 'action' => action, 'parameters' => parameters }))
    end

    it 'words the event by its action where the event card has a text' do
      line = event_line('note_created', { 'note_title' => 'Protokoll Kickoff' }, event_type: 'document_added')

      expect(line.event_words).to eq(I18n.t('views.organisations.notifications.pane.event_card.note_created.what'))
      expect(line.who_did_what).to eq("Kai Kollege #{line.event_words}")
      # The row of the list keeps the words of the event type.
      expect(line.label).to eq(I18n.t('views.organisations.notifications.event_short.document_added'))
    end

    it 'uses the document shortcut for an actual upload while preserving the full sentence' do
      line = event_line('document_created', { 'document_title' => 'Angebot' })
      expect(line.short_label(single: true)).to eq('+ Dokument')
      expect(line.row_sentence(single: true)).to eq('Kai Kollege hat eine Datei hinzugefügt')
    end

    it "words a project's ticket events as the ticket's own, never as an assignment or announcement" do
      created = event_line('ticket_created', { 'ticket_title' => 'Login' }, event_type: 'ticket_assigned')
      expect(created.short_label(single: true)).to eq('Ticket angelegt')
      expect(created.row_sentence(single: true)).to eq('Kai Kollege hat das Ticket angelegt')
      %w[ticket_moved_in ticket_moved_out].each do |action|
        moved = event_line(action, { 'ticket_title' => 'Login' })
        expect(moved.short_label(single: true)).to eq('Ticket verschoben')
        expect(I18n.with_locale(:en) { moved.row_sentence(single: true) }).to eq('Kai Kollege moved the ticket')
      end
    end

    it 'keeps the words of the event type for an action without a text of its own' do
      line = event_line('tickets_bulk_changed', {}, event_type: 'project_announcement')

      expect(line.event_words).to eq(line.label)
    end

    it 'names the event alone without an actor' do
      line = event_line('member_added', { 'user_name' => 'Mia Neu' }, actor: nil)

      expect(line.who_did_what).to eq(I18n.t('views.organisations.notifications.pane.event_card.member_added.what'))
    end

    it 'reads the title of the object: a note, a document, a meeting, a ticket, and nothing else' do
      expect(event_line('note_created', { 'note_title' => 'Protokoll Kickoff' }).object_title).to eq('Protokoll Kickoff')
      expect(event_line('document_created', { 'document_title' => 'Angebot' }).object_title).to eq('Angebot')
      expect(event_line('meeting_deleted', { 'meeting_title' => 'Kickoff' }).object_title).to eq('Kickoff')
      expect(event_line('member_added', { 'user_name' => 'Mia Neu' }).object_title).to be_nil
      expect(event_line('ticket_moved_in', { 'ticket_title' => 'Login bricht ab' }).object_title).to eq('Login bricht ab')
      expect(event_line('chat_created', { 'chat_title' => 'Rueckfragen' }).object_title).to be_nil
    end

    it 'names what the event is about: a title, a member, a ticket' do
      expect(event_line('note_created', { 'note_title' => 'Protokoll Kickoff', 'creator_name' => 'Kai Kollege' }).object_name)
        .to eq('Protokoll Kickoff')
      expect(event_line('member_added', { 'user_name' => 'Mia Neu' }).object_name).to eq('Mia Neu')
      expect(event_line('ticket_moved_in', { 'ticket_title' => 'Login bricht ab' }).object_name).to eq('Login bricht ab')
      expect(event_line('updated', { 'project_name' => 'Portal' }).object_name).to be_nil
      expect(event_line('note_created', { 'note_title' => '' }).object_name).to be_nil
    end

    it 'reads nothing from the payload of a notification that is not about a project' do
      line = event_line('note_created', { 'note_title' => 'Nicht der Titel' }, notifiable_type: 'Ticket', event_type: 'ticket_commented')

      expect(line.object_title).to be_nil
      expect(line.object_name).to be_nil
      expect(line.event_words).to eq(I18n.t('views.organisations.notifications.event_short.ticket_commented'))
    end

    it 'survives a payload without parameters or with parameters that are no hash' do
      bare = described_class.new(instance_double(Notification, actor: nil, notifiable_type: 'Project',
                                                               event_type: 'project_announcement', payload: {}))
      odd = event_line('note_created', ['Protokoll'])

      expect([bare.object_name, bare.object_title, odd.object_name]).to eq([nil, nil, nil])
      expect(bare.event_words).to eq(bare.label)
    end
  end

  # A row about a conversation is worded by its event alone: the line reads no
  # parameter from it and never names the conversation's title.
  describe 'a row about a conversation' do
    it 'words the event and names neither the conversation title nor the conversation' do
      organisation = create(:organisation)
      recipient = create(:user, organisation: organisation)
      author = create(:user, organisation: organisation, first_name: 'Nina', last_name: 'Beispiel')
      row, conversation = conversation_notification_row(organisation: organisation, recipient: recipient,
                                                        author: author, at: 5.minutes.ago)

      expect(row).to be_persisted
      expect(row.notifiable).to eq(conversation)
      expect(conversation.title).to eq('Budget Nord GmbH')

      line = described_class.new(row)
      label = I18n.t('views.organisations.notifications.event_short.conversation_posted')

      expect(line.label).to eq(label)
      expect(line.event_words).to eq(label)
      expect(line.who_did_what).to eq("Nina Beispiel #{label}")
      expect(line.object_title).to be_nil
      expect(line.object_name).to be_nil
      expect(line.icon).to eq('chat-dots')
      expect_no_trace_of_conversation([line.label, line.who_did_what, line.time_ago].join(' '), conversation)
    end
  end
end
