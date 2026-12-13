# frozen_string_literal: true

# What the specs of the files of a conversation message share: entries as a caller hands
# them over, the rows a write may leave, and what reached the storage.
#
#   RSpec.describe ... do
#     include UploadFiles
#     include ConversationFiles
module ConversationFiles
  # A queue that takes no job: the queue database is away. `error` is the class it raises
  # (Solid Queue wraps what its insert raises in SolidQueue::Job::EnqueueError).
  class RefusingQueueAdapter < ActiveJob::QueueAdapters::TestAdapter
    def initialize(error: ActiveRecord::ConnectionNotEstablished)
      super()
      @error = error
    end

    def enqueue(*) = raise(@error, 'queue database away')
    def enqueue_at(*) = raise(@error, 'queue database away')
  end

  # An entry that is no upload of a request: { io:, filename:, content_type: }.
  def io_file(bytes = 'Zeile eins', name = 'notiz.txt', type = 'text/plain')
    { io: StringIO.new(bytes), filename: name, content_type: type }
  end

  # How many rows a message with files can leave behind. Unscoped: asked with and without
  # a tenant. Paused for Prosopite: an example asks twice.
  def conversation_rows
    Prosopite.pause do
      [Conversation, ConversationPost, ConversationPostFile].to_h { |model| [model.name, model.unscoped.count] }
                                                            .merge('attachments' => ActiveStorage::Attachment.count, 'blobs' => ActiveStorage::Blob.count)
    end
  end

  # => the keys the block uploaded to the storage, oldest first. The storage of the test
  # environment is one directory for every process of a run, so "nothing is left" is asked
  # of the keys this example stored, never of a count of the files there.
  def uploaded_keys(&)
    keys = []
    ActiveSupport::Notifications.subscribed(->(*args) { keys << args.last[:key] }, 'service_upload.active_storage', &)
    keys
  end

  def on_storage?(key)
    ActiveStorage::Blob.service.exist?(key)
  end
end
