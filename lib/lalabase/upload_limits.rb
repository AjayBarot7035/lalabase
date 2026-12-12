# frozen_string_literal: true

module Lalabase
  # The ONE owner of the numbers that bound what the regular upload doors take: the
  # files of a ticket, of a comment and of a document version, and those of a message
  # of a conversation. Same single-owner idea as MediaLimits: a second literal of a
  # number is a second limit, and the looser of the two is the limit.
  #
  # Until these limits existed the three doors took any number of files of any size.
  # Rack only stops at 128 file parts and 10 GB per body, and it writes every part to a
  # temporary file before the application sees the request; Active Storage then copies
  # each file to the disk the database lives on. One signed-in member could fill that
  # disk with a single request.
  #
  # Each layer asks here at its own point:
  #   Lalabase::UploadBodyLimit  the whole body, before anything parses it
  #   FileUploads::Batch         the files of one request, before anything is written:
  #                              how many, and each one's size; one over refuses all
  #   AttachedFileLimit          each file, when a record attaches it (the floor for
  #                              every writer, not only the doors)
  #
  # Not bounded here, each with a rule of its own: the codebase import (its archive
  # goes through the direct upload endpoint, DirectUploadsGuard, and its files reach
  # the validator as :archive_import, see FILE_ORIGINS), rich-text embeds
  # (RichTextEmbeds), profile pictures (UserAvatar), contract documents
  # (AiCredentialDocument) and the public demo (Lalabase::Demo, which is stricter).
  #
  # The numbers are a first setting, not a measurement of what people store. Check them
  # once against the sizes of the stored files (ActiveStorage::Blob byte_size of the
  # three carriers); every refusal is logged with its numbers for the same reason.
  #
  # Guards: spec/lib/lalabase/upload_limits_spec.rb (the numbers as decided),
  # spec/architecture/upload_limits_single_owner_spec.rb (nobody else spells them).
  module UploadLimits
    # Largest single file a ticket, a comment, a document version or a message of a
    # conversation takes.
    MAX_FILE_BYTES = 50.megabytes

    # Files one request may attach, by the record that carries them. A document version
    # holds one file, and its forms send one (`multiple: false`). A message of a
    # conversation (`conversation_post`) takes as many as a comment.
    MAX_FILES_PER_REQUEST = { ticket: 20, post: 20, document: 1, conversation_post: 20 }.freeze

    # Room for everything in a body that is not a file: the text of a ticket or a
    # comment, its rich-text markup, the other fields and the multipart framing. Rack
    # buffers non-file parts up to the same amount in memory
    # (RACK_MULTIPART_BUFFERED_UPLOAD_BYTESIZE_LIMIT, rack/multipart/parser.rb).
    NON_FILE_ALLOWANCE_BYTES = 16.megabytes

    # Largest body an upload door takes: two files at the limit and the rest of the
    # form. The forms send their files inside the body (direct upload is not started
    # for them), so this is also what one save of a browser may carry.
    MAX_REQUEST_BYTES = (2 * MAX_FILE_BYTES) + NON_FILE_ALLOWANCE_BYTES

    # Where the file a record attaches comes from, and so whether a limit holds it.
    # A person's upload (the default) is held to MAX_FILE_BYTES. Not held:
    #   :archive_import  the codebase import, whose archive is bounded at the direct
    #                    upload endpoint; the limits of its contents are a plan of their
    #                    own (CodebaseImport::UploadAssignmentService)
    #   :stock           a maintenance task that rewrites a file already stored, which
    #                    was taken before these limits (BmpAttachmentConversion)
    FILE_ORIGINS = %i[upload archive_import stock].freeze
    UNBOUNDED_ORIGINS = %i[archive_import stock].freeze

    # Name of the event every refusal is announced with, whichever layer refused.
    EVENT = 'refusal.upload_limits'

    module_function

    # The largest file a record takes from this origin, nil where none is set. An
    # unknown origin raises: a misspelt exception must not turn into no limit.
    def max_file_bytes(origin = :upload)
      raise ArgumentError, "unknown file origin #{origin.inspect}" unless FILE_ORIGINS.include?(origin)

      MAX_FILE_BYTES unless UNBOUNDED_ORIGINS.include?(origin)
    end

    # A number of bytes as the refusal texts name it, in whole megabytes.
    def megabytes(bytes)
      (bytes.to_f / 1.megabyte).ceil
    end

    # The two sizes the text of a refused body names, in the flash and on public/413.html.
    def request_numbers
      { file_mb: megabytes(MAX_FILE_BYTES), request_mb: megabytes(MAX_REQUEST_BYTES) }
    end

    # One event and one warning line per refusal, the same shape for every layer, so
    # the limits can be read against what was refused once they are live. Facts only:
    # no file name and no content.
    def announce_refusal(layer:, reason:, limit:, **facts)
      payload = { layer: layer, reason: reason, limit: limit, **facts }
      ActiveSupport::Notifications.instrument(EVENT, payload)
      Rails.logger.warn("[UploadLimits] upload refused: #{payload.map { |name, value| "#{name}=#{value}" }.join(' ')}")
    end
  end
end
