# frozen_string_literal: true

require 'rails_helper'

# What:  conversations are there in every organisation. An organisation made as the
#        factory makes one, which nobody ever touched, has every door of them: the sidebar
#        row and the phone's "Mehr" row, the list, the page of a conversation its member
#        reads, the way from a row of the inbox and from the open address of a row, the list
#        above the organisations, the start of a guest, the handover on the members page,
#        the mail setting on the settings page, the row of a request to hand over and the
#        kind icons of the inbox rows.
# Why:   conversations used to hang on a switch per organisation, off until somebody
#        turned it on. The switch is gone; nothing may still read an organisation as off.
# How:   requests of signed-in people in organisations made by the factory, the markup
#        read for links and words. Who reads a conversation stays the read rule
#        (Conversation.visible_to); its own specs hold that.
RSpec.describe 'Conversations in every organisation', :ci_guard, type: :request do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:second_organisation) { create(:organisation, name: 'Süd GmbH') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }

  let!(:ada) { person('Ada', 'Admin', admin_role) }
  let!(:ben) { person('Ben', 'Berg', member_role) }

  let!(:conversation) do
    in_org do
      result = Actors::StartConversation.call(
        organisation: organisation, current_user: ada,
        params: { title: 'Angebot Sommerfest', body: 'Bitte einmal lesen.', recipient_ids: [ben.id] }
      )
      raise result.errors.to_s unless result.success?

      result.resource
    end
  end

  before { Prosopite.pause } # the layouts repeat reads that are not this page's
  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role, org: organisation)
    user = create(:user, first_name: first_name, last_name: last_name)
    in_org(org) { create(:membership, user: user, organisation: org, role: role, active: true) }
    user
  end

  def membership_of(user) = in_org { Membership.find_by!(user_id: user.id, organisation_id: organisation.id) }
  def row_of(user) = in_org { Notification.where(recipient_id: user.id, notifiable_type: 'Conversation').sole }
  def html = Nokogiri::HTML5(response.body)
  def list_path(**lane) = organisation_conversations_path(organisation, **lane)

  it 'draws the sidebar row of the conversations and the row on the phone\'s "Mehr" page' do
    sign_in ben

    get organisation_notifications_path(organisation, state_filters: %w[read unread])
    expect(response).to have_http_status(:ok)
    expect(html.at_css(%(#sidebar a[href="#{list_path}"]))).to be_present

    get organisation_mobile_more_path(organisation)
    expect(response).to have_http_status(:ok)
    expect(html.at_css(%(.mobile-menu-list a[href="#{list_path}"]))).to be_present
  end

  it 'opens the list of the conversations and a conversation the member reads' do
    sign_in ben

    get list_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Angebot Sommerfest')

    get organisation_conversation_path(organisation, conversation)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Bitte einmal lesen.')
  end

  it 'leads the row of a conversation from the inbox and from its open address to the conversation' do
    sign_in ben
    row = row_of(ben)
    in_the_list = list_path(conversation: conversation.id)

    get organisation_notifications_path(organisation, notification: row.id)
    expect(response).to redirect_to(in_the_list)

    get open_organisation_notification_path(organisation, row)
    expect(response).to redirect_to(in_the_list)

    get row_organisation_notification_path(organisation, row, format: :turbo_stream)
    expect(response).to have_http_status(:ok)
  end

  it 'opens the list above the organisations for a person with two organisations, and names it in their sidebar',
     :real_transactions do
    in_org(second_organisation) do
      create(:membership, user: ben, organisation: second_organisation,
                          role: create(:role, organisation: second_organisation), active: true)
    end
    sign_in ben

    get all_conversations_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('Angebot Sommerfest')

    get all_inboxes_path
    expect(response).to have_http_status(:ok)
    expect(html.at_css(%(#all_inboxes_nav a[href="#{all_conversations_path}"]))).to be_present
  end

  it 'starts a guest at the list of the conversations' do
    gus = person('Gus', 'Gast', Role.guest_for(organisation))
    sign_in gus

    get organisation_root_path(organisation)
    expect(response).to redirect_to(list_path)
  end

  it 'asks an account admin on the members page to have a member hand over, and offers "Um Übergabe bitten"' do
    sign_in ada

    get organisation_memberships_path(organisation, membership_id: membership_of(ben).id)
    expect(response).to have_http_status(:ok)
    sentence = I18n.t('member_management.handover_first', name: ben.full_name)
    expect(html.css('.members-panel [data-handover-first]').map { |line| line.text.strip }).to eq([sentence])
    door = organisation_membership_handover_request_path(organisation, membership_of(ben))
    expect(html.at_css(%(#membership_#{membership_of(ben).id} form[action="#{door}"]))).to be_present
    expect(response.body).to include(I18n.t('member_management.request_handover'))
  end

  it 'asks for the mail about new messages on the page of the notification settings' do
    sign_in ben

    get preferences_organisation_notifications_path(organisation)
    expect(response).to have_http_status(:ok)
    expect(html.at_css('[data-testid="conversation-mail-choices"]')).to be_present
  end

  it 'words a request to hand over as one, leads it to the handover list, and shows who asked' do
    result = Actors::RequestConversationHandover.call(membership: membership_of(ben), current_user: ada)
    raise result.errors.to_s unless result.success?

    request = in_org { Notification.where(recipient_id: ben.id, notifiable_type: 'Organisation').sole }
    sign_in ben

    get organisation_notifications_path(organisation, state_filters: %w[read unread])
    expect(response).to have_http_status(:ok)
    listed = html.at_css(%(.inbox-row[data-notification-id="#{request.id}"]))
    words = I18n.t('views.organisations.notifications.handover_request')
    expect(listed.at_css('.inbox-row__meta-text').text.squish).to eq(words)
    expect(listed.at_css('.inbox-row__link')['aria-label']).to include("Ada Admin #{words}")
    expect(listed.at_css('.neo-user-avatar[title="Ada Admin"]')).to be_present

    get open_organisation_notification_path(organisation, request)
    target = URI(response.location)
    expect(target.path).to eq(list_path)
    expect(Rack::Utils.parse_query(target.query)).to include('handover' => '1')
  end
end
