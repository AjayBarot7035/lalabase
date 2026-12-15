# frozen_string_literal: true

require 'rails_helper'

# What: the projects page in a browser: the pin of a row, the search, the archived tab and the
#       ground the page stands on.
# Why:  the pin is a form in a table cell, inside a frame, answered with three streams (the
#       sidebar, the tabs, the list), and the search reloads that frame while everything else in
#       it leaves it. Whether the click reaches the form, the streams land, the page stays the
#       same document and a name still opens a page is seen only where Turbo runs. What the
#       answers hold, and for whom, is read in spec/requests/organisations/projects_list_spec.rb.
RSpec.describe 'The projects page (System)', type: :system do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:crane) { create(:project, organisation: organisation, name: 'Hafenkran') }
  let(:lighthouse) { create(:project, organisation: organisation, name: 'Leuchtturm') }
  let(:shipyard) { create(:project, organisation: organisation, name: 'Werft') }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation),
                        active: true)
    [crane, lighthouse, shipyard]
    sign_in user
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  # The browser outlives the example: without this every later spec runs on a phone.
  after do
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def row_of(project) = "tr[data-project-row='#{project.id}']"

  def pin_of(project) = find("#{row_of(project)} [data-project-pin]")

  def count_of(tab) = "[data-projects-tab='#{tab}'] .people-pill__count"

  # A mark on the document: it is gone after a page load, so what still carries it is the page
  # the reader was on.
  def mark_document
    page.execute_script('window.projectsPageMark = true')
  end

  def same_document?
    page.evaluate_script('window.projectsPageMark === true')
  end

  it 'pins a project from its row: the row, the count of the tab and the sidebar follow, on the same page' do
    visit organisation_projects_path(organisation)
    expect(page).to have_css("#{row_of(lighthouse)} [data-project-pin='unpinned'][aria-pressed='false']")
    expect(page).to have_css(count_of('pinned'), text: '0')
    mark_document

    pin_of(lighthouse).click

    expect(page).to have_css("#{row_of(lighthouse)} [data-project-pin='pinned'][aria-pressed='true']")
    expect(page).to have_css(count_of('pinned'), text: '1')
    unpin = I18n.t('navigation.unpin_project', locale: :de)
    expect(page).to have_css(%(#sidebar-project-list li[data-project-id="#{lighthouse.id}"] button[aria-label="#{unpin}"]),
                             visible: :all)
    expect(same_document?).to be(true)
    expect(user.reload.sidebar_pins.project_pinned?(organisation, lighthouse.id)).to be(true)

    # The next visit opens with the pinned project on top.
    visit organisation_projects_path(organisation)
    expect(page).to have_css("tr[data-project-row]:first-child#{row_of(lighthouse).delete_prefix('tr')}")
  end

  it 'takes a row out of "Angepinnt" when its pin is released, and says so when none is left' do
    user.sidebar_pins.pin_project!(organisation, shipyard.id)
    visit organisation_projects_path(organisation, show: 'pinned')
    expect(page).to have_css(row_of(shipyard))
    expect(page).to have_no_css(row_of(crane))
    mark_document

    pin_of(shipyard).click

    expect(page).to have_no_css(row_of(shipyard))
    expect(page).to have_css('[data-projects-empty="pinned"]')
    expect(page).to have_css(count_of('pinned'), text: '0')
    expect(page).to have_css('[data-projects-tab="pinned"][aria-selected="true"]')
    expect(same_document?).to be(true)
    expect(page).to have_current_path(/show=pinned/)
  end

  it 'answers the search while typing, keeps the term in the address and the tabs, and a name still opens its project' do
    visit organisation_projects_path(organisation)
    mark_document

    find('.people-tools button[data-fb-search-open-button]').click
    expect(page).to have_css('#projects-search', visible: true)
    find('#projects-search').send_keys('Leucht')

    expect(page).to have_no_css(row_of(crane))
    expect(page).to have_css(row_of(lighthouse))
    expect(page).to have_current_path(/q=Leucht/)
    expect(page).to have_css('#projects-search:focus')
    expect(page).to have_css(count_of('all'), text: '1')
    expect(page).to have_css('[data-projects-tab="pinned"][href*="q=Leucht"]')
    expect(same_document?).to be(true)

    # A pin inside the narrowed list keeps the search.
    pin_of(lighthouse).click
    expect(page).to have_css("#{row_of(lighthouse)} [data-project-pin='pinned']")
    expect(page).to have_no_css(row_of(crane))
    expect(page).to have_css(count_of('pinned'), text: '1')

    # The list is a frame for the search alone: a name leaves it.
    find("#{row_of(lighthouse)} td[data-column='name'] a").click
    expect(page).to have_current_path(organisation_project_path(organisation, lighthouse))
  end

  # The colour of the content area.
  def ground = page.evaluate_script("getComputedStyle(document.querySelector('main')).backgroundColor")

  # How far the content area ends above the lower edge of the window, 0 where it fills it.
  def ground_missing
    page.evaluate_script("Math.max(0, window.innerHeight - document.querySelector('main').getBoundingClientRect().bottom)")
  end

  # A list of three projects is far shorter than the window: without a height of its own the
  # ground ended under the last row, and the shell's darker tone showed below it.
  it 'stands on the ground of "Personen" and "Alle Meetings", down to the end of the window' do
    visit organisation_people_path(organisation)
    people = ground
    visit organisation_meetings_path(organisation)
    expect(ground).to eq(people)

    visit organisation_projects_path(organisation)
    expect(page).to have_css('[data-projects-table]')
    expect([ground, ground_missing]).to eq([people, 0])
    # It fills the window and no more: a short list does not scroll.
    expect(page.evaluate_script('document.documentElement.scrollHeight - window.innerHeight')).to be <= 0

    visit organisation_projects_path(organisation, show: 'archived')
    expect(page).to have_css('[data-projects-empty="archived"]')
    expect([ground, ground_missing]).to eq([people, 0])
  end

  it 'has the pin right beside the name of its project, its sign on the inset of the rows' do
    visit organisation_projects_path(organisation)

    sign = pin_of(crane).find('i').evaluate_script('(r => [r.left, r.right])(this.getBoundingClientRect())')
    name_left = find("#{row_of(crane)} td[data-column='name'] a").evaluate_script('this.getBoundingClientRect().left')
    row_left = find(row_of(crane)).evaluate_script('this.getBoundingClientRect().left')
    expect(sign.first - row_left).to be_within(1.5).of(12)
    expect(name_left - sign.last).to be_between(4, 24)
  end

  # The way out of the archive, as an account admin walks it: the tab, the question, the project.
  it 'brings an archived project back from the tab "Archiviert"' do
    shipyard.archive!(user)
    visit organisation_projects_path(organisation)
    expect(page).to have_no_css(row_of(shipyard))

    find('[data-projects-tab="archived"]').click
    expect(page).to have_css('[data-projects-tab="archived"][aria-selected="true"]')
    row = find("tr[data-archived-project-row='#{shipyard.id}']")
    accept_confirm(/Werft/) { row.find('td[data-column="restore"] a').click }

    expect(page).to have_current_path(organisation_project_path(organisation, shipyard))
    expect(shipyard.reload).not_to be_archived
  end

  # The plus of the sidebar row "Projekte" is the one way in the sidebar to a new project, so it
  # is shown without a pointer on the row (the globe of the rows beside it shows on hover only).
  it 'shows the plus at the row "Projekte" all the time, at the end of the row, and the plus opens the form' do
    visit organisation_projects_path(organisation)

    row = find(%(#sidebar a.sidebar-row[href="#{organisation_projects_path(organisation_id: organisation.id)}"]))
    plus = find('#sidebar li.sidebar-item--action > a.sidebar-row__action')
    expect(plus.evaluate_script('getComputedStyle(this).opacity')).to eq('1')
    expect(plus.evaluate_script('getComputedStyle(this).pointerEvents')).to eq('auto')
    name_right = row.find('span', text: I18n.t('navigation.projects', locale: :de)).evaluate_script('this.getBoundingClientRect().right')
    plus_box = plus.evaluate_script('(r => [r.left, r.right])(this.getBoundingClientRect())')
    expect(plus_box.first).to be >= name_right
    expect(plus_box.last).to be <= row.evaluate_script('this.getBoundingClientRect().right')

    # No second "Projekte" below the rows: a dashed line, then the projects.
    expect(page).to have_css('#sidebar-project-list hr[data-sidebar-projects-divider]')
    expect(page).to have_no_css('#sidebar-project-list .section-label')
    line = find('#sidebar-project-list hr[data-sidebar-projects-divider]')
    expect(line.evaluate_script('getComputedStyle(this).borderTopStyle')).to eq('dashed')

    plus.click
    expect(page).to have_current_path(new_organisation_project_path(organisation_id: organisation.id))
  end

  # A phone has a projects page of its own behind its bottom bar, and still lands here: after a
  # project was created or deleted, and where a project is closed to the reader.
  it 'fits a phone: the name, the two counts and the pin stand in the width, the hours and the date go' do
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                          deviceScaleFactor: 1, mobile: true)
    visit organisation_projects_path(organisation)

    expect(page).to have_css("#{row_of(crane)} td[data-column='open']", visible: true)
    expect(page).to have_css("#{row_of(crane)} td[data-column='overdue']", visible: true)
    expect(page).to have_css("#{row_of(crane)} td[data-column='last_activity']", visible: :hidden)
    expect(page).to have_css("#{row_of(crane)} td[data-column='unbilled']", visible: :hidden)
    expect(page).to have_css('th [data-projects-sort="activity"]', visible: :hidden)

    box = find('[data-projects-table]').find(:xpath, '..')
    expect(box.evaluate_script('this.scrollWidth - this.clientWidth')).to be <= 0
    pin_of(crane).click
    expect(page).to have_css("#{row_of(crane)} [data-project-pin='pinned']")
  end

  # Four tabs are wider than a phone: the strip scrolls, and the open one stands in view.
  it 'leads a phone from its own projects page to the archived projects, the tab and the way back in view' do
    crane.archive!(user)
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                          deviceScaleFactor: 1, mobile: true)
    visit organisation_mobile_projects_path(organisation)
    find('[data-mobile-projects-archive]').click

    expect(page).to have_current_path(organisation_projects_path(organisation, show: 'archived'))
    width = page.evaluate_script('document.documentElement.clientWidth')
    right_edge = ->(selector) { find(selector).evaluate_script('this.getBoundingClientRect().right') }
    wait_until_still('[data-projects-tab="archived"]')
    expect(right_edge.call('[data-projects-tab="archived"]')).to be <= width
    expect(right_edge.call("tr[data-archived-project-row='#{crane.id}'] td[data-column='restore'] a")).to be <= width
    expect(page).to have_css("tr[data-archived-project-row='#{crane.id}'] td[data-column='archived_at']", visible: :hidden)
  end
end
