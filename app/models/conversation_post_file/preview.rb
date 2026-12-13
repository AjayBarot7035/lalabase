# frozen_string_literal: true

class ConversationPostFile
  # The small picture a page shows of a file that is an image: one fixed size,
  # made once and kept (ActiveStorage::VariantWithRecord), at the first request
  # for it. The ceilings and the note of a refused image hold as for every
  # variant (MediaLimits): they are prepended to the parent class.
  #
  # What it changes first of all is the NAME of the made file. Rails
  # names a variant after its original. A variant is a file of its own with an
  # entry of its own in the register of deletions, where it hangs on a
  # VariantRecord: the rule that keeps the name of a conversation's file out of
  # that register (AttachmentDeletionRecorder::NAMELESS_RECORD_TYPES) does not
  # know it, and the name would stand there through its variant. So the name
  # never reaches the made file.
  #
  # ⚠️ Every picture made of a file of a message is made here. blob.variant(...)
  # for such a file brings the name back.
  class Preview < ActiveStorage::VariantWithRecord
    # Twice the side of the tile, for a dense screen. Never a size of a request.
    TRANSFORMATIONS = { resize_to_limit: [400, 400] }.freeze

    def self.of(blob)
      new(blob, blob.variant(TRANSFORMATIONS).variation)
    end

    private

    # The gate of the ceilings reads the header. An image whose header is fine and
    # whose body is not stops the decoder in the middle, with an error of the image
    # library: for a reader that is an image that is not decoded, like the others.
    # What the storage or the database says stays what it is.
    #
    # The row of a made picture is committed before its bytes are stored. Where the
    # storage did not take them, no row is left: it would pass for a finished picture,
    # and the file would have none from then on.
    def transform_blob
      made = false
      super do |picture|
        made = true
        yield picture.merge(filename: "preview.#{variation.format.downcase}")
      end
    rescue MediaLimits::Refused, ActiveStorage::Error, ActiveRecord::ActiveRecordError, SystemCallError, IOError
      forget_unstored if made
      raise
    rescue StandardError
      raise MediaLimits::Refused.new(reason: MediaLimits::UNREADABLE) unless made

      forget_unstored
      raise
    end

    # Past the callbacks: no whole file was ever there, so nothing is purged and
    # the register of deletions gets no entry. UnattachedBlobPurgeJob takes the
    # blob, and with it a part a full disk kept.
    def forget_unstored
      return if record.nil? || stored?

      record.class.transaction do
        ActiveStorage::Attachment.where(record: record).delete_all
        record.delete
      end
    end

    # Stored means every byte, as its checksum says: a disk that ran full in the
    # middle keeps a part under the key, and that part is no picture. Read in
    # pieces and never into a temp file, which a full disk refuses as well.
    def stored?
      return false unless image.attached?

      digest = ActiveStorage.checksum_implementation.new
      image.service.download(image.key) { |piece| digest << piece }
      digest.base64digest == image.blob.checksum
    rescue ActiveStorage::Error
      false
    end
  end
end
