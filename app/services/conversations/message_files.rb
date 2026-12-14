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
#   files.written!                                             # they hang on a message now
#
# An entry is an uploaded file of a request or `{ io:, filename:, content_type: }`.
# Anything else refuses them all as `invalid_file` before anything is looked
# up or stored: a string would be a signed blob id, and a blob somebody else
# uploaded is not this message's to carry. An uploaded file is one by its
# class: an object that only answers like one would name its own size. A name
# or a type that cannot be stored (a NUL byte, no name, bytes that are no
# text) is `invalid_file` too. How many and how large: FileUploads::Batch
# (Lalabase::UploadLimits), which refuses them all too.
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
# storage that refuses the bytes refuses the message (`files_not_stored`), and
# so does an entry whose io cannot be read while it is copied. What is
# reported then is the error of the storage: on a disk its path with the key
# of a file that is removed again, never the name of a file.
#
# The size an entry names is not trusted: the io of an entry is copied into a
# temporary file first, at most one byte over the limit, and the files are
# weighed again by what was read. (An uploaded file of a request is the
# temporary file the server wrote, and is weighed as it lies there.) An io
# that cannot go back, a pipe, is read from where it stands.
#
# The file type: Active Storage reads it from the bytes where they carry a
# signature (a picture, a PDF). Bytes that carry none (plain text, HTML, a
# script) keep the type that was named, then the one their name ends in: for
# such a file the stored type is the sender's word, and a door that serves it
# must not trust it. Each blob is analysed here as well, so the commit has no
# job to enqueue for it (a queue that takes nothing must not fail a written
# message).
#
# An instance passes through .call unchanged: the writer of a new conversation
# stores the files before its first lock and hands them on to the writer of the
# message, and each file is copied once. Once a message is written with them
# (#written!) they are no entries of another message: .call refuses the
# instance as `invalid_file`. That word goes with the transaction it is said
# in. What the step remembers of the copy goes with the transaction as well:
# used again after a rollback it copies again, and an io that was read then
# and cannot go back (a pipe, an object that only reads) refuses.
#
# ⚠️ Not covered: a process that dies between the copy and the commit leaves
# bytes no row names. So does a rollback in which a model's own after_rollback
# hook raises: Rails runs the hooks of the records first and skips what was
# registered with the transaction. A caller that holds a transaction of its
# own around the writer and commits it after a refusal keeps blobs without an
# attachment, which UnattachedBlobPurgeJob removes after its grace period. An
# error only the client of an object storage knows is none of STORAGE_ERRORS:
# the write fails as unexpected, and its rollback removes the bytes all the same.
# An entry is held to what a request or a careful caller hands over: an
# uploaded file that code built around an io of its own is weighed by what
# that io says, and an io that cannot say its size (a closed file), or a name
# in a binary encoding on a file over the limit, raises where the entries are
# weighed.
module Conversations
  # Actors::ActorError is defined in the file of Actors::BaseActor and cannot be
  # autoloaded by its own name: naming BaseActor loads it.
  Actors::BaseActor.name

  class MessageFiles
    CONTEXT = :conversation_post
    ENTRY_KEYS = %i[io filename content_type].freeze
    # What a request hands over as a file (the second in tests).
    SENT_BY_A_REQUEST = %w[ActionDispatch::Http::UploadedFile Rack::Test::UploadedFile].freeze
    # What a storage that takes no bytes raises. Anything else is a bug and is
    # left to the writer's own handling of the unexpected.
    STORAGE_ERRORS = [SystemCallError, IOError, Timeout::Error, ActiveStorage::Error].freeze

    # `context` names the limits of FileUploads::Batch (a ticket comment over a
    # token stores its files through this step as well, context :post).
    def self.call(files:, context: CONTEXT)
      return files.for_one_message if files.is_a?(self)

      new(files: files, context: context).call
    end

    def initialize(files:, context: CONTEXT)
      @context = context
      @files = files
      @blobs = nil
      @written = false
      @read = []
    end

    def call
      refuse!(:invalid_file) unless @files.is_a?(Array) && @files.all? { |file| upload?(file) || entry?(file) }
      FileUploads::Batch.call(context: @context, files: @files)
      self
    end

    delegate :empty?, to: :@files

    # => self, unless a message was written with these files already.
    def for_one_message
      refuse!(:invalid_file) if @written
      self
    end

    # The writer says that its message stands with these files. The word goes
    # with the transaction it is said in, a savepoint too: a message that
    # rolled back was not written, with a file or without.
    def written!
      @written = true
      transaction.after_rollback { @written = false }
    end

    # Copies every file to the storage and writes its blob row. Call it inside
    # the transaction of the write, before its first lock. A second call copies
    # nothing.
    def store!
      return @blobs if @blobs
      raise ArgumentError, "#{self.class.name}#store! needs the transaction of the write" unless transaction.open?

      sources = []
      @files.each { |file| sources << source_of(file) }
      FileUploads::Batch.call(context: @context, files: sources)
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
      SENT_BY_A_REQUEST.include?(file.class.name) && name?(file.original_filename) && type?(file.content_type)
    end

    def entry?(file)
      file.is_a?(Hash) && (file.keys - ENTRY_KEYS).empty? && file[:io].respond_to?(:read) &&
        name?(file[:filename]) && type?(file[:content_type])
    end

    def name?(name)
      text?(name) && name.strip.present?
    end

    def type?(type)
      type.nil? || text?(type)
    end

    # A string the database can hold: bytes that read as UTF-8, none of them
    # NUL (asked of the bytes: another encoding, UTF-16, is refused by them).
    def text?(value)
      value.is_a?(String) && value.dup.force_encoding(Encoding::UTF_8).valid_encoding? && !value.b.include?("\0")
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
      rewind(io)
      @read << io
      IO.copy_stream(io, spool, Lalabase::UploadLimits.max_file_bytes(:upload) + 1)
      spool.rewind
      spool
    rescue *STORAGE_ERRORS => e
      spool&.close!
      not_stored!(e, 'read')
    rescue StandardError
      spool&.close!
      raise
    end

    # An io that cannot go back (a pipe, an object that only reads) is read
    # from where it stands, once: a second read would find nothing and store an
    # empty file.
    def rewind(io)
      return if went_back?(io)

      raise IOError, 'an io that cannot go back was read before' if @read.any? { |seen| seen.equal?(io) }
    end

    def went_back?(io)
      return false unless io.respond_to?(:rewind)

      io.rewind
      true
    rescue Errno::ESPIPE
      false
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
      not_stored!(e, 'store')
    end

    def not_stored!(error, step)
      Rails.error.report(error, handled: true, context: { step: "conversation message files: #{step}" })
      refuse!(:files_not_stored)
    end

    # Registered before the copy, so a copy that breaks halfway is removed too.
    # What was remembered goes as well: the blobs are no rows any more.
    def remove_bytes_on_rollback(key)
      service = ActiveStorage::Blob.service
      transaction.after_rollback do
        @blobs = nil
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
