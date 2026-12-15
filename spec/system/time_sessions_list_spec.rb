# frozen_string_literal: true

require 'rails_helper'

# Regression guard: the chevron button of the ticket groups must expand/collapse
# the sessions. Previously the blanket button guard in
# ticket_group_controller#toggle blocked its own chevron — only the row click
# worked, the button with aria-label had no effect.
RSpec.describe 'Zeiten-Index Ticket-Gruppen', type: :system do
  before { Prosopite.pause }
  after  { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:user) { create(:user) }

  let!(:membership) do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: admin_role, active: true)
    end
  end

  let(:project) do
    ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) }
  end

  let!(:time_session) do
    ActsAsTenant.with_tenant(organisation) do
      create(:time_session, organisation: organisation, project: project, ticket: nil,
                            creator: user, duration: 45, description: 'Chevron-Spec Eintrag')
    end
  end

  before do
    ActsAsTenant.current_tenant = organisation
    sign_in user
  end

  # The chevron answers only once ticket-group has connected. On a cold browser the
  # click right after the visit came first, and the sessions stayed shut: alone, the
  # first example failed every run (spec/support/stimulus_helpers.rb).
  def visit_list(path)
    visit path
    wait_for_stimulus('[data-controller="ticket-group"]', 'ticket-group')
  end

  def background(selector)
    page.evaluate_script('getComputedStyle(arguments[0]).backgroundColor', find(selector, match: :first))
  end

  it 'uses the meetings list surface and the column picker tint for the filters and assignment lane' do
    create(:meeting, organisation: organisation, project: project, creator: user)
    visit organisation_project_meetings_path(organisation, project)
    wait_for_stimulus('[data-controller~="column-picker"]', 'column-picker')
    find('[data-column-picker-trigger]').click
    list_color = background('main')
    picker_color = background('#column-picker')
    expect(list_color).not_to eq(picker_color)

    visit_list organisation_time_sessions_path(organisation, date_range: 'all')
    expect(background('main')).to eq(list_color)
    expect(background('.time-filters')).to eq(picker_color)
    find('#time_sessions_table .group-checkbox').click
    expect(background('#bulk-action-bar')).to eq(picker_color)

    visit organisation_time_session_groups_path(organisation)
    expect(background('main')).to eq(list_color)
    expect(background('.time-filters')).to eq(picker_color)
  end

  it 'keeps the title, filters and expanded bookings beside the lane on a small desktop' do
    page.driver.browser.manage.window.resize_to(1024, 800)
    visit_list organisation_time_sessions_path(organisation, date_range: 'all', show_creator: '1', expand_all: '1')
    find('#time_sessions_table .group-checkbox').click
    expect(page).to have_css('#bulk-action-bar [data-time-session-bulk-target="selectionTotal"]', text: '00:45')

    layout = page.evaluate_async_script(<<~JS)
      const done = arguments[0]
      const grid = document.querySelector('.time-list-layout')
      const panel = document.querySelector('#bulk-action-bar')
      const list = document.querySelector('#time_sessions_list_frame')
      Promise.allSettled(grid.getAnimations().map(animation => animation.finished)).then(() => {
        const lane = panel.getBoundingClientRect()
        const filters = document.querySelector('.time-filters').getBoundingClientRect()
        done({
          besideHeader: lane.top <= document.querySelector('main h1').getBoundingClientRect().top,
          besideList: lane.left > filters.right && lane.left > list.getBoundingClientRect().right,
          fits: list.scrollWidth <= list.clientWidth && panel.scrollWidth <= panel.clientWidth,
          visible: lane.bottom <= window.innerHeight && lane.right <= window.innerWidth
        })
      })
    JS
    expect(layout).to eq('besideHeader' => true, 'besideList' => true, 'fits' => true, 'visible' => true)

    find('#time_sessions_table [data-time-session-bulk-target="checkbox"]').click
    expect(page).to have_no_css('#bulk-action-bar')
    expect(page).to have_no_css('#time_sessions_table input:checked')
  end

  it 'can collapse and dismiss the assignment sheet on a narrow phone' do
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 320, height: 568, deviceScaleFactor: 1, mobile: true)
    visit_list organisation_time_sessions_path(organisation, viewport: 'mobile', date_range: 'all')
    find('.group-checkbox').click
    expect(page).to have_css('#bulk-action-bar [data-time-session-bulk-target="selectionTotal"]', text: '00:45')

    find('[data-time-session-bulk-target="minimizeButton"]').click
    expect(page).to have_no_css('[data-time-session-bulk-target="formContent"]')
    expect(page).to have_css('.group-checkbox:checked')
    find('[data-time-session-bulk-target="maximizeButton"]').click
    expect(page).to have_css('[data-time-session-bulk-target="submitButton"]')
    find('#bulk-action-bar button[aria-label][data-action$="cancelBulkAssignment"]').click
    expect(page).to have_no_css('#bulk-action-bar')
    expect(page).to have_no_css('.group-checkbox:checked', visible: :all)
  ensure
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
  end

  # A sheet folded and then closed must not open folded for the next selection: the fold
  # belongs to one selection, and an empty one unfolds it (updateUI).
  it 'opens the sheet unfolded again after it was folded and closed' do
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 320, height: 568, deviceScaleFactor: 1, mobile: true)
    visit_list organisation_time_sessions_path(organisation, viewport: 'mobile', date_range: 'all')
    find('.group-checkbox').click
    find('[data-time-session-bulk-target="minimizeButton"]').click
    expect(page).to have_no_css('[data-time-session-bulk-target="formContent"]')
    find('#bulk-action-bar button[aria-label][data-action$="cancelBulkAssignment"]').click
    expect(page).to have_no_css('#bulk-action-bar')

    find('.group-checkbox').click
    expect(page).to have_css('[data-time-session-bulk-target="formContent"]')
    expect(page).to have_css('[data-time-session-bulk-target="minimizeButton"]')
    expect(page).to have_no_css('[data-time-session-bulk-target="maximizeButton"]')
  ensure
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
  end

  # updateUI is the one writer of the ticks, the row tint, the group boxes and the month box:
  # the month box and a booking dropped from the lane no longer set any of them by hand.
  it 'ticks the page through the month box and unticks a dropped booking in every copy' do
    second = ActsAsTenant.with_tenant(organisation) do
      create(:time_session, organisation: organisation, project: project, ticket: nil,
                            creator: user, duration: 30, description: 'Zweiter Eintrag')
    end
    boxes = ->(session) { all("input[data-time-session-bulk-target='checkbox'][value='#{session.id}']", visible: :all) }
    master = '[data-time-session-bulk-target="masterCheckbox"]'
    visit_list organisation_time_sessions_path(organisation, date_range: 'all', expand_all: '1')

    find(master).click
    expect(page).to have_css('#bulk-action-bar [data-time-session-bulk-target="selectionTotal"]', text: '01:15')
    expect(page).to have_css('#time_sessions_table [data-time-session-bulk-row][data-selected="true"]', count: 2)
    expect(page).to have_no_css('#time_sessions_table .group-checkbox:not(:checked)')

    find("#bulk-action-bar [data-action='click->time-session-bulk#deselect'][data-time-session-id='#{time_session.id}']").click
    expect(page).to have_css('#bulk-action-bar [data-time-session-bulk-target="selectionTotal"]', text: '00:30')
    expect(boxes.call(time_session).map(&:checked?)).to all(be(false)).and(be_present)
    expect(boxes.call(second).map(&:checked?)).to all(be(true)).and(be_present)
    expect(page).to have_no_css("#time_sessions_table #time_session_#{time_session.id}[data-selected]")
    expect(page).to have_css("#time_sessions_table #time_session_#{second.id}[data-selected='true']")
    group = find("#time_sessions_table #time_session_#{time_session.id}").ancestor('[data-time-session-bulk-group]')
    expect(group).to have_no_css('.group-checkbox:checked', visible: :all)
    expect(page.evaluate_script("document.querySelector('#{master}').indeterminate")).to be(true)
  end

  it 'keeps the selection while searching and assigns the time from the lane' do
    previous = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true
    billing = create(:time_session_group, organisation: organisation, name: 'Kundenportal')
    visit_list organisation_time_sessions_path(organisation, date_range: 'all')
    find('#time_sessions_table .group-checkbox').click
    find('#bulk-action-bar label', text: billing.name).click
    fill_in 'searchInput', with: 'Keine passende Zeit'
    expect(page).to have_css('#time_search_hits[data-search-hits="0"]')
    expect(page).to have_css('#bulk-action-bar', text: 'Chevron-Spec Eintrag')
    find('[data-time-session-bulk-target="submitButton"]:enabled').click
    expect(page).to have_no_css('#bulk-action-bar')
    expect(time_session.reload.time_session_group).to eq(billing)
  ensure
    ActionController::Base.allow_forgery_protection = previous
  end

  it 'klappt die Sessions über den Chevron-Button auf und wieder zu' do
    visit_list organisation_time_sessions_path(organisation, project_id_filter: project.id, date_range: 'all')

    group = find('[data-controller="ticket-group"]', match: :first)
    sessions = group.find('[data-ticket-group-target="sessions"]', visible: :all)
    expect(sessions[:class]).to include('hidden')

    chevron_button = group.find('button[aria-label]', visible: :all)

    chevron_button.click
    expect(group).to have_css('[data-ticket-group-target="sessions"]:not(.hidden)', visible: :all, wait: 3)

    chevron_button.click
    expect(group).to have_css('[data-ticket-group-target="sessions"].hidden', visible: :all, wait: 3)
  end

  # The JS unit spec pins WHERE an open row is kept; only a browser can show that
  # the controller actually asks. The bulk assignment answers with a redirect, so
  # without this every row the reader opened to decide what to select folds away
  # underneath them.
  it 'laesst eine aufgeklappte Zeile einen Seitenwechsel ueberleben' do
    path = organisation_time_sessions_path(organisation, project_id_filter: project.id, date_range: 'all')
    visit_list path

    group = find('[data-controller="ticket-group"]', match: :first)
    group.find('button[aria-label]', visible: :all).click
    expect(group).to have_css('[data-ticket-group-target="sessions"]:not(.hidden)', visible: :all, wait: 3)

    visit_list path

    expect(page).to have_css('[data-ticket-group-target="sessions"]:not(.hidden)', visible: :all, wait: 3)
  end

  it 'laesst eine wieder zugeklappte Zeile zugeklappt' do
    path = organisation_time_sessions_path(organisation, project_id_filter: project.id, date_range: 'all')
    visit_list path

    button = find('[data-controller="ticket-group"]', match: :first).find('button[aria-label]', visible: :all)
    button.click
    expect(page).to have_css('[data-ticket-group-target="sessions"]:not(.hidden)', visible: :all, wait: 3)
    button.click
    expect(page).to have_css('[data-ticket-group-target="sessions"].hidden', visible: :all, wait: 3)

    visit_list path

    expect(page).to have_css('[data-ticket-group-target="sessions"].hidden', visible: :all, wait: 3)
  end
end
