# frozen_string_literal: true

# What the specs of the upload limits (Lalabase::UploadLimits) share: files of a chosen
# size, what is stored and what was announced. "A refusal stores nothing" is worth as much
# as the list of tables behind it, so that list stands once.
#
#   RSpec.describe ... do
#     include UploadFiles
module UploadFiles
  def text_upload(bytes = 1, name = 'notiz.txt')
    Rack::Test::UploadedFile.new(StringIO.new('x' * bytes), 'text/plain', original_filename: name)
  end

  # A blob of a claimed size, without bytes in the storage: what a signed id can name.
  def blob_claiming(byte_size)
    ActiveStorage::Blob.create!(key: SecureRandom.base36(28), filename: 'film.mov', content_type: 'video/quicktime',
                                byte_size: byte_size, checksum: Digest::MD5.base64digest('x'), service_name: 'test',
                                metadata: { identified: true, analyzed: true })
  end

  # Paused for Prosopite where several files are stored: Active Storage runs its callbacks
  # once per file (the attachment, the touch of its record), bounded by
  # Lalabase::UploadLimits::MAX_FILES_PER_REQUEST.
  def per_file(&) = Prosopite.pause(&)

  # How many rows every carrier of files has. Paused for Prosopite: an example asks twice.
  def stored_rows
    Prosopite.pause do
      [Ticket, Post, Document, TicketDocument, PostDocument, DocumentVersion, ConversationPost, ConversationPostFile,
       ActiveStorage::Blob]
        .index_with(&:count)
    end
  end

  # => the payloads of the refusals announced while the block ran, oldest first.
  def upload_refusals(&)
    events = []
    ActiveSupport::Notifications.subscribed(->(*args) { events << args.last }, Lalabase::UploadLimits::EVENT, &)
    events
  end
end
