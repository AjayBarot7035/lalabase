# frozen_string_literal: true

require 'rails_helper'

# What:  the Rack::Attack bucket of the writes that send invitations into a conversation
#        (conversation_invitations/user): a start that names addresses
#        (conversation[invite_emails][]), "Erneut einladen" and the address form of the
#        participants panel. They count per signed-in person, in one bucket, and every
#        other request to those paths stays out of it.
# Why:   each of these writes mails up to Conversations::GuestInvitation::MAX_ADDRESSES
#        addresses nobody has confirmed, and every member whose role takes a seat may send
#        them. The bucket of the address (requests/ip, 300 per 5 minutes) alone would let one
#        person mail thousands of addresses an hour from the instance's sender. A bucket per
#        door would give one person three times the mails.
# How:   the discriminator on requests built like the browser's, and the real middleware
#        with Rack::Attack switched on for the limit itself.
RSpec.describe 'The throttle bucket of conversation invitations', :ci_guard, type: :request do
  let(:person) { instance_double(User, id: 'user-1') }
  let(:start_path) { '/org/nord/conversations' }
  let(:resend_path) do
    '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/invitations/7c0f2b0e-4c43-9f5a-2f1c-3c1c9b102b0e/resend'
  end
  let(:invite_path) { '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/invitations' }
  let(:add_member_path) { '/org/nord/conversations/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/participants' }

  def request_to(path, method: 'POST', params: {}, signed_in: true)
    env = Rack::MockRequest.env_for(path, method: method, params: params, 'REMOTE_ADDR' => '192.168.0.1')
    env['warden'] = instance_double(Warden::Proxy, user: signed_in ? person : nil)
    Rack::Attack::Request.new(env)
  end

  def bucket(request) = Rack::Attack.throttles.fetch('conversation_invitations/user').block.call(request)

  def start_params(emails) = { conversation: { body: 'Hallo.', invite_emails: emails } }

  it 'counts a start that invites and a resend in the bucket of the person' do
    aggregate_failures do
      expect(bucket(request_to(start_path, params: start_params(['gast@example.com'])))).to eq('user-1')
      expect(bucket(request_to(resend_path))).to eq('user-1')
      expect(bucket(request_to(resend_path, signed_in: false))).to eq('192.168.0.1')
    end
  end

  # Every POST to the door counts, as for "Erneut einladen": the bucket stands in front of
  # the door, which refuses a form without an address by itself.
  it 'counts an address sent from the participants panel in the same bucket, whatever the form holds' do
    aggregate_failures do
      expect(bucket(request_to(invite_path, params: { invitation: { email: 'gast@example.com' } }))).to eq('user-1')
      expect(bucket(request_to(invite_path))).to eq('user-1')
      expect(bucket(request_to("#{invite_path}/", params: { invitation: { email: '' } }))).to eq('user-1')
      expect(bucket(request_to("#{invite_path}.turbo_stream"))).to eq('user-1')
      expect(bucket(request_to(invite_path, signed_in: false))).to eq('192.168.0.1')
    end
  end

  it 'leaves out a start that invites nobody and every other request to those paths' do
    aggregate_failures do
      { 'a start to people only' => request_to(start_path, params: { conversation: { body: 'Hallo.', recipient_ids: ['x'] } }),
        'blank addresses' => request_to(start_path, params: start_params(['', ' '])),
        'the list of the conversations' => request_to(start_path, method: 'GET', params: start_params(['gast@example.com'])),
        'the list above the organisations' => request_to('/conversations', params: start_params(['gast@example.com'])),
        'a reply' => request_to("#{start_path}/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/posts", params: start_params(['gast@example.com'])),
        'a load of the resend path' => request_to(resend_path, method: 'GET'),
        'a member added from the panel' => request_to(add_member_path, params: { participant: { user_id: 'x' } }),
        'a member removed from the panel' => request_to("#{add_member_path}/x", method: 'DELETE'),
        'a load of the path of the panel\'s address form' => request_to(invite_path, method: 'GET'),
        'a post below the path of the panel\'s address form' =>
          request_to("#{invite_path}/7c0f2b0e-4c43-9f5a-2f1c-3c1c9b102b0e", params: { invitation: { email: 'gast@example.com' } }),
        'a post to the address form of another kind of record' =>
          request_to('/org/nord/projects/2b0e2c8e-7c0f-4c43-9f5a-2f1c3c1c9b10/invitations',
                     params: { invitation: { email: 'gast@example.com' } }) }.each do |what, request|
        expect(bucket(request)).to be_nil, what
      end
    end
  end

  describe 'through the middleware' do
    let(:organisation) { create(:organisation) }
    let(:user) do
      create(:user).tap do |each|
        ActsAsTenant.with_tenant(organisation) do
          create(:membership, user: each, organisation: organisation, role: create(:role, organisation: organisation))
        end
      end
    end

    around do |example|
      enabled_was = Rack::Attack.enabled
      store_was = Rack::Attack.cache.store
      Rack::Attack.enabled = true
      Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rack::Attack.cache.store = store_was
      Rack::Attack.enabled = enabled_was
    end

    it 'answers 429 once a person sent the most invitation writes of a period' do
      sign_in user
      # A refused write counts like one that went through: the bucket is in front of the door.
      Prosopite.pause do
        Rack::Attack::CONVERSATION_INVITATIONS_LIMIT.times do
          post organisation_conversations_path(organisation), params: start_params(['kein adresse'])
          expect(response).not_to have_http_status(:too_many_requests)
        end
        post organisation_conversations_path(organisation), params: start_params(['kein adresse'])
      end

      expect(response).to have_http_status(:too_many_requests)
    end

    # One bucket for the three doors: a start, a resend and an address from the panel each
    # take from the same twenty, and the twenty-first write is refused whichever door it
    # knocks at. Adding a member from the same panel mails nobody and is never counted.
    it 'shares the twenty between a start, a resend and an address from the panel' do
      conversation = ActsAsTenant.with_tenant(organisation) do
        create(:conversation, organisation: organisation, creator: user).tap do |made|
          create(:conversation_participant, conversation: made, user: user)
        end
      end
      doors = [
        -> { post organisation_conversations_path(organisation), params: start_params(['kein adresse']) },
        -> { post resend_organisation_conversation_invitation_path(organisation, conversation, SecureRandom.uuid) },
        -> { post organisation_conversation_invitations_path(organisation, conversation), params: { invitation: { email: 'kein adresse' } } }
      ]
      add_member = lambda do
        post organisation_conversation_participants_path(organisation, conversation), params: { participant: { user_id: 'x' } }
      end
      sign_in user

      Prosopite.pause do
        Rack::Attack::CONVERSATION_INVITATIONS_LIMIT.times do |turn|
          doors[turn % doors.size].call
          expect(response).not_to have_http_status(:too_many_requests)
        end
        doors.each do |door|
          door.call
          expect(response).to have_http_status(:too_many_requests)
        end
        3.times { add_member.call }
      end

      expect(response).not_to have_http_status(:too_many_requests)
    end
  end
end
