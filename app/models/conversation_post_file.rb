# frozen_string_literal: true

# One file of a message of a conversation: a row per file, the file itself as
# an Active Storage attachment (`file`). The rows of a message are its
# conversation_post_files, in the order of `position` (1, 2, 3 inside each
# message), written together with the message and never changed afterwards.
#
# Who reads a file is the rule of its conversation: a row is reached through
# its message, and the message through ConversationPost.visible_to. This model
# has no reader of its own and no scope that finds rows past the message.
#
# Who writes one: Actors::PostToConversation, with the message, from blobs
# that Conversations::MessageFiles stored before the first lock of the write.
# The floor under every writer is the limit of each file (AttachedFileLimit,
# Lalabase::UploadLimits). The stored file type is the one Active Storage
# reads from the bytes where they carry a signature; for bytes that carry
# none (plain text) it is the one the sender names. That a system entry takes
# no file, and the counter files_count, are rules of the message
# (ConversationPost) and hold for rows written with it: a row created by
# itself for a post that is saved is asked neither.
#
# ⚠️ Neither foreign key of the table cascades: a row is removed through the
# model (destroy), so the attachment goes, the file is purged and the deletion
# register gets its entry (without the name of the file:
# AttachmentDeletionRecorder::NAMELESS_RECORD_TYPES). A message deleted at the
# database while it has file rows raises.
#
# The purge of the file is enqueued here after the commit, not by Active Storage
# (dependent: false): a queue that takes nothing then is reported and never
# raised, so a conversation that is deleted is not answered as "not deleted",
# and the files of the other rows are purged all the same. A blob whose purge
# was not enqueued has no attachment any more: UnattachedBlobPurgeJob takes it.
#
# ⚠️ A file leaves with its row. An update that replaces the file or takes it
# away is not saved, but `file.purge` and `file.detach` delete the attachment
# past the model: the row would stay without a file and the register without
# its entry. Never call them on a row; destroy the row.
#
# On purpose this model has no embeddings (no fragments), no extracted text
# and no activity trail (not Trackable): a conversation is not searched, not
# read by the assistant and not listed in a feed.
class ConversationPostFile < ApplicationRecord
  include AttachedFileLimit

  # Declared BEFORE acts_as_tenant, and held to the row's organisation by
  # same_organisation_references (see Conversation).
  TENANT_REFERENCES = %i[conversation_post].freeze

  belongs_to :conversation_post, inverse_of: :conversation_post_files

  acts_as_tenant(:organisation)

  has_one_attached :file, dependent: false
  after_destroy_commit :purge_file_later

  # A file keeps its message and its place in it, and a row keeps its file.
  attr_readonly :conversation_post_id, :position

  validates :position, numericality: { only_integer: true, greater_than: 0 }
  validates :file, presence: true
  limits_attached_file :file
  validate :same_organisation_references
  validate :file_stays, on: :update

  # Whether the file is shown as a picture: a raster image the image library of
  # this instance makes a small picture of (the list of Active Storage). An SVG,
  # a PDF and a video are files like any other. Asks the row of the blob, never
  # the bytes; the view and the door of the preview ask the same question.
  def picture?
    file.attached? && file.blob.variable?
  end

  # The stored blob of the small picture, made when it is asked for the first
  # time. Raises MediaLimits::Refused for an image that is not decoded; nil for a
  # made picture that lost its attachment.
  # ⚠️ Reads the bytes: never while a page is built.
  def preview_blob
    Preview.of(file.blob).processed.image&.blob
  end

  private

  # The attachment went with the row and is still held here, with its blob.
  # Every error is reported and none raised, in every environment: the row is
  # gone, and the blob has a second way out.
  def purge_file_later
    file_attachment&.blob&.purge_later
  rescue StandardError => e
    Rails.error.report(e, handled: true, severity: :warning, source: 'conversation_post_file.purge',
                          context: { conversation_post_file_id: id })
  end

  def file_stays
    errors.add(:file, :invalid) if attachment_changes.key?('file')
  end

  # The same check as in Conversation and ConversationPost, a copy on purpose.
  # Read without the tenant's scope: a message of another organisation must
  # fail, not read as "no row".
  def same_organisation_references
    TENANT_REFERENCES.each do |name|
      reflection = self.class.reflect_on_association(name)
      reference = association(name)
      target = reference.target
      owner = if target&.new_record? && !reference.stale_target?
                target.organisation_id
              else
                id = public_send(reflection.foreign_key)
                next if id.blank? || !will_save_change_to_attribute?(reflection.foreign_key)

                ActsAsTenant.without_tenant { reflection.klass.unscoped.where(id: id).pick(:organisation_id) }
              end
      errors.add(name, :invalid) unless owner && owner == organisation_id
    end
  end
end
