# frozen_string_literal: true

require 'rails_helper'

# What:  The ticket writing surface in the browser: opened from the list into the
#        layout-owned turbo-frame#writing_surface, closed by Escape only when nothing
#        changed (otherwise a confirm asks first), closed by a save that shows the new
#        ticket - and KEEPS showing it when another ticket was open before.
# Type:  System spec with headless Chrome (doc/inline_bilder_paket_3_plan.md, P3-E3,
#        2026-08-23).
# Why:   The request spec pins the server side (frames, streams). The protection against
#        losing a half-written description is client-side (neo_writing_surface_controller,
#        form snapshot) and only a real browser can show that Escape on a touched form
#        asks, and that dismissing the question keeps the form standing.
RSpec.describe 'Ticket writing surface', type: :system do
  before { Prosopite.pause }
  after { Prosopite.resume }

  around do |example|
    adapter_was = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :test
    example.run
  ensure
    ActiveJob::Base.queue_adapter = adapter_was
  end

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let!(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation), active: true)
    end
    login_as(user, scope: :user)
  end

  # A click right after a visit can come before the page's scripts run. A link is then a
  # plain visit of the browser, not one into the frame, and a row's click goes nowhere:
  # "keeps showing the new ticket" failed two runs in four on an unchanged main
  # (spec/support/stimulus_helpers.rb).
  # A controller of the body connects after Turbo has started (application.js imports
  # Turbo first).
  def visit_when_ready(path)
    visit path
    wait_for_stimulus('body', 'turbo-cache')
  end

  def open_surface
    visit_when_ready organisation_project_tickets_path(organisation, project)
    find('a[href*="/tickets/new"][data-turbo-frame="writing_surface"]', match: :first).click
    expect(page).to have_css('turbo-frame#writing_surface .writing-surface', wait: 10)
  end

  # SlimSelect appends both lists to the body. Toggle via the arrow so a click
  # cannot land on a moving chip or race the delayed outside-click listener.
  def with_people_picker(field, &block)
    find("#{field} .ss-arrow").click
    within('.ss-content.ss-open-below, .ss-content.ss-open-above', &block)
    find("#{field} .ss-arrow").click
  end

  def unassign(field, person)
    with_people_picker(field) do
      find('.ss-option[aria-selected="true"]', text: person.display_name).click
    end
    expect(page).to have_no_css("#{field} .ss-value-text", text: person.display_name)
  end

  it 'keeps additional subscribers separate as people are assigned and unassigned' do
    anna, ben = ActsAsTenant.with_tenant(organisation) do
      role = user.role_in_organisation(organisation)
      %w[Anna Ben].map do |name|
        person = create(:user, first_name: name)
        create(:membership, user: person, organisation: organisation, role: role)
        person
      end
    end
    open_surface
    fill_in 'ticket_title', with: 'Mit Benachrichtigung'
    subscribers = '#ticket_subscriber_ids + .ss-main'
    assignees = '#ticket_assignee_ids + .ss-main'

    with_people_picker(subscribers) do
      find('.ss-option', text: anna.display_name).click
      find('.ss-option', text: ben.display_name).click
    end
    expect(page).to have_css("#{subscribers} .ss-value-text", count: 2)

    with_people_picker(assignees) { find('.ss-option', text: anna.display_name).click }
    expect(page).to have_no_css("#{subscribers} .ss-value-text", text: anna.display_name)
    expect(page).to have_css("#{subscribers} .ss-value-text", text: ben.display_name)
    with_people_picker(subscribers) do
      expect(page).to have_css('.ss-option', text: ben.display_name)
      expect(page).to have_no_css('.ss-option', text: anna.display_name)
      expect(page).to have_no_css('.ss-option', text: user.display_name)
    end

    unassign(assignees, anna)
    with_people_picker(subscribers) { expect(page).to have_css('.ss-option', text: anna.display_name) }
    expect(page).to have_no_css("#{subscribers} .ss-value-text", text: anna.display_name)
    find('.writing-surface button[type="submit"]').click

    expect(page).to have_no_css('.writing-surface')
    ActsAsTenant.with_tenant(organisation) do
      created = project.tickets.find_by!(title: 'Mit Benachrichtigung')
      expect(created.assignees).to be_empty
      expect(created.notification_subscriptions.following.pluck(:user_id)).to contain_exactly(user.id, ben.id)
    end
  end

  it 'rebuilds an empty list when one of two assignees becomes eligible again' do
    user.notification_settings.update('auto_follow_created' => false)
    colleague = create(:user, first_name: 'Marie')
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: colleague, organisation: organisation, role: user.role_in_organisation(organisation))
    end
    open_surface
    assignees = '#ticket_assignee_ids + .ss-main'
    subscribers = '#ticket_subscriber_ids + .ss-main'
    with_people_picker(assignees) do
      find('.ss-option', text: user.display_name).click
      find('.ss-option', text: colleague.display_name).click
    end
    expect(page).to have_css("#{assignees} .ss-value-text", count: 2)

    with_people_picker(subscribers) do
      expect(page).to have_css('.ss-list', text: I18n.t('stimulus.search.no_results'))
      expect(page).to have_no_css('.ss-option')
    end

    unassign(assignees, user)
    with_people_picker(subscribers) do
      expect(page).to have_no_css('.ss-option', text: colleague.display_name)
      find('.ss-option', text: user.display_name).click
    end

    # An empty title replaces the whole form, including both SlimSelect instances.
    find('.writing-surface button[type="submit"]').click
    expect(page).to have_css('.writing-surface__errors')
    expect(page).to have_css("#{assignees} .ss-value-text", text: colleague.display_name)
    expect(page).to have_css("#{subscribers} .ss-value-text", text: user.display_name)
    unassign(assignees, colleague)
    with_people_picker(subscribers) { expect(page).to have_css('.ss-option', text: colleague.display_name) }
    expect(page).to have_css("#{subscribers} .ss-value-text", text: user.display_name)
  end

  it 'opens from the list, closes on Escape when untouched, asks when touched, and saves' do
    open_surface
    expect(page).to have_css('.writing-surface input[name="ticket[title]"]:focus', wait: 5)

    # Untouched: Escape closes at once, nothing asked.
    find('.writing-surface input[name="ticket[title]"]').send_keys(:escape)
    expect(page).to have_no_css('.writing-surface', wait: 5)

    # Touched: Escape asks; dismissing keeps the form and its text.
    open_surface
    find('.writing-surface input[name="ticket[title]"]').fill_in(with: 'Halb geschrieben')
    dismiss_confirm(I18n.t('views.organisations.tickets.writing_surface.unsaved_changes')) do
      find('.writing-surface input[name="ticket[title]"]').send_keys(:escape)
    end
    expect(page).to have_css('.writing-surface', wait: 5)
    expect(find('.writing-surface input[name="ticket[title]"]').value).to eq('Halb geschrieben')

    # Accepting closes without saving.
    accept_confirm do
      find('.writing-surface input[name="ticket[title]"]').send_keys(:escape)
    end
    expect(page).to have_no_css('.writing-surface', wait: 5)
    expect(ActsAsTenant.with_tenant(organisation) { Ticket.where(title: 'Halb geschrieben').exists? }).to be(false)

    # Saving clears the surface and shows the new ticket in the list and the detail column.
    open_surface
    find('.writing-surface input[name="ticket[title]"]').fill_in(with: 'Gespeichertes Ticket')
    find('.writing-surface button[type="submit"]').click
    expect(page).to have_no_css('.writing-surface', wait: 10)
    expect(page).to have_css('tr[data-ticket-id]', text: 'Gespeichertes Ticket', wait: 10)
    expect(page).to have_css('#ticket_display_frame', text: 'Gespeichertes Ticket', wait: 10)
  end

  # Bug report 23.08.: with a ticket already open, saving a NEW ticket showed the new
  # ticket for a moment and then jumped back to the previously active one.
  it 'keeps showing the new ticket when another ticket was open before' do
    old_ticket = ActsAsTenant.with_tenant(organisation) do
      create(:ticket, project: project, organisation: organisation, creator: user, title: 'Altes Ticket', content: '<div>x</div>')
    end

    visit_when_ready organisation_project_tickets_path(organisation, project)
    # The row's own controller, which may connect after the body's.
    wait_for_stimulus(%(tr[data-ticket-id="#{old_ticket.id}"]), 'list-row')
    find(%(tr[data-ticket-id="#{old_ticket.id}"])).click
    expect(page).to have_css('#ticket_display_frame', text: 'Altes Ticket', wait: 10)

    find('a[href*="/tickets/new"][data-turbo-frame="writing_surface"]', match: :first).click
    expect(page).to have_css('turbo-frame#writing_surface .writing-surface', wait: 10)
    find('.writing-surface input[name="ticket[title]"]').fill_in(with: 'Frisches Ticket')
    find('.writing-surface button[type="submit"]').click

    expect(page).to have_no_css('.writing-surface', wait: 10)
    expect(page).to have_css('#ticket_display_frame', text: 'Frisches Ticket', wait: 10)
    # The jump arrived AFTER the streams: filter_bar_controller re-visited the page
    # (?ticket_id=<old>) 100ms after any successful submit inside turbo-frame#modal.
    # An immediate assertion is vacuously green, so give the stray visit time to land.
    sleep 2
    expect(page).to have_css('#ticket_display_frame', text: 'Frisches Ticket')
    expect(page).to have_no_css('#ticket_display_frame', text: 'Altes Ticket')
  end

  it 'opens the surface for editing from the detail view and saves the change' do
    ticket = ActsAsTenant.with_tenant(organisation) do
      create(:ticket, project: project, organisation: organisation, creator: user, title: 'Alter Titel', content: '<div>x</div>')
    end

    visit_when_ready organisation_project_ticket_path(organisation, project, ticket)
    find('a[href*="/edit"][data-turbo-frame="writing_surface"]', match: :first).click
    expect(page).to have_css('turbo-frame#writing_surface .writing-surface', wait: 10)
    expect(find('.writing-surface input[name="ticket[title]"]').value).to eq('Alter Titel')

    find('.writing-surface input[name="ticket[title]"]').fill_in(with: 'Neuer Titel')
    find('.writing-surface button[type="submit"]').click
    expect(page).to have_no_css('.writing-surface', wait: 10)
    expect(page).to have_css('#ticket_display_frame', text: 'Neuer Titel', wait: 10)
    expect(ticket.reload.title).to eq('Neuer Titel')
  end
end
