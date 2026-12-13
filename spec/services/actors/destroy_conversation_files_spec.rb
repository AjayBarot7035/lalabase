# frozen_string_literal: true

require 'rails_helper'

# What: deleting a conversation whose messages carry files (Actors::DestroyConversation,
#   the one delete path). The file rows go through the model before the posts are
#   deleted: every attachment and blob goes, the bytes leave the storage with the purge
#   jobs, and the deletion register gets one entry per file, without its name. The
#   message of another conversation and its file stay.
# Why: the posts of a conversation are deleted in one statement, past their callbacks. A
#   file row the database dropped with its post would leave the attachment, the blob
#   and the bytes behind for good; so the database refuses that, and the delete takes
#   the files first.
RSpec.describe Actors::DestroyConversation, 'with files at its messages', :ci_guard, type: :service do
  include ConversationFiles

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:creator) { member_of }
  let(:reader) { member_of }
  let(:conversation) { conversation_with('Angebot') }
  let(:other_conversation) { conversation_with('Vertrag') }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def member_of
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: member_role)
    User.find(user.id)
  end

  def conversation_with(title)
    create(:conversation, creator: creator, title: title).tap do |created|
      [creator, reader].each { |user| create(:conversation_participant, conversation: created, user: user) }
    end
  end

  def write(into, body:, files: [])
    result = Actors::PostToConversation.call(conversation: Conversation.find(into.id), params: { body: body },
                                             current_user: User.find(creator.id), files: files)
    expect(result).to be_success
    result.resource
  end

  def delete(target = conversation)
    described_class.call(conversation: Conversation.find(target.id), current_user: User.find(creator.id))
  end

  def keys_of(*posts)
    ActiveStorage::Attachment.where(record_type: 'ConversationPostFile',
                                    record_id: ConversationPostFile.where(conversation_post_id: posts.map(&:id)).select(:id))
                             .includes(:blob).map { |attachment| attachment.blob.key }
  end

  it 'takes messages with a text, with files and with both, and every row and byte that hung on them' do
    text_alone = write(conversation, body: 'Nur Text')
    files_alone = write(conversation, body: '', files: [io_file('eins', 'eins.txt'), io_file('zwei', 'zwei.txt')])
    both = write(conversation, body: 'Text und Datei', files: [io_file('drei', 'drei.txt')])
    kept = write(other_conversation, body: 'Bleibt', files: [io_file('bleibt', 'bleibt.txt')])
    gone_keys = keys_of(files_alone, both)
    kept_key = keys_of(kept).first
    expect(gone_keys.size).to eq(3)

    result = delete

    expect(result).to be_success
    expect(Conversation.where(id: conversation.id)).not_to exist
    expect(ConversationPost.where(id: [text_alone, files_alone, both].map(&:id))).not_to exist
    expect(ConversationPostFile.pluck(:conversation_post_id)).to eq([kept.id])
    expect(ActiveStorage::Attachment.where(record_type: 'ConversationPostFile').count).to eq(1)
    expect(ActionText::RichText.where(record_type: 'ConversationPost').pluck(:record_id)).to eq([kept.id])
    # The blobs go with the purge jobs the delete enqueued, and their bytes with them.
    expect(gone_keys.map { |key| on_storage?(key) }).to eq([true, true, true])
    expect(perform_enqueued_jobs(only: ActiveStorage::PurgeJob)).to eq(3)
    expect(ActiveStorage::Blob.where(key: gone_keys)).not_to exist
    expect(gone_keys.map { |key| on_storage?(key) }).to eq([false, false, false])

    expect(ConversationPost.find(kept.id).conversation_post_files.first.file.download).to eq('bleibt')
    expect(on_storage?(kept_key)).to be(true)
  end

  it 'writes one entry of the deletion register per file, with no file name in any of them' do
    post = write(conversation, body: 'Mit Dateien', files: [io_file('Inhalt eins', 'geheim-zebra.txt'),
                                                            io_file('Inhalt zwei!', 'geheim-giraffe.txt')])
    keys = keys_of(post)

    expect { delete }.to change(AttachmentDeletionRecord, :count).by(2)

    entries = AttachmentDeletionRecord.order(:byte_size)
    expect(entries.map { |entry| entry.attributes.slice('organisation_id', 'storage_key', 'filename', 'byte_size', 'record_type') })
      .to eq([{ 'organisation_id' => organisation.id, 'storage_key' => keys.first, 'filename' => '', 'byte_size' => 11,
                'record_type' => 'ConversationPostFile' },
              { 'organisation_id' => organisation.id, 'storage_key' => keys.last, 'filename' => '', 'byte_size' => 12,
                'record_type' => 'ConversationPostFile' }])
    values = AttachmentDeletionRecord.connection.select_rows('SELECT * FROM attachment_deletion_records').flatten
    expect(values.map(&:to_s).grep(/zebra|giraffe/)).to be_empty
  end

  it 'takes each file row through its own destroy' do
    post = write(conversation, body: 'Viele', files: Array.new(5) { |n| io_file("Datei #{n}", "datei-#{n}.txt") })
    destroyed = []
    allow_any_instance_of(ConversationPostFile).to receive(:destroy!).and_wrap_original do |original, *args|
      destroyed << original.receiver.position
      original.call(*args)
    end

    expect(delete).to be_success

    expect(destroyed.sort).to eq([1, 2, 3, 4, 5])
    expect(ConversationPostFile.where(conversation_post_id: post.id)).not_to exist
  end

  it 'reads the organisation of the files once and their blobs together, however many there are' do
    write(conversation, body: 'Viele', files: Array.new(4) { |n| io_file("Datei #{n}", "datei-#{n}.txt") })
    write(other_conversation, body: 'Eine', files: [io_file])
    reads = lambda do |target|
      statements = capture_sql { delete(target) }
      %w[organisations active_storage_blobs].index_with { |table| statements.grep(/\ASELECT.* FROM "#{table}"/).size }
    end

    expect(reads.call(conversation)).to eq(reads.call(other_conversation))
  end

  # Solid Queue wraps what the database says, other adapters do not, and a bug is no
  # transport at all: the answer is the same for each.
  [SolidQueue::Job::EnqueueError, ActiveRecord::ConnectionNotEstablished, NoMethodError].each do |refusal|
    it "answers with success when the queue refuses each purge job with #{refusal}, and reports each one" do
      write(conversation, body: 'Mit Dateien', files: [io_file('eins'), io_file('zwei')])
      write(conversation, body: 'Noch eine', files: [io_file('drei')])
      ActiveJob::Base.queue_adapter = ConversationFiles::RefusingQueueAdapter.new(error: refusal)
      reported = []
      allow(Rails.error).to receive(:report) { |error, **options| reported << [error.class, options[:handled]] }

      expect(delete).to be_success

      expect(Conversation.where(id: conversation.id)).not_to exist
      expect(reported).to eq([[refusal, true]] * 3)
      expect(ActiveStorage::Attachment.where(record_type: 'ConversationPostFile')).not_to exist
      expect(ActiveStorage::Blob.unattached.count).to eq(3)
    end
  end

  it 'keeps everything when the delete is refused' do
    post = write(conversation, body: 'Mit Datei', files: [io_file])
    key = keys_of(post).first

    result = described_class.call(conversation: Conversation.find(conversation.id), current_user: User.find(reader.id))

    expect(result).not_to be_success
    expect(ConversationPostFile.where(conversation_post_id: post.id).count).to eq(1)
    expect(AttachmentDeletionRecord.count).to eq(0)
    expect(on_storage?(key)).to be(true)
    expect(enqueued_jobs.map { |job| job['job_class'] }).not_to include('ActiveStorage::PurgeJob')
  end
end
