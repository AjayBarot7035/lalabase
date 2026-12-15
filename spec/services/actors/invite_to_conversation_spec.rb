# frozen_string_literal: true

require 'rails_helper'

# What:  inviting one address into a conversation that exists (Actors::InviteToConversation,
#        the address form of the participants panel). The write is the one of
#        Conversations::GuestInvitation; the actor adds what a door for one address needs:
#        its own refusals, the question to ConversationPolicy#invite_guest? under the lock
#        of the conversation row, and the rule that an address has one row in a conversation.
# Why:   an invitation makes a membership and mails an address nobody has confirmed. So
#        only a participant whose role takes a seat invites, nobody invites themselves, a
#        refusal writes nothing and sends nothing, and the answer never depends on what
#        account an address may belong to.
# How:   the rows counted before and after, the mails read from the test queue.
RSpec.describe Actors::InviteToConversation, :ci_guard, type: :service do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:guest_role) { Role.guest_for(organisation) }
  let(:ben) { member('Ben', member_role) }
  let(:ada) { member('Ada', member_role) }
  let(:gina) { member('Gina', guest_role) }
  let(:conversation) { conversation_of(ben, ada) }
  let(:address) { 'gast.neu@example.com' }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
    conversation
  end

  after { ActsAsTenant.current_tenant = nil }

  def member(first_name, role, active: true)
    create(:user, first_name: first_name, last_name: 'Beispiel').tap do |user|
      create(:membership, user: user, organisation: organisation, role: role, active: active)
    end
  end

  def conversation_of(creator, *others)
    create(:conversation, organisation: organisation, creator: creator, title: 'Budget-Giraffe').tap do |made|
      [creator, *others].each { |user| create(:conversation_participant, conversation: made, user: user) }
      create(:conversation_post, conversation: made, user: creator, body: 'Das Angebot steht.')
    end
  end

  def invite(email = address, as: ben, into: conversation)
    described_class.call(conversation: Conversation.find(into.id), email: email, current_user: as)
  end

  # A row of `into` that waits for `email`, sent `sent_at` by `by`.
  def waiting_row(sent_at:, email: address, by: ben, into: conversation, role: guest_role)
    invitation = create(:invitation, organisation: organisation, email: email, inviter: by, conversation_only: true,
                                     role: role, sent_at: sent_at)
    create(:conversation_invitation, conversation: into, invitation: invitation, added_by: by)
  end

  def rows(of = conversation) = ConversationInvitation.where(conversation_id: of.id).order(:created_at).to_a

  def written
    { invitations: Invitation.count, links: ConversationInvitation.count, posts: ConversationPost.count,
      participants: ConversationParticipant.count, memberships: Membership.unscoped.count,
      notifications: Notification.unscoped.count, activities: Activity.unscoped.count }
  end

  describe 'a new address' do
    it 'gets one guest invitation for conversations, linked here by the inviter, and one mail' do
      before = written

      result = freeze_time do
        invite(" Gast.Neu@Example.com\t").tap do |answer|
          expect(answer.resource).to have_attributes(email: address, conversation_only: true, role_id: guest_role.id,
                                                     inviter_id: ben.id, sent_at: Time.current, accepted_at: nil)
          expect(rows.sole).to have_attributes(invitation_id: answer.resource.id, added_by_id: ben.id, sent_at: Time.current)
        end
      end

      expect(result).to be_success
      expect(written).to eq(before.merge(invitations: before[:invitations] + 1, links: before[:links] + 1))
      expect(invitation_mails).to eq([{ invitation: result.resource, inviter: ben }])
    end

    it 'writes no post, no entry, no signal, no notification and no activity' do
      activities = Activity.unscoped.count

      invite

      expect(ConversationPost.where(conversation_id: conversation.id).pluck(:system_event)).to eq([nil])
      expect(Conversations::LiveSignal).not_to have_received(:call)
      expect(Notification.unscoped.where(notifiable: conversation)).to be_empty
      expect(Activity.unscoped.count).to eq(activities)
    end

    it 'lets somebody who was alone write again: an invitation that runs is somebody else' do
      alone = conversation_of(ben)
      expect(alone.state_for(ben)).to eq('alone')

      invite(into: alone)

      expect(Conversation.find(alone.id).state_for(ben)).to eq('open')
    end
  end

  describe 'an address another conversation invited' do
    it 'links the invitation the address can accept, its period here from now, and sends no second mail' do
      elsewhere = conversation_of(ada)
      row = waiting_row(sent_at: 2.days.ago, by: ada, into: elsewhere)

      result = freeze_time do
        invite.tap do
          expect(rows.sole).to have_attributes(invitation_id: row.invitation_id, added_by_id: ben.id, sent_at: Time.current)
        end
      end

      expect(result.resource).to eq(row.invitation)
      expect(Invitation.where(email: address).count).to eq(1)
      expect(rows(elsewhere).sole.sent_at).to be_within(1.second).of(2.days.ago)
      expect(invitation_mails).to be_empty
    end
  end

  describe 'an address this conversation waits for already' do
    it 'starts the period again while it runs: one row, no second mail, still the first inviter\'s' do
      row = waiting_row(sent_at: 1.day.ago, by: ada)

      result = freeze_time do
        invite.tap { expect(rows.sole).to have_attributes(id: row.id, added_by_id: ada.id, sent_at: Time.current) }
      end

      expect(result).to be_success
      expect(result.resource).to eq(row.invitation)
      expect(Invitation.where(email: address).count).to eq(1)
      expect(invitation_mails).to be_empty
    end

    it 'sends it again once its period ended, as "Erneut einladen" does: one row, one mail, still the first inviter\'s' do
      row = waiting_row(sent_at: 4.days.ago, by: ada)

      result = freeze_time do
        invite.tap { expect(rows.sole).to have_attributes(id: row.id, added_by_id: ada.id, sent_at: Time.current) }
      end

      expect(result.resource).to eq(row.invitation)
      expect(Invitation.where(email: address).count).to eq(1)
      expect(invitation_mails).to eq([{ invitation: row.invitation, inviter: ben }])
    end

    it 'takes the invitation another conversation sent since in place of the expired row' do
      expired = waiting_row(sent_at: 4.days.ago)
      current = waiting_row(sent_at: 1.hour.ago, by: ada, into: conversation_of(ada))

      result = invite

      expect(result.resource).to eq(current.invitation)
      expect(rows.sole).to have_attributes(invitation_id: current.invitation_id, added_by_id: ben.id)
      expect(ConversationInvitation.where(id: expired.id)).to be_empty
    end

    it 'gives the address a new guest invitation in place of an expired one whose role was changed' do
      row = waiting_row(sent_at: 4.days.ago, by: ada, role: member_role)

      result = invite

      expect(result.resource).to have_attributes(role_id: guest_role.id, conversation_only: true)
      expect(result.resource).not_to eq(row.invitation)
      expect(rows.sole).to have_attributes(invitation_id: result.resource.id, added_by_id: ada.id)
      expect(invitation_mails.map { |mail| mail[:invitation] }).to eq([result.resource])
    end

    # An admin gave the invitation another role on the members page. It still brings the
    # address into this conversation while its period here runs, so the address is invited:
    # a guest invitation beside it would be a second line for one address.
    it 'writes nothing while a row runs whose invitation is no guest invitation any more' do
      row = waiting_row(sent_at: 1.day.ago, by: ada, role: member_role)
      before = written

      result = invite

      expect(result).to be_success
      expect(result.resource).to eq(row.invitation)
      expect(written).to eq(before)
      expect(rows.sole).to have_attributes(id: row.id, sent_at: row.sent_at)
      expect(invitation_mails).to be_empty
    end

    it 'keeps one waiting row where the invitation was accepted elsewhere after its period here ended' do
      row = waiting_row(sent_at: 4.days.ago)
      row.invitation.update_columns(sent_at: 1.hour.ago, accepted_at: Time.current)
      expect(conversation.waiting_invitations.pluck(:id)).to eq([row.id])

      result = invite

      expect(conversation.waiting_invitations.pluck(:invitation_id)).to eq([result.resource.id])
      expect(result.resource).not_to eq(row.invitation)
    end

    it 'invites again beside a row that waits for nobody any more: the person accepted into this conversation' do
      row = waiting_row(sent_at: 1.hour.ago)
      row.invitation.update_columns(accepted_at: Time.current)
      expect(conversation.waiting_invitations).to be_empty

      result = invite

      expect(conversation.waiting_invitations.pluck(:invitation_id)).to eq([result.resource.id])
      expect(invitation_mails.size).to eq(1)
    end
  end

  describe 'a refusal writes nothing and sends nothing' do
    # Several refusals in one example repeat its statements: the examples above
    # are the ones Prosopite reads the actor in.
    def refused(code, **arguments)
      Prosopite.pause do
        before = written
        result = invite(arguments.fetch(:email, address), **arguments.except(:email))

        expect(result).not_to be_success
        expect(result.code).to eq(code)
        expect(written).to eq(before)
        expect(invitation_mails).to be_empty
        result
      end
    end

    it 'refuses the inviter\'s own login address and the address they show, with the reason' do
      ben.update!(email_visibility: 'contact', contact_email: 'ben.kontakt@example.com')

      [ben.email.upcase, " #{ben.email} ", 'Ben.Kontakt@example.com'].each do |own|
        result = refused(:own_address, email: own)
        expect(result.errors).to eq([I18n.t('services.actors.conversations.own_address')])
      end
    end

    it 'refuses no address, blanks, and a value that is no text' do
      [nil, '', "  \t", %w[a@example.com b@example.com], { 'a' => 'b@example.com' }, 7].each do |value|
        result = refused(:invalid_invitation, email: value)
        expect(result.errors).to eq([I18n.t('services.actors.conversations.invalid_invitation')])
      end
    end

    it 'refuses an address that is none, and one that is too long' do
      too_long = "#{'a' * Conversations::GuestInvitation::MAX_ADDRESS_LENGTH}@example.com"

      ['kein adresse', 'gast@example', 'gast@@example.com', too_long].each do |value|
        refused(:invalid_invitation, email: value)
      end
    end

    # The edge of the length: the longest address taken is invited, one character more
    # is refused (the field's maxlength reads the same number).
    it 'invites an address of exactly the longest length taken, and refuses one character more' do
      domain = '@example.com'
      longest = "#{'a' * (Conversations::GuestInvitation::MAX_ADDRESS_LENGTH - domain.length)}#{domain}"
      expect(longest.length).to eq(Conversations::GuestInvitation::MAX_ADDRESS_LENGTH)

      refused(:invalid_invitation, email: "a#{longest}")
      result = Prosopite.pause { invite(longest) }

      expect(result).to be_success
      expect(result.resource.email).to eq(longest)
      expect(conversation.waiting_invitations.pluck(:invitation_id)).to eq([result.resource.id])
    end

    # Refused before any statement names it: a NUL byte in a bind is an error of the
    # database, not an address that is none. (One at an end goes with the blanks there.)
    it 'refuses an address with a NUL byte in it like any text that is no address' do
      ["gast\u0000neu@example.com", "gast.neu@exam\u0000ple.com"].each do |value|
        refused(:invalid_invitation, email: value)
      end
    end

    it 'refuses a guest who reads the conversation, whatever they send' do
      create(:conversation_participant, conversation: conversation, user: gina)

      [address, '', gina.email].each { |value| refused(:forbidden, email: value, as: gina) }
    end

    it 'refuses somebody who does not take part, and somebody whose membership is not active' do
      outsider = member('Otto', member_role)
      sleeper = member('Sina', member_role)
      create(:conversation_participant, conversation: conversation, user: sleeper)
      Membership.where(user_id: sleeper.id).update_all(active: false)

      [outsider, sleeper].each { |user| refused(:forbidden, as: user) }
    end

    it 'refuses in the demo, before anything else' do
      allow(Lalabase::Demo).to receive(:enabled?).and_return(true)

      [address, '', ben.email].each { |value| refused(:invitations_unavailable, email: value) }
    end

    it 'refuses while a custom role holds the name of the guest role' do
      create(:role, organisation: organisation).update_column(:title, Role::GUEST_TITLE)

      refused(:guest_role_taken)
    end

    # Between the door's lookup and the lock of the row the participation can end. The
    # service asked before any lock and heard yes; the actor asks again under the lock.
    it 'asks the policy again under the lock of the conversation, and takes back the invitation made before it' do
      allow_any_instance_of(Conversation).to receive(:lock!).and_wrap_original do |original, *arguments|
        ConversationParticipant.where(conversation_id: conversation.id, user_id: ben.id).delete_all
        original.call(*arguments)
      end

      refused(:forbidden)
    end

    # A conversation deleted while this write waited for its row: the lock finds no row.
    # The same refusal in every environment, so the door answers the 404 and never a 500.
    it 'refuses like a conversation the person reads no more when the row is gone under the lock' do
      allow_any_instance_of(Conversation).to receive(:lock!).and_raise(ActiveRecord::RecordNotFound)

      refused(:forbidden)
    end
  end

  # The one row is the conversation's own: what another conversation waits for the address
  # with, under an invitation of its own, is not this write's to take away.
  it 'leaves the row another conversation waits for the address with alone' do
    other = conversation_of(ada, ben)
    elsewhere = waiting_row(sent_at: 4.days.ago, by: ada, into: other)

    result = invite

    expect(result).to be_success
    expect(rows.sole.invitation_id).to eq(result.resource.id)
    expect(result.resource.id).not_to eq(elsewhere.invitation_id)
    expect(rows(other).map(&:id)).to eq([elsewhere.id])
  end

  # Between the look at the row and the locks an admin can change the role of the
  # invitation on the members page: the service then takes it for no guest invitation and
  # gives the address a new one. The row of the old one must not stand beside it.
  it 'leaves one row when the invitation of a running row stopped being a guest\'s between the look and the lock' do
    row = waiting_row(sent_at: 1.day.ago, by: ada)
    allow(Conversations::GuestInvitation).to receive(:call).and_wrap_original do |original, **arguments, &block|
      row.invitation.update_column(:role_id, member_role.id)
      original.call(**arguments, &block)
    end

    result = invite

    expect(result).to be_success
    expect(rows.sole).to have_attributes(invitation_id: result.resource.id, added_by_id: ben.id)
    expect(result.resource).to have_attributes(role_id: guest_role.id, conversation_only: true)
    expect(result.resource.id).not_to eq(row.invitation_id)
    expect(Invitation.exists?(row.invitation_id)).to be(true)
    expect(invitation_mails.size).to eq(1)
  end

  # Between the look at the row and the locks its invitation can be withdrawn on the members
  # page, which takes the row along. Sending the row again then sends nothing: the address
  # is invited as one that had no row, never answered as invited with nothing waiting.
  it 'invites the address afresh when the row it found is gone under the locks' do
    row = waiting_row(sent_at: 4.days.ago, by: ada)
    withdrawn = false
    allow(Conversations::GuestInvitation).to receive(:call).and_wrap_original do |original, **arguments, &block|
      Invitation.find(row.invitation_id).destroy! unless withdrawn
      withdrawn = true
      original.call(**arguments, &block)
    end

    result = invite

    expect(result).to be_success
    expect(result.resource).to have_attributes(email: address, role_id: guest_role.id, conversation_only: true)
    expect(rows.sole).to have_attributes(invitation_id: result.resource.id, added_by_id: ben.id)
    expect(conversation.waiting_invitations.pluck(:invitation_id)).to eq([result.resource.id])
    expect(invitation_mails.map { |mail| mail[:invitation] }).to eq([result.resource])
  end

  # The same withdrawal one statement earlier: after the row was found, before its
  # invitation is read.
  it 'invites the address as one without a row when the invitation is gone before it is read' do
    row = waiting_row(sent_at: 1.hour.ago, by: ada)
    found = /FROM "conversation_invitations".*ORDER BY "conversation_invitations"\."sent_at" DESC/m
    withdrawn = false
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      next if withdrawn || !payload[:sql].match?(found)

      withdrawn = true
      Invitation.find(row.invitation_id).destroy!
    end

    result = invite

    expect(withdrawn).to be(true)
    expect(result).to be_success
    expect(rows.sole).to have_attributes(invitation_id: result.resource.id, added_by_id: ben.id)
    expect(invitation_mails.map { |mail| mail[:invitation] }).to eq([result.resource])
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  # The statements that carry `text`, in their SQL or among their binds.
  def statements_with(recorded, text)
    recorded.select { |sql, binds| sql.include?(text) || binds.any? { |bind| bind.to_s.include?(text) } }.map(&:first)
  end

  it 'is the same write for the address of a member, of an account elsewhere and of nobody' do
    hidden = member('Cleo', member_role)
    outside = create(:user, email: 'konto.woanders@example.com')
    addresses = [hidden.email, outside.email, ada.email, 'niemand@example.com']
    recorded = []
    subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
      binds = payload[:type_casted_binds]
      recorded << [payload[:sql], Array(binds.respond_to?(:call) ? binds.call : binds)] unless payload[:name] == 'SCHEMA'
    end

    results = Prosopite.pause { addresses.map { |email| invite(email) } }
    ActiveSupport::Notifications.unsubscribe(subscriber)

    expect(results).to all(be_success)
    expect(ConversationParticipant.where(conversation_id: conversation.id).count).to eq(2)
    expect(ConversationInvitation.where(conversation_id: conversation.id).count).to eq(4)
    expect(invitation_mails.size).to eq(4)
    # Nothing is looked up by the address but the lock of the address and the invitations.
    addresses.each do |email|
      by_address = statements_with(recorded, email.downcase)
      expect(by_address).not_to be_empty
      expect(by_address.grep(/"users"|"memberships"|"conversation_participants"/)).to be_empty, by_address.join("\n")
    end
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end
end
