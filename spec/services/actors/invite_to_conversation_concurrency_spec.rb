# frozen_string_literal: true

require 'rails_helper'

# An address invited from the participants panel beside another write, on two real
# connections with committed data. Actors::InviteToConversation locks in the order of
# every write of an invitation: the address, the invitation rows, then the conversation
# row, where it asks ConversationPolicy#invite_guest? once more.
#
# * The conversation row comes last, so the policy's first yes can be stale: the
#   inviter is removed, or the conversation deleted, while the invitation waits for the
#   row. Both end as the refusal the door answers with the 404, and the invitation made
#   before the lock goes with the transaction: no row, no mail.
# * The address comes first, so two writes that name one address make one invitation
#   and one mail, whichever doors they came through.
# * An acceptance locks the invitation and then its conversations, the same order: the
#   two wait for each other and never deadlock.
#
# The first run is held inside its transaction until the example releases it. The
# second is watched by the pid of its backend (LockWaits), never timed with a sleep.
RSpec.describe Actors::InviteToConversation, 'beside other writes', :ci_guard do
  self.use_transactional_tests = false

  around { |example| with_test_queue_adapter { example.run } }

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
    # The guest role stands already: its first making is not what these examples are about.
    Role.guest_for(organisation)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:creator) { member }
  let(:inviter) { member }
  let(:address) { 'gast.neu@example.com' }

  def member
    create(:user).tap { |user| create(:membership, user: user, organisation: organisation, role: member_role) }
  end

  def conversation_with(*people)
    create(:conversation, organisation: organisation, creator: people.first).tap do |created|
      people.each { |person| create(:conversation_participant, conversation: created, user: person) }
    end
  end

  # A row of `conversation` that waits for the address, sent an hour ago by `by`.
  def waiting_row(conversation, by:)
    invitation = create(:invitation, organisation: organisation, email: address, inviter: by, conversation_only: true,
                                     role: Role.guest_for(organisation), sent_at: 1.hour.ago)
    create(:conversation_invitation, conversation: conversation, invitation: invitation, added_by: by)
  end

  # A run under the tenant (LockWaits#in_thread).
  def in_thread(name, &) = super(name, tenant: organisation, &)

  def invite(conversation, as: inviter)
    described_class.call(conversation: Conversation.find(conversation.id), email: address, current_user: User.find(as.id))
  end

  def accept(invitation)
    Actors::AcceptInvitation.new(invitation: Invitation.find(invitation.id), current_user: nil,
                                 password: 'securePassword1!', password_confirmation: 'securePassword1!',
                                 first_name: 'Klara', last_name: 'Kundin').call
  end

  def invitations = Invitation.where(email: address).order(:created_at).to_a
  def rows_of(conversation) = ConversationInvitation.where(conversation_id: conversation.id).order(:created_at).to_a

  def invitation_mails
    ActiveJob::Base.queue_adapter.enqueued_jobs.count do |job|
      job[:job] <= ActionMailer::MailDeliveryJob && job[:args].first == 'InvitationMailer'
    end
  end

  def wait_for_conversation_row
    match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)
  end

  describe 'the yes of the policy, asked again under the lock of the conversation' do
    # The inviter read the conversation when the door found it and when the service asked
    # first. The removal commits while the invitation waits for the row.
    it 'refuses an invitation that waited for the removal of its inviter, and leaves no invitation, row or mail' do
      conversation = conversation_with(creator, inviter)
      ready = Queue.new
      release = Queue.new
      hold(Conversations::EndParticipation, :call, :remove, ready, release)

      removing, = in_thread(:remove) do
        Actors::RemoveConversationParticipant.call(conversation: Conversation.find(conversation.id),
                                                   person: User.find(inviter.id), current_user: User.find(creator.id))
      end
      Timeout.timeout(10) { ready.pop }
      inviting, inviting_pid = in_thread(:invite) { invite(conversation) }

      expect(waiting_statement(inviting_pid)).to wait_for_conversation_row

      release << true
      removed, invited = values_of(removing, inviting)

      expect(removed).to be_success
      expect(invited).not_to be_success
      expect(invited.code).to eq(:forbidden)
      expect(invitations).to be_empty
      expect(rows_of(conversation)).to be_empty
      expect(invitation_mails).to eq(0)
    ensure
      stop([removing, inviting], [inviting_pid], release)
    end

    # The lock of a row that is gone raises; the actor answers it as the same refusal,
    # in every environment, so the door answers the 404 and never an error.
    it 'refuses an invitation that waited for the delete of the conversation like one nobody reads' do
      conversation = conversation_with(creator, inviter)
      ready = Queue.new
      release = Queue.new
      hold(Invitation, :delete_left_by_conversations!, :delete, ready, release)

      deleting, = in_thread(:delete) do
        Actors::DestroyConversation.call(conversation: Conversation.find(conversation.id), current_user: User.find(creator.id))
      end
      Timeout.timeout(10) { ready.pop }
      inviting, inviting_pid = in_thread(:invite) { invite(conversation) }

      expect(waiting_statement(inviting_pid)).to wait_for_conversation_row

      release << true
      deleted, invited = values_of(deleting, inviting)

      expect(deleted).to be_success
      expect(invited).not_to be_success
      expect(invited.code).to eq(:forbidden)
      expect(Conversation.where(id: conversation.id)).not_to exist
      expect(invitations).to be_empty
      expect(ConversationInvitation.count).to eq(0)
      expect(invitation_mails).to eq(0)
    ensure
      stop([deleting, inviting], [inviting_pid], release)
    end
  end

  describe 'two writes that name one address' do
    # Holds run :a right after it made its invitation, inside its transaction.
    def hold_run_a(ready, release)
      hold(Invitation, :create!, :a, ready, release)
    end

    it 'makes one invitation and one mail for the address invited into two conversations at once' do
      first_room = conversation_with(creator, inviter)
      second_room = conversation_with(inviter, creator)
      ready = Queue.new
      release = Queue.new
      hold_run_a(ready, release)

      first, first_pid = in_thread(:a) { invite(first_room) }
      Timeout.timeout(10) { ready.pop }
      second, second_pid = in_thread(:b) { invite(second_room, as: creator) }

      expect(waiting_statement(second_pid)).to match(/pg_advisory_xact_lock/)

      release << true
      expect(values_of(first, second)).to all(be_success)

      expect(invitations.size).to eq(1)
      expect(rows_of(first_room).map(&:invitation_id)).to eq([invitations.first.id])
      expect(rows_of(second_room).map(&:invitation_id)).to eq([invitations.first.id])
      expect(rows_of(first_room).sole.added_by_id).to eq(inviter.id)
      expect(rows_of(second_room).sole.added_by_id).to eq(creator.id)
      expect(invitation_mails).to eq(1)
    ensure
      stop([first, second], [first_pid, second_pid], release)
    end

    it 'makes one invitation and one mail for the address a start names while the panel invites it' do
      room = conversation_with(creator, inviter)
      ready = Queue.new
      release = Queue.new
      hold_run_a(ready, release)

      starting, starting_pid = in_thread(:a) do
        Actors::StartConversation.call(organisation: organisation, current_user: User.find(creator.id),
                                       params: { invite_emails: [address], body: 'Von vorn.' })
      end
      Timeout.timeout(10) { ready.pop }
      inviting, inviting_pid = in_thread(:b) { invite(room) }

      expect(waiting_statement(inviting_pid)).to match(/pg_advisory_xact_lock/)

      release << true
      started, invited = values_of(starting, inviting)

      expect([started, invited]).to all(be_success)
      expect(invitations.size).to eq(1)
      expect(ConversationInvitation.where(invitation_id: invitations.first.id).pluck(:conversation_id))
        .to contain_exactly(started.resource.id, room.id)
      expect(invitation_mails).to eq(1)
    ensure
      stop([starting, inviting], [starting_pid, inviting_pid], release)
    end

    it 'keeps one row for the address invited twice into one conversation at once' do
      room = conversation_with(creator, inviter)
      ready = Queue.new
      release = Queue.new
      hold_run_a(ready, release)

      first, first_pid = in_thread(:a) { invite(room) }
      Timeout.timeout(10) { ready.pop }
      second, second_pid = in_thread(:b) { invite(room, as: creator) }

      expect(waiting_statement(second_pid)).to match(/pg_advisory_xact_lock/)

      release << true
      expect(values_of(first, second)).to all(be_success)

      expect(invitations.size).to eq(1)
      expect(rows_of(room).sole).to have_attributes(invitation_id: invitations.first.id, added_by_id: inviter.id)
      expect(invitation_mails).to eq(1)
    ensure
      stop([first, second], [first_pid, second_pid], release)
    end
  end

  describe 'beside the acceptance of the invitation the conversation waits for' do
    # The acceptance holds the invitation and the conversation it joined. The invitation
    # from the panel waits for the invitation row and then finds it accepted: as for an
    # address invited a moment after its owner joined, the address gets a new invitation
    # (the door never asks whose address it is).
    it 'waits for the acceptance on the invitation row, and neither is ended by a deadlock' do
      room = conversation_with(creator, inviter)
      row = waiting_row(room, by: inviter)
      ready = Queue.new
      release = Queue.new
      hold(Conversations::JoinByInvitation, :call, :accept, ready, release)

      accepting, accepting_pid = in_thread(:accept) { accept(row.invitation) }
      Timeout.timeout(10) { ready.pop }
      inviting, inviting_pid = in_thread(:invite) { invite(room) }

      expect(waiting_statement(inviting_pid)).to match(/FROM "invitations"/).and match(/FOR UPDATE/)

      release << true
      expect(values_of(accepting, inviting)).to all(be_success)

      joined = User.find_by!(email: address)
      expect(Conversation.visible_to(joined).pluck(:id)).to eq([room.id])
      expect(invitations.map(&:accepted?)).to eq([true, false])
      expect(Conversation.find(room.id).waiting_invitations.pluck(:invitation_id)).to eq([invitations.last.id])
      expect(invitation_mails).to eq(1)
    ensure
      stop([accepting, inviting], [accepting_pid, inviting_pid], release)
    end

    # The other way round: the invitation from the panel holds the address, the
    # invitation and the conversation. The acceptance waits for the invitation row and
    # then joins the conversation, whose period the panel started again.
    it 'lets the acceptance wait on the invitation row and join once the invitation from the panel is written' do
      room = conversation_with(creator, inviter)
      row = waiting_row(room, by: inviter)
      ready = Queue.new
      release = Queue.new
      hold(Conversations::GuestInvitation, :call, :invite, ready, release)

      inviting, inviting_pid = in_thread(:invite) { invite(room) }
      Timeout.timeout(10) { ready.pop }
      accepting, accepting_pid = in_thread(:accept) { accept(row.invitation) }

      expect(waiting_statement(accepting_pid)).to match(/FROM "invitations"/)

      release << true
      expect(values_of(inviting, accepting)).to all(be_success)

      joined = User.find_by!(email: address)
      expect(Conversation.visible_to(joined).pluck(:id)).to eq([room.id])
      expect(invitations.map(&:id)).to eq([row.invitation_id])
      expect(rows_of(room).map(&:id)).to eq([row.id])
      expect(Conversation.find(room.id).waiting_invitations).to be_empty
      expect(invitation_mails).to eq(0)
    ensure
      stop([inviting, accepting], [inviting_pid, accepting_pid], release)
    end
  end

  describe 'beside the withdrawal of the invitation the conversation waits for' do
    # The panel found the row of an invitation whose period ended here, and goes the way
    # of "Erneut einladen". The withdrawal on the members page commits before the service
    # holds the address: the row is gone and nothing is sent again. The address is then
    # invited as one that had no row, never answered as invited with nothing waiting.
    it 'invites the address afresh when the withdrawal commits between the look at the row and the locks' do
      room = conversation_with(creator, inviter)
      row = waiting_row(room, by: creator)
      row.update_columns(sent_at: 4.days.ago)
      row.invitation.update_columns(sent_at: 4.days.ago)
      ready = Queue.new
      release = Queue.new
      hold(Conversations::GuestInvitation, :call, :invite, ready, release, before: true)

      inviting, inviting_pid = in_thread(:invite) { invite(room) }
      Timeout.timeout(10) { ready.pop }
      Invitation.find(row.invitation_id).destroy!
      release << true

      expect(values_of(inviting)).to all(be_success)
      expect(invitations.map(&:id)).not_to include(row.invitation_id)
      expect(rows_of(room).map { |each| [each.invitation_id, each.added_by_id] }).to eq([[invitations.sole.id, inviter.id]])
      expect(Conversation.find(room.id).waiting_invitations.pluck(:invitation_id)).to eq([invitations.sole.id])
      expect(invitation_mails).to eq(1)
    ensure
      stop([inviting], [inviting_pid], release)
    end
  end
end
