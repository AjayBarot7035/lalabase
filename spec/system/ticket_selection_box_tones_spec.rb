# frozen_string_literal: true

require 'rails_helper'

# What: the selection box of the ticket list, measured in a browser with CSS in the light, the
#       dark and the pop theme: a row's box is the quietest at rest, stronger under the pointer,
#       and the head box carries the stronger tone at rest.
# Why:  the rest tone is meant to be the subdued one. It was cream-300, a light sand in Light
#       and Dark, but in Pop the edge dark gray (82 82 82), darker than Pop's cream-500
#       (90 90 90). In Pop, the theme the app renders by default, every box stood almost black
#       at rest and turned lighter under the pointer. Which tone wins is only visible in a
#       browser with the theme switched on. The numbers are printed (MEASURE lines).
RSpec.describe 'The tones of the ticket selection box (System)', type: :system do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let!(:tickets) do
    ActsAsTenant.with_tenant(organisation) do
      create_list(:ticket, 2, project: project, organisation: organisation, creator: user)
    end
  end

  before do
    # CSS on: the tone is what this spec measures.
    driven_by :selenium_chrome_headless_full
    Prosopite.pause
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: create(:admin_role, organisation: organisation),
                          active: true)
    end
    ActsAsTenant.current_tenant = nil
    login_as(user, scope: :user)
  end

  after { Prosopite.resume }

  def hovered_row_css = "tr[data-ticket-id='#{tickets.first.id}']"
  def hovered_box_css = "#{hovered_row_css} .ticket-select-box"
  def resting_box_css = "tr[data-ticket-id='#{tickets.last.id}'] .ticket-select-box"
  def head_box_css = '.ticket-select-box--head'

  def open_list(theme:)
    visit organisation_project_tickets_path(organisation, project)
    expect(page).to have_css(resting_box_css)
    page.execute_script("window.__lbTheme.set('#{theme}')")
    # The boxes ease their edge (views.css, 0.12 s) and surfaces behind them ease their colour:
    # a tone or a surface read during the switch is a frame of the old theme.
    wait_for("the page in the #{theme} theme") { page_at_rest? }
  end

  def page_at_rest?
    page.evaluate_script(<<~JS)
      document.getAnimations()
        .filter((animation) => animation instanceof CSSTransition && animation.playState === 'running').length === 0
    JS
  end

  def tone(selector)
    page.evaluate_script("getComputedStyle(document.querySelector(#{selector.to_json})).borderTopColor")
  end

  def background(selector)
    page.evaluate_script('getComputedStyle(document.querySelector(arguments[0])).backgroundColor', selector)
  end

  def width(selector)
    page.evaluate_script('document.querySelector(arguments[0]).offsetWidth', selector)
  end

  # The colour a box stands on: the first background up its ancestors that is not transparent.
  def surface_behind(selector)
    page.evaluate_script(<<~JS, selector)
      (() => {
        for (let node = document.querySelector(arguments[0]).parentElement; node; node = node.parentElement) {
          const colour = getComputedStyle(node).backgroundColor
          if (colour !== 'rgba(0, 0, 0, 0)' && colour !== 'transparent') return colour
        }
        return 'rgb(255, 255, 255)'
      })()
    JS
  end

  def edge_contrast(selector)
    contrast(tone(selector), surface_behind(selector))
  end

  def linear(channel)
    c = channel / 255
    c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055)**2.4
  end

  def luminance(rgb)
    channels = rgb.scan(/\d+(?:\.\d+)?/).first(3).map { |channel| linear(channel.to_f) }
    channels.zip([0.2126, 0.7152, 0.0722]).sum { |c, w| c * w }
  end

  def contrast(one, other)
    light, dark = [luminance(one), luminance(other)].minmax.reverse
    (light + 0.05) / (dark + 0.05)
  end

  def measure(name, value)
    puts "MEASURE #{name}=#{value}"
  end

  def wait_for(description)
    Timeout.timeout(Capybara.default_max_wait_time) { sleep 0.05 until yield }
  rescue Timeout::Error
    raise "waited in vain for #{description}"
  end

  it 'uses the column picker background for the full selection lane and restores the ticket detail surface' do
    open_list(theme: 'pop')
    lane = '#ticket-index-container .column.content'
    detail_color = background(lane)
    picker_color = background('#column-picker')
    expect(picker_color).not_to eq(detail_color)

    find(hovered_box_css).click
    expect(page).to have_css("#{lane} .ticket-bulk-panel")
    expect(background(lane)).to eq(picker_color)

    find("#{hovered_row_css} .title-column").click
    expect(page).to have_css("#ticket-content-#{tickets.first.id}")
    expect(background(lane)).to eq(detail_color)
  end

  it 'keeps the selection lane compact and leaves the draggable split to individual tickets' do
    open_list(theme: 'pop')
    find(hovered_box_css).click
    expect(page).to have_css('.ticket-bulk-panel')
    expect(page).to have_no_css('.lane-split')

    [1280, 1920].each do |window_width|
      page.driver.browser.manage.window.resize_to(window_width, 900)
      wait_for('the selection lane to settle') { page_at_rest? }
      expect(width('.layout--lane .column.content')).to eq(384)
    end

    page.driver.browser.manage.window.resize_to(1024, 800)
    find('[data-ticket-bulk-panel-target="pickerButton"]').click
    expect(page).to have_css('[data-ticket-bulk-panel-target="pickerMenu"]')
    expect(width('.layout--lane .column.list')).to be >= 320
    lane = find('.layout--lane .column.content')
    expect(page.evaluate_script('arguments[0].scrollWidth <= arguments[0].clientWidth', lane)).to be(true)
    find('[data-ticket-bulk-panel-target="pickerButton"]').click
    find("#{hovered_row_css} .title-column").click
    expect(page).to have_css("#ticket-content-#{tickets.first.id}")
    expect(page).to have_css('.lane-split')
  end

  # The last untick shuts the lane and leaves the panel in its frame. A ticket opened next
  # used to slide the lane in at the selection width while it loaded, then jump to the split.
  it 'opens a ticket after the last untick in the saved split, never at the selection width' do
    open_list(theme: 'pop')
    find(hovered_box_css).click
    expect(page).to have_css('.ticket-bulk-panel')
    find(hovered_box_css).click
    expect(page).to have_css('.layout--lane.hide-content .ticket-bulk-panel', visible: :all)

    page.execute_script(<<~JS, "#ticket-content-#{tickets.first.id}")
      const grid = document.querySelector('.layout--lane')
      const arrived = arguments[0]
      window.__fixedLaneSamples = []
      const sample = () => {
        window.__fixedLaneSamples.push(getComputedStyle(grid).getPropertyValue('--fixed-lane-width').trim())
        if (!document.querySelector(arrived)) requestAnimationFrame(sample)
      }
      document.addEventListener('click', () => requestAnimationFrame(sample), { capture: true, once: true })
    JS
    find("#{hovered_row_css} .title-column").click
    expect(page).to have_css("#ticket-content-#{tickets.first.id}")

    samples = page.evaluate_script('window.__fixedLaneSamples')
    expect(samples).not_to be_empty
    expect(samples.uniq).to eq([''])
  end

  # A new address lets the selection lapse (D14) and leaves the panel standing with a count
  # of zero. It is still the panel, so it keeps its width and the split stays without a handle.
  it 'keeps the panel at its width when the selection lapses under a new address' do
    open_list(theme: 'pop')
    find(hovered_box_css).click
    expect(page).to have_css('.ticket-bulk-panel')
    wait_for('the selection lane to settle') { page_at_rest? }
    expect(width('.layout--lane .column.content')).to eq(384)

    page.execute_script(<<~JS)
      window.history.replaceState({}, "", "?search=changed")
      document.getElementById("tickets_list_frame")
        .dispatchEvent(new CustomEvent("turbo:frame-load", { bubbles: true }))
    JS
    expect(page).to have_css('[data-ticket-selection-target="note"]', visible: true)
    expect(page).to have_css('.ticket-bulk-panel')
    wait_for('the lane after the lapse to settle') { page_at_rest? }
    expect(width('.layout--lane .column.content')).to eq(384)
    expect(page).to have_no_css('.lane-split')
  end

  %w[light dark pop].each do |theme|
    it "keeps a row's box quietest at rest in the #{theme} theme" do
      open_list(theme: theme)
      find(hovered_row_css).hover
      wait_for('the hovered row at rest') { page_at_rest? }

      resting = edge_contrast(resting_box_css)
      hovered = edge_contrast(hovered_box_css)
      head = edge_contrast(head_box_css)

      expect(hovered).to be > resting
      expect(head).to be > resting
      measure("#{theme}_resting", "#{tone(resting_box_css)} #{resting.round(2)}:1")
      measure("#{theme}_hovered", "#{tone(hovered_box_css)} #{hovered.round(2)}:1")
      measure("#{theme}_head", "#{tone(head_box_css)} #{head.round(2)}:1")
    end
  end
end
