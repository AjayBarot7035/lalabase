# frozen_string_literal: true

# What every actor that writes into a conversation does the same way, in one
# place: the lock of the conversation row, the question to ConversationPolicy
# under that lock, the refusal, and the signal to the open pages after the
# commit. Until 2026-12-12 each of the ten actors that include it carried its
# own copy of these lines, and the lock order ("the conversation row first")
# was a sentence every one of them had to keep by hand.
#
# No actor: a module the actors of a conversation include (listed in the
# contract guard, spec/services/actors/actor_contract_guard_spec.rb, which holds
# it to owning nothing BaseActor defines: no #call, #perform or #record, and no
# private step of the template). It reads `@conversation` and `current_user` of
# the actor it is included in.
#
# What stays with each actor: which question it asks, what it writes under the
# lock, and whether it signals. Not here on purpose: a write that locks an
# invitation before any conversation (Actors::ResendConversationInvitation,
# Actors::AcceptInvitation) and the end of a membership
# (ConversationParticipationRelease), which lock in an order of their own.
# Actors::InviteToConversation locks an invitation first as well and still
# includes the module: it takes this lock and asks its question inside the
# block of Conversations::GuestInvitation, once the address and the invitation
# rows are held.
module Actors
  module ConversationWrite
    private

    # Runs the block under the tenant of the conversation and the lock of its
    # row, after ConversationPolicy answered `question` with yes there. The lock
    # comes first: what the policy reads (the participant rows, the membership)
    # is asked once nothing can change the conversation beside this write. A no
    # is the refusal :forbidden, which a door answers as the 404 of a
    # conversation that does not exist.
    def under_conversation_lock(question)
      ActsAsTenant.with_tenant(@conversation.organisation) do
        lock_conversation!
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).public_send(question)

        yield
      end
    end

    # The first lock of every write of a conversation: its row, then participant
    # rows, then the open successor proposal, then notification rows.
    def lock_conversation!
      @conversation.lock!('FOR NO KEY UPDATE')
    end

    # After the commit: the pages that show this conversation learn that
    # something was written at `position`, by a stamp and nothing else
    # (Conversations::LiveSignal). Each asks for it through the read rule.
    def signal_open_pages(position)
      conversation_id = @conversation.id
      enqueue_after_commit do
        Conversations::LiveSignal.call(conversation_id: conversation_id, position: position)
      end
    end

    # A domain refusal by its code, with the sentence of that code
    # (services.actors.conversations.<code>).
    def refuse!(code)
      raise ActorError.new(I18n.t("services.actors.conversations.#{code}"), code: code)
    end
  end
end
