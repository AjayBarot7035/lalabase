# frozen_string_literal: true

# Checks the files of one request before anything is written: how many there are and how
# large each one is, against Lalabase::UploadLimits. All or nothing: one file too many or
# one file too large refuses the whole request, so a write never keeps half of what was
# sent and the person never sends the other half again on top of it.
#
#   files = FileUploads::Batch.call(context: :post, files: permitted[:post_document_files])
#
# Returns the files to store, blank entries dropped (a multiple file field sends an empty
# string next to its files). Raises FileUploads::Batch::Refused, an Actors::ActorError, so
# an actor answers it as a failure with its message and code.
#
# Measured: an uploaded file by its size (Rack has written it to a temporary file before
# this runs), a signed blob id by the size recorded at its blob, an entry
# `{ io:, filename:, content_type: }` by the size its io names. A value it cannot measure
# (a signed id that names no blob) is counted and left to AttachedFileLimit, the rule of
# each model under this check.
#
# The layers in front of it and behind it: Lalabase::UploadLimits.
module FileUploads
  # Actors::ActorError is defined in the file of Actors::BaseActor and cannot be
  # autoloaded by its own name: naming BaseActor loads it.
  Actors::BaseActor.name

  class Batch
    class Refused < Actors::ActorError; end

    def self.call(context:, files:)
      new(context: context, files: files).call
    end

    def initialize(context:, files:)
      raise ArgumentError, "files must be a list, not #{files.class}" unless files.nil? || files.is_a?(Array)

      @context = context
      @max_files = Lalabase::UploadLimits::MAX_FILES_PER_REQUEST.fetch(context)
      @max_bytes = Lalabase::UploadLimits.max_file_bytes(:upload)
      @files = Array(files).compact_blank
    end

    def call
      refuse_count if @files.size > @max_files
      @files.each do |file|
        size = byte_size(file)
        refuse_size(file, size) if size && size > @max_bytes
      end
      @files
    end

    private

    def byte_size(file)
      if file.is_a?(String)
        ActiveStorage::Blob.find_signed(file)&.byte_size
      elsif file.is_a?(Hash)
        file[:io].size if file[:io].respond_to?(:size)
      elsif file.respond_to?(:tempfile)
        file.size
      end
    end

    def filename(file)
      return file[:filename].to_s if file.is_a?(Hash)

      file.is_a?(String) ? ActiveStorage::Blob.find_signed(file)&.filename.to_s : file.original_filename.to_s
    end

    def refuse_count
      announce(:too_many_files, @max_files, count: @files.size)
      refuse(:too_many_files, count: @max_files, chosen: @files.size)
    end

    def refuse_size(file, size)
      announce(:file_too_large, @max_bytes, byte_size: size)
      refuse(:file_too_large, filename: filename(file), size_mb: Lalabase::UploadLimits.megabytes(size),
                              max: Lalabase::UploadLimits.megabytes(@max_bytes))
    end

    def announce(reason, limit, **facts)
      Lalabase::UploadLimits.announce_refusal(layer: :batch, reason: reason, limit: limit, context: @context, **facts)
    end

    def refuse(reason, **values)
      raise Refused.new(I18n.t("services.file_uploads.refusals.#{reason}", **values), code: reason)
    end
  end
end
