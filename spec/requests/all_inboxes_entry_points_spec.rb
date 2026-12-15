# frozen_string_literal: true

require 'rails_helper'

# What: the ways to the inbox above the organisations (GET /inbox): a row in the
#       organisation switcher, an entry in the account list (the cockpit's sidebar
#       and the account layer),
#       and a row on the phone's "Mehr" page.
# Why:  until S2 the page was reached only by typing its address. Each way shows
#       for a person with two or more organisations and for nobody else (the route
#       sends a person with one to the inbox of that one). Every check that a way
#       is absent first proves the page around it rendered.
RSpec.describe 'Ways to the inbox above the organisations', :real_transactions, type: :request do
  let(:user) { create(:user) }
  let(:north) { create(:organisation, name: 'Nordwind GmbH') }
  let(:south) { create(:organisation, name: 'Suedhang AG') }

  def join(org)
    ActsAsTenant.with_tenant(org) do
      create(:membership, user: user, organisation: org, role: create(:admin_role, organisation: org), active: true)
    end
  end

  def unread_in(org)
    ActsAsTenant.with_tenant(org) do
      create(:notification, recipient: user, organisation: org, project: nil,
                            event_type: 'mention', channel: 'in_app', state: :delivered)
    end
  end

  def doc_of(path)
    get path
    expect(response).to have_http_status(:ok), response.location.to_s
    Nokogiri::HTML5(response.body)
  end

  def inbox_links(doc)
    doc.css("a[href='#{all_inboxes_path}']")
  end

  def follow(link)
    get link['href']
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML5(response.body).at_css('[data-all-inboxes]')).to be_present
  end

  before do
    join(north)
    sign_in user
    Prosopite.pause # the pages below have known N+1 in their own render paths
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  context 'with two organisations' do
    before do
      join(south)
      unread_in(north)
    end

    # Navigation plan D7: the switcher's own row went; "Alle Organisationen" leads to the
    # inbox above the organisations instead (level_home_path).
    it 'has no row of its own in the switcher; "Alle Organisationen" leads to the page' do
      doc = doc_of(organisation_notifications_path(north, state_filters: %w[read unread]))

      expect(doc.at_css('[data-sidebar-header] details ul')).to be_present
      expect(doc.at_css('[data-all-inboxes-entry="switcher"]')).to be_nil
      row = doc.at_css('[data-level-entry="switcher"]')
      expect(row['href']).to eq(all_inboxes_path)
      expect(row.text.squish).to start_with(I18n.t('navigation.all_organisations'))
      follow(row)
    end

    it 'has a row in the sidebar of the level on the cockpit' do
      doc = doc_of(select_organisation_path)

      entry = doc.at_css("[data-all-inboxes-nav] a[href='#{all_inboxes_path}']")
      expect(entry).to be_present
      expect(entry.text.squish).to include(I18n.t('navigation.all_inboxes'))
      follow(entry)
    end

    %w[stacked rows_compact rows_detailed].each do |layout|
      it "keeps one heading and just the sidebar link in the #{layout} layout" do
        user.preference_store.update('cockpit_layout' => layout)
        doc = doc_of(select_organisation_path)

        expect(doc.css('main h1').map { |heading| heading.text.squish }).to eq([I18n.t('views.organisations.select.cockpit.title')])
        expect(doc.at_css('main [data-action="click->cockpit-settings-modal#open"]')).to be_present
        expect(doc.at_css("main a[href='#{all_inboxes_path}']")).to be_nil
        expect(doc.at_css("[data-all-inboxes-nav] a[href='#{all_inboxes_path}']")).to be_present
      end
    end

    it 'has a row on the phone\'s "Mehr" page' do
      doc = doc_of(organisation_mobile_more_path(north))

      row = doc.at_css('[data-all-inboxes-entry="mobile"]')
      expect(row).to be_present
      follow(row)
    end
  end

  context 'with one organisation' do
    before { unread_in(north) }

    it 'has no row in the switcher' do
      doc = doc_of(organisation_notifications_path(north, state_filters: %w[read unread]))

      expect(doc.at_css('[data-controller~="details-autoclose"], nav')).to be_present
      expect(doc.at_css('[data-all-inboxes-entry="switcher"]')).to be_nil
      expect(doc.at_css('[data-level-entry="switcher"]')['href']).to eq(select_organisation_path)
      expect(inbox_links(doc)).to be_empty
    end

    it 'has no row in the sidebar of the level, no entry in the account list and no link at the cockpit' do
      doc = doc_of(select_organisation_path)

      expect(doc.at_css('[data-all-inboxes-nav]')).to be_present
      expect(doc.at_css('[data-account-nav-list]')).to be_present
      expect(doc.at_css('main h1').text.squish).to eq(I18n.t('views.organisations.select.cockpit.title'))
      expect(inbox_links(doc)).to be_empty
    end

    it 'has no row on the phone\'s "Mehr" page' do
      doc = doc_of(organisation_mobile_more_path(north))

      expect(doc.at_css('.mobile-person')).to be_present
      expect(doc.at_css('[data-all-inboxes-entry="mobile"]')).to be_nil
    end
  end
end
