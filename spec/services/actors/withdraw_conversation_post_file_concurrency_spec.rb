# frozen_string_literal: true

require 'rails_helper'

# Taking a file back beside the other writes that take the row of its
# conversation, on two real connections with committed data.
#
# The withdrawal locks the conversation row (FOR NO KEY UPDATE) first, then reads
# the message and the file again inside it and asks the policy again:
# * of two withdrawals of one file, the second waits for the first and finds the
#   file gone: one row goes, the counters move once;
# * two withdrawals of two files of one message count both;
# * a withdrawal that waited for the end of the sender's participation is
#   refused, and the file stays;
# * beside the delete of the whole conversation, whichever comes second finds
#   the file gone (a withdrawal behind the delete is refused as `file_gone`,
#   not raised), and the register holds one entry per file.
#
# A run is held inside its transaction until the example releases it; the other
# is watched by the pid of its backend (LockWaits), never timed with a sleep.
RSpec.describe Actors::WithdrawConversationPostFile, 'beside other writes', :ci_guard do
  include ConversationFiles

  self.use_transactional_tests = false

  around { |example| with_test_queue_adapter { example.run } }

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
    Current.reset
  end

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:creator) { member }
  let(:sender) { member }

  let(:conversation) do
    create(:conversation, creator: creator, title: 'Angebot').tap do |created|
      [creator, sender].each { |person| create(:conversation_participant, conversation: created, user: person) }
    end
  end

  let(:message) do
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: 'Anbei' },
                                             current_user: User.find(sender.id),
                                             files: [io_file('Zeile eins', 'notiz.txt'), io_file('Zweite', 'zweite.txt')])
    raise "the message was not written: #{result.errors.inspect}" unless result.success?

    result.resource
  end

  let(:note) { ConversationPostFile.where(conversation_post_id: message.id).order(:position).first }
  let(:other) { ConversationPostFile.where(conversation_post_id: message.id).order(:position).second }

  def member(role = member_role)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role)
    User.find(user.id)
  end

  def withdraw(file, as:)
    described_class.call(file: ConversationPostFile.find(file.id), current_user: User.find(as.id))
  end

  # A run under the tenant (LockWaits#in_thread).
  def in_thread(name, &) = super(name, tenant: organisation, &)

  def counters
    ConversationPost.where(id: message.id).pick(:files_count, :withdrawn_files_count)
  end

  def file_rows = ConversationPostFile.where(conversation_post_id: message.id).count
  def register_entries = AttachmentDeletionRecord.where(record_type: 'ConversationPostFile').count

  def delete_conversation
    Actors::DestroyConversation.call(conversation: Conversation.find(conversation.id), current_user: User.find(creator.id))
  end

  it 'counts both of two withdrawals of two files of one message' do
    [note, other]
    ready = Queue.new
    release = Queue.new
    hold(ConversationPostFilePolicy, :new, :first, ready, release)

    first, = in_thread(:first) { withdraw(note, as: sender) }
    Timeout.timeout(10) { ready.pop }
    second, second_pid = in_thread(:second) { withdraw(other, as: sender) }

    expect(waiting_statement(second_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    finish(first, second)
    expect([first.value, second.value]).to all(be_success)
    expect(file_rows).to eq(0)
    expect(counters).to eq([0, 2])
    expect(register_entries).to eq(2)
  ensure
    stop([first, second], [second_pid], release)
  end

  it 'refuses a withdrawal that waited for the delete of the conversation like a file that is gone' do
    [note, other]
    ready = Queue.new
    release = Queue.new
    # The delete, held after its last step, with the row deleted and locked.
    hold(Invitation, :delete_left_by_conversations!, :delete, ready, release)

    deleting, = in_thread(:delete) { delete_conversation }
    Timeout.timeout(10) { ready.pop }
    withdrawal, withdrawal_pid = in_thread(:withdrawal) { withdraw(note, as: sender) }

    expect(waiting_statement(withdrawal_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    finish(deleting, withdrawal)
    expect(deleting.value).to be_success
    expect(withdrawal.value).not_to be_success
    expect(withdrawal.value.code).to eq(:file_gone)
    expect(ConversationPostFile.count).to eq(0)
    expect(register_entries).to eq(2)
  ensure
    stop([deleting, withdrawal], [withdrawal_pid], release)
  end

  it 'lets the delete of the conversation wait for a withdrawal, and take the file that is left' do
    [note, other]
    ready = Queue.new
    release = Queue.new
    hold(ConversationPostFilePolicy, :new, :withdrawal, ready, release)

    withdrawal, = in_thread(:withdrawal) { withdraw(note, as: sender) }
    Timeout.timeout(10) { ready.pop }
    deleting, deleting_pid = in_thread(:delete) { delete_conversation }

    expect(waiting_statement(deleting_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    finish(withdrawal, deleting)
    expect(withdrawal.value).to be_success
    expect(deleting.value).to be_success
    expect(Conversation.where(id: conversation.id)).not_to exist
    expect(ConversationPostFile.count).to eq(0)
    expect(register_entries).to eq(2)
  ensure
    stop([withdrawal, deleting], [deleting_pid], release)
  end

  it 'lets the second of two withdrawals of one file wait for the first and find the file gone' do
    note
    ready = Queue.new
    release = Queue.new
    # Held with the conversation row locked, right where it asks the policy of the file.
    hold(ConversationPostFilePolicy, :new, :first, ready, release)

    first, = in_thread(:first) { withdraw(note, as: sender) }
    Timeout.timeout(10) { ready.pop }
    second, second_pid = in_thread(:second) { withdraw(note, as: sender) }

    expect(waiting_statement(second_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    finish(first, second)
    expect(first.value).to be_success
    expect(second.value).not_to be_success
    expect(second.value.code).to eq(:file_gone)

    expect(file_rows).to eq(1)
    expect(counters).to eq([1, 1])
  ensure
    stop([first, second], [second_pid], release)
  end

  it 'refuses a withdrawal that waited for the end of the sender participation, and keeps the file' do
    note
    ready = Queue.new
    release = Queue.new
    hold(Conversations::EndParticipation, :call, :removal, ready, release)

    removal, = in_thread(:removal) do
      Actors::RemoveConversationParticipant.call(conversation: Conversation.find(conversation.id),
                                                 person: User.find(sender.id), current_user: User.find(creator.id))
    end
    Timeout.timeout(10) { ready.pop }
    withdrawal, withdrawal_pid = in_thread(:withdrawal) { withdraw(note, as: sender) }

    expect(waiting_statement(withdrawal_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)

    release << true
    finish(removal, withdrawal)
    expect(removal.value).to be_success
    expect(withdrawal.value).not_to be_success
    expect(withdrawal.value.code).to eq(:forbidden)

    expect(file_rows).to eq(2)
    expect(counters).to eq([2, 0])
  ensure
    stop([removal, withdrawal], [withdrawal_pid], release)
  end
end
