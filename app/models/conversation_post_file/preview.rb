# frozen_string_literal: true

class ConversationPostFile
  # The small picture a page shows of a file that is an image: one fixed size,
  # made once and kept (ActiveStorage::VariantWithRecord), at the first request
  # for it. The ceilings and the note of a refused image hold as for every
  # variant (MediaLimits): they are prepended to the parent class.
  #
  # It differs from the parent in one thing: the NAME of the made file. Rails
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

    def transform_blob
      super { |made| yield made.merge(filename: "preview.#{variation.format.downcase}") }
    end
  end
end
