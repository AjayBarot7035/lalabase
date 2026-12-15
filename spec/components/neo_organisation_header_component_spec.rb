# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NeoOrganisationHeaderComponent, :ci_guard, type: :component do
  let(:organisation) { build_stubbed(:organisation, name: 'Nordlicht') }
  let(:header) { described_class.new(title: 'Zeiten', badge: '3') }
  let(:tabs) do
    [{ key: :times, label: 'Zeiten', path: '/times' }, { key: :bills, label: 'Abrechnungen', path: '/bills' }]
  end

  before do
    allow(vc_test_controller).to receive_messages(current_organisation: organisation, user_signed_in?: true,
                                                  current_project: nil)
  end

  it 'stacks the title and organisation, keeping the primary action last and visible on phones' do
    render_inline(header) do |head|
      head.with_title_action { 'Neu' }
      head.with_right_content { 'Hilfe' }
    end

    expect(page).to have_css('div.mb-6 .mobile-head-echo > h1 + span', text: '3')
    expect(page).to have_css('p.mobile-head-echo', text: 'Nordlicht')
    expect(page).to have_text(/Hilfe\s*Neu/)
    expect(page).to have_no_css('.mobile-head-echo', text: 'Neu')
    expect(page).to have_no_css('.page-tabs')
  end

  it 'keeps the plain title spacing when there is only one available area' do
    render_inline(header) { |head| head.with_area_tabs(tabs: tabs.take(1), active: :times, aria_label: 'Zeit') }

    expect(page).to have_css('div.mb-6.mobile-head-echo h1', text: 'Zeiten')
    expect(page).to have_no_css('nav, .area-header')
  end

  it 'keeps the area tabs with the title and leaves the current page to the breadcrumb on subpages' do
    render_inline(header) do |head|
      head.with_area_tabs(tabs: tabs, active: :times, aria_label: 'Zeit', below_tab: true)
    end

    expect(page).to have_css('.organisation-header.area-header > nav.page-tabs[aria-label="Zeit"] a[aria-current="true"]', text: 'Zeiten')
    expect(page).to have_no_css('[aria-current="page"]')
  end

  # On desktop the tabs' divider lines up with the sidebar switcher, so the title gives up
  # its gap there; on a phone the tabs keep 14 px below the title.
  it 'drops the title gap from lg on beside the organisation sidebar, for tabs and filters alike' do
    render_inline(header) { |head| head.with_area_tabs(tabs: tabs, active: :times, aria_label: 'Zeit') }
    expect(page).to have_css('.area-header > div[class~="mb-3.5"][class~="lg:mb-0"] h1', text: 'Zeiten')
    expect(page).to have_css('.area-header > nav a[aria-current="page"]', text: 'Zeiten')

    render_inline(described_class.new(title: 'Meetings')) do |head|
      head.with_filter_bar(smart_folders: [], url: '/meetings', frame_id: 'results', organisation: organisation,
                           i18n_scope: 'views.organisations.meetings.index', all_items_label: 'Alle Meetings',
                           smart_folder_context_type: 'Meeting', smart_folder_return_to: 'meetings')
    end
    expect(page).to have_css('.organisation-header > div[class~="mb-6"][class~="lg:mb-0"] h1', text: 'Meetings')
  end

  it 'uses the account subtitle and keeps the normal gap when there is no organisation sidebar' do
    allow(vc_test_controller).to receive(:current_organisation).and_return(nil)
    render_inline(described_class.new(title: 'Konto', subtitle: 'Ada')) do |head|
      head.with_area_tabs(tabs: tabs, active: :times, aria_label: 'Konto')
    end

    expect(page).to have_css('.area-header > div[class~="mb-3.5"] p', text: 'Ada')
    expect(page).to have_no_css('.organisation-header, [class~="lg:mb-0"]')
  end

  # A list above the organisations (all_*) has no organisation and still lines up its bar.
  it 'marks a list without an organisation as a global header and leaves the gap to the bar' do
    allow(vc_test_controller).to receive(:current_organisation).and_return(nil)
    render_inline(described_class.new(title: 'Personen')) { |head| head.with_list_tabs { 'Alle' } }

    expect(page).to have_css('.page-header.global-header.list-header > .people-head + .list-tab-bar', text: 'Alle')
    expect(page).to have_no_css('.organisation-header, .people-head [class~="mb-6"], .people-head [class~="mb-3.5"]')
  end

  it 'supplies the list bar around the tabs and search' do
    render_inline(header) { |head| head.with_list_tabs(search: true) { 'Offen' } }

    expect(page).to have_css('.organisation-header > .people-head + .page-tabs.list-tab-bar.filter-bar', text: 'Offen')
  end

  it 'renders the filter bar with its own view tool' do
    render_inline(header) do |head|
      head.with_filter_bar(smart_folders: [], url: '/meetings', frame_id: 'results', organisation: organisation,
                           i18n_scope: 'views.organisations.meetings.index', all_items_label: 'Alle Meetings',
                           smart_folder_context_type: 'Meeting', smart_folder_return_to: 'meetings') do |bar|
        bar.with_view_tool { 'Spalten' }
      end
    end

    expect(page).to have_css('.organisation-header > .page-tabs[data-controller="filter-bar"] [data-fb-tabrow]', text: 'Spalten')
  end

  it 'rejects competing navigation rows' do
    expect do
      render_inline(header) do |head|
        head.with_area_tabs(tabs: tabs, active: :times, aria_label: 'Zeit')
        head.with_list_tabs { 'Offen' }
      end
    end.to raise_error(ArgumentError, /only one/)
  end

  it 'does not accept per-page spacing' do
    expect { described_class.new(title: 'Zeiten', margin_bottom: 'mb-2') }.to raise_error(ArgumentError, /margin_bottom/)
  end
end
