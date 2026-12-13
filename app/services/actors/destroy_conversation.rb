# frozen_string_literal: true

# Deletes a conversation for everybody in it ("Unterhaltung löschen", the last
# item of the "···" in its head).
#
# * Who may is ConversationPolicy#destroy?, asked under the lock of the
#   conversation row: the creator while they read it, and once the creator is
#   no active member of the organisation any more, every participant who reads
#   it, a guest too. Nobody else: no account admin who takes no part, no
#   operator, no job. A refusal is :forbidden, and so is a conversation that
#   went while this waited for the lock (two deletes at once): the door answers
#   both like a conversation that does not exist.
# * What goes and what stays is the model's: Conversation#destroy is the one
#   way to delete a conversation, and this is its one caller outside the models
#   (spec/architecture/conversation_delete_path_guard_spec.rb).
# * Nothing else happens: no mail, no activity, no signal to the pages that are
#   open, and no job and no entry in the register of deletions but those of the
#   files of its messages (one entry and one purge job each). The page of
#   another participant leaves at its next question, answered with the 404 of
#   the conversation.
#
# Lock order: the conversation row, then what its destroy deletes (the
# participant rows, the proposals, the notification rows).
module Actors
  class DestroyConversation < BaseActor
    include ConversationWrite

    def initialize(conversation:, current_user:)
      super()
      @conversation = conversation
      @current_user = current_user
    end

    # A delete leaves no record.
    def record
      nil
    end

    def perform
      under_conversation_lock(:destroy?) { @conversation.destroy! }
    end

    private

    # A second delete that waited for the first finds no row to lock: the
    # refusal of somebody who may not delete, not an error of its own.
    def lock_conversation!
      super
    rescue ActiveRecord::RecordNotFound
      refuse!(:forbidden)
    end
  end
end
