# frozen_string_literal: true

# Who may do what with a file of a message. No rule of its own, like
# ConversationPolicy: a file is read by whoever reads the conversation it was
# sent in (Conversation.visible_to), and by nobody else. No admin of the
# account, no right on the label of the conversation and no authorship opens
# it: whoever sent a file and left the conversation does not read it any more.
#
# spec/architecture/conversation_visibility_guard_spec.rb reads this file for
# the terms that must not stand in the rule.
class ConversationPostFilePolicy < ApplicationPolicy
  def show?
    record.conversation_post.conversation.visible_to?(user)
  end

  # Taking a file back: whoever sent it, while they read the conversation. Not
  # whoever started the conversation, and not a participant who reads the file.
  # The door asks it, and Actors::WithdrawConversationPostFile again under the
  # lock of the conversation.
  def destroy?
    show? && record.conversation_post.user_id == user.id
  end
end
