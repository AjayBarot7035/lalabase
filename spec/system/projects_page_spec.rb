# frozen_string_literal: true

require 'rails_helper'

# What: the projects page in a browser: the pin of a row and the search.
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
    find("#{row_of(lighthouse)} td:first-child a").click
    expect(page).to have_current_path(organisation_project_path(organisation, lighthouse))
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
    pin_right = pin_of(crane).evaluate_script('this.getBoundingClientRect().right')
    expect(pin_right).to be <= page.evaluate_script('document.documentElement.clientWidth')

    pin_of(crane).click
    expect(page).to have_css("#{row_of(crane)} [data-project-pin='pinned']")
  end
end
