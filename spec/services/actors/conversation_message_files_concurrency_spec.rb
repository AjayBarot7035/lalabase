# frozen_string_literal: true

require 'rails_helper'

# What: a message with files beside another write of its conversation, on two real
#   connections, and through a real commit and a real rollback (no transaction of the
#   example around the writer).
# Why: the bytes of a message are stored before its writer waits for the conversation
#   row. A conversation deleted while it waited must leave no message and no bytes; and
#   the removal of the bytes hangs on the rollback of the writer's own transaction,
#   which a spec inside a transaction of its own only shows through a savepoint.
RSpec.describe 'Files at a message of a conversation, beside other writes', :ci_guard do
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
    @keys&.each { |key| ActiveStorage::Blob.service.delete(key) }
  end

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:creator) { member }
  let(:colleague) { member }
  let(:outsider) { member }
  let(:conversation) do
    create(:conversation, creator: creator, title: 'Angebot').tap do |created|
      [creator, colleague].each { |person| create(:conversation_participant, conversation: created, user: person) }
    end
  end

  def member
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: member_role)
    User.find(user.id)
  end

  def write(by:, files:, body: 'Hier ist der Plan.')
    Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                    current_user: User.find(by.id), files: files)
  end

  def in_thread(name, &) = super(name, tenant: organisation, &)

  # The keys every connection uploaded while the block ran.
  def watching_uploads(&block)
    @keys = []
    listener = ->(*args) { @keys << args.last[:key] }
    ActiveSupport::Notifications.subscribed(listener, 'service_upload.active_storage', &block)
    @keys
  end

  it 'leaves no message and no bytes when the conversation is deleted while the message waits for its row' do
    conversation
    ready = Queue.new
    release = Queue.new
    hold(Invitation, :delete_left_by_conversations!, :delete, ready, release)

    keys = watching_uploads do
      deleting, = in_thread(:delete) do
        Actors::DestroyConversation.call(conversation: Conversation.find(conversation.id), current_user: User.find(creator.id))
      end
      Timeout.timeout(10) { ready.pop }
      posting, posting_pid = in_thread(:post) { write(by: colleague, files: [io_file('eins'), io_file('zwei')]) }

      expect(waiting_statement(posting_pid)).to match(/FROM "conversations"/).and match(/FOR NO KEY UPDATE/)
      # The bytes are stored while it waits: the copy came before the lock.
      expect(@keys.size).to eq(2)
      expect(@keys.map { |key| on_storage?(key) }).to eq([true, true])

      release << true
      finish(deleting, posting)
      expect(deleting.value).to be_success
      expect { posting.value }.to raise_error(ActiveRecord::RecordNotFound)
    ensure
      stop([deleting, posting], [posting_pid], release)
    end

    expect(Conversation.where(id: conversation.id)).not_to exist
    expect(conversation_rows).to include('ConversationPost' => 0, 'ConversationPostFile' => 0, 'attachments' => 0, 'blobs' => 0)
    expect(keys.map { |key| on_storage?(key) }).to eq([false, false])
  end

  it 'keeps the message, its rows and its bytes through a real commit, and enqueues nothing for Active Storage' do
    result = nil
    keys = watching_uploads { result = write(by: creator, files: [io_file('eins', 'eins.txt'), io_file('zwei', 'zwei.txt')]) }

    expect(result).to be_success
    post = ConversationPost.with_files.find(result.resource.id)
    expect(post.conversation_post_files.map { |row| row.file.blob.key }).to eq(keys)
    expect(post.conversation_post_files.map { |row| row.file.download }).to eq(%w[eins zwei])
    expect(conversation_rows).to include('ConversationPost' => 1, 'ConversationPostFile' => 2, 'attachments' => 2, 'blobs' => 2)
    expect(enqueued_jobs.map { |job| job['job_class'] }.grep(/ActiveStorage/)).to be_empty
  end

  it 'removes the bytes with the real rollback of a refused message' do
    conversation
    result = nil
    keys = watching_uploads { result = write(by: outsider, files: [io_file('eins'), io_file('zwei')]) }

    expect(result.code).to eq(:forbidden)
    expect(keys.size).to eq(2)
    expect(keys.map { |key| on_storage?(key) }).to eq([false, false])
    expect(conversation_rows).to include('ConversationPost' => 0, 'ConversationPostFile' => 0, 'attachments' => 0, 'blobs' => 0)
  end

  it 'stores nothing outside a transaction: the removal would have nothing to hang on' do
    files = Conversations::MessageFiles.call(files: [io_file])

    keys = watching_uploads { expect { files.store! }.to raise_error(ArgumentError, /needs the transaction of the write/) }

    expect(keys).to be_empty
    expect(ActiveStorage::Blob.count).to eq(0)
  end
end
