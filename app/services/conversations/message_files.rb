# frozen_string_literal: true

# The files a message of a conversation is written with: checked when they are
# handed over, stored before the write takes its first lock, and gone again
# when the write does not commit. The one step both writers of a message use
# (Actors::PostToConversation, and Actors::StartConversation for the first
# message), which build the rows (conversation_post_files) from #blobs.
#
#   files = Conversations::MessageFiles.call(files: entries)   # checks, stores nothing
#   files.store!                                               # inside the transaction, before the lock
#   files.blobs                                                # one per entry, in their order
#
# An entry is an uploaded file of a request or `{ io:, filename:, content_type: }`.
# Anything else refuses them all as `invalid_file` before anything is looked
# up or stored: a string would be a signed blob id, and a blob somebody else
# uploaded is not this message's to carry. How many and how large:
# FileUploads::Batch (Lalabase::UploadLimits), which refuses them all too.
#
# Why the bytes are stored first. Active Storage copies a file after the commit
# of the record that attaches it. A storage that takes nothing at that moment
# would answer a message that is written as "not sent", and nothing after the
# commit of a conversation write may do that. So each file becomes a blob whose
# bytes are on the storage before the conversation row is locked (the row is
# never held while bytes travel), and the rows attach blobs, for which Active
# Storage copies nothing later.
#
# What a write that fails leaves: nothing. The blob rows are written in the
# caller's transaction and roll back with it, and for every key a removal of
# its bytes is registered with that transaction BEFORE the copy starts. A
# storage that refuses the bytes refuses the message (`files_not_stored`).
#
# The size an entry names is not trusted: the io of an entry is copied into a
# temporary file first, at most one byte over the limit, and the files are
# weighed again by what was read. The file type is the one Active Storage reads
# from the bytes. Each blob is analysed here as well, so the commit has no job
# to enqueue for it (a queue that takes nothing must not fail a written message).
#
# An instance passes through .call unchanged: the writer of a new conversation
# stores the files before its first lock and hands them on to the writer of the
# message, and each file is copied once.
#
# ⚠️ Not covered: a process that dies between the copy and the commit leaves
# bytes no row names. A caller that holds a transaction of its own around the
# writer and commits it after a refusal keeps blobs without an attachment,
# which UnattachedBlobPurgeJob removes after its grace period.
module Conversations
  # Actors::ActorError is defined in the file of Actors::BaseActor and cannot be
  # autoloaded by its own name: naming BaseActor loads it.
  Actors::BaseActor.name

  class MessageFiles
    CONTEXT = :conversation_post
    ENTRY_KEYS = %i[io filename content_type].freeze
    # What a storage that takes no bytes raises. Anything else is a bug and is
    # left to the writer's own handling of the unexpected.
    STORAGE_ERRORS = [SystemCallError, IOError, Timeout::Error, ActiveStorage::Error].freeze

    def self.call(files:)
      return files if files.is_a?(self)

      new(files: files).call
    end

    def initialize(files:)
      @files = files
      @blobs = nil
    end

    def call
      refuse!(:invalid_file) unless @files.is_a?(Array) && @files.all? { |file| upload?(file) || entry?(file) }
      FileUploads::Batch.call(context: CONTEXT, files: @files)
      self
    end

    delegate :empty?, :size, to: :@files

    # Copies every file to the storage and writes its blob row. Call it inside
    # the transaction of the write, before its first lock. A second call copies
    # nothing.
    def store!
      return @blobs if @blobs
      raise ArgumentError, "#{self.class.name}#store! needs the transaction of the write" unless transaction.open?

      sources = []
      @files.each { |file| sources << source_of(file) }
      FileUploads::Batch.call(context: CONTEXT, files: sources.map { |source| source.slice(*ENTRY_KEYS) })
      @blobs = sources.map { |source| stored_blob(source) }
    ensure
      sources&.each { |source| source[:spool]&.close! }
    end

    # The blobs of the stored files, in the order of the entries.
    def blobs
      @blobs || raise(ArgumentError, "#{self.class.name}#blobs before #store!")
    end

    private

    def upload?(file)
      file.respond_to?(:tempfile) && file.respond_to?(:original_filename)
    end

    def entry?(file)
      file.is_a?(Hash) && (file.keys - ENTRY_KEYS).empty? && file[:io].respond_to?(:read) && file[:filename].is_a?(String)
    end

    # => { io:, filename:, content_type: } with an io whose size is the bytes it
    # holds; :spool is the temporary file to remove afterwards.
    def source_of(file)
      if upload?(file)
        { io: file.tempfile, filename: file.original_filename.to_s, content_type: file.content_type }
      else
        spool = spooled(file[:io])
        { io: spool, filename: file[:filename], content_type: file[:content_type], spool: spool }
      end
    end

    # The bytes of an entry's io, read once: one byte over the limit is enough
    # to refuse it, so no more is read.
    def spooled(io)
      spool = Tempfile.new('conversation-message-file', binmode: true)
      io.rewind if io.respond_to?(:rewind)
      IO.copy_stream(io, spool, Lalabase::UploadLimits.max_file_bytes(:upload) + 1)
      spool.rewind
      spool
    rescue StandardError
      spool&.close!
      raise
    end

    def stored_blob(source)
      key = ActiveStorage::Blob.generate_unique_secure_token
      remove_bytes_on_rollback(key)
      source[:io].rewind
      blob = ActiveStorage::Blob.create_and_upload!(key: key, io: source[:io], filename: source[:filename],
                                                    content_type: source[:content_type])
      analyse(blob)
      blob
    rescue *STORAGE_ERRORS => e
      Rails.error.report(e, handled: true, context: { step: 'conversation message files: store' })
      refuse!(:files_not_stored)
    end

    # Registered before the copy, so a copy that breaks halfway is removed too.
    def remove_bytes_on_rollback(key)
      service = ActiveStorage::Blob.service
      transaction.after_rollback do
        service.delete(key)
      rescue StandardError => e
        Rails.error.report(e, handled: true, context: { step: 'conversation message files: remove after rollback' })
      end
    end

    # What Active Storage would do after the commit, by a job for a picture, a
    # film or a sound. A file that cannot be analysed counts as analysed, with
    # nothing known about it.
    def analyse(blob)
      blob.analyze
    rescue ActiveRecord::ActiveRecordError
      raise
    rescue StandardError => e
      Rails.error.report(e, handled: true, context: { step: 'conversation message files: analyse' })
      blob.update!(metadata: blob.metadata.merge(analyzed: true))
    end

    def transaction
      ActiveRecord::Base.current_transaction
    end

    def refuse!(code)
      raise Actors::ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
