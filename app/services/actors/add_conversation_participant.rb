# frozen_string_literal: true

# Adds a person to a conversation ("+ Person" in its head).
#
# * Whoever reads the conversation may add (ConversationPolicy#add_participant?,
#   asked under the lock of the conversation row).
# * Only a person the form of a new conversation would offer the adder
#   (Conversations::Recipients: the active members they may see and the active
#   account admins). An id outside that list is refused like the id of
#   nobody: the answer tells nothing about who exists.
# * The newcomer reads everything written so far (the dialog says so) and
#   starts with nothing unread: their read mark stands at the system entry that
#   says they were added. An inbox row left from an earlier participation is
#   marked read, so it does not come back with old posts in its count; the next
#   message brings it back as for everybody. The entry, the row and the read
#   are the one step every way in takes (Conversations::BeginParticipation).
# * A system entry names the adder and the newcomer by id (ConversationPost),
#   no message: it notifies nobody and takes nobody's conversation out of
#   their archive. The open pages are told after the commit and ask for it
#   through the read rule; its timeline answer redraws the people.
#
# Lock order: the conversation row, then the participant rows, then the
# newcomer's notification row.
#
# Adding by an address (a person without an account, or one the adder may not
# see) is a second way in and does not go through here: the address form of the
# same panel sends an invitation for the conversation
# (Actors::InviteToConversation), and the person joins when it is accepted
# (Conversations::JoinByInvitation).
#
# `person:` is the person to add, or the id a request named; either way it is
# looked up among the people offered, never taken as it came.
module Actors
  class AddConversationParticipant < BaseActor
    include ConversationWrite

    def initialize(conversation:, person:, current_user:)
      super()
      @conversation = conversation
      @person = person
      @current_user = current_user
    end

    def record
      @entry
    end

    def perform
      under_conversation_lock(:add_participant?) do
        newcomer = offered_person || refuse!(:invalid_recipient)
        @entry = Conversations::BeginParticipation.call(
          conversation: @conversation, user: newcomer, author: current_user, added_by_id: current_user.id,
          system_event: ConversationPost::SystemEvents::PARTICIPANT_ADDED
        ) || refuse!(:already_participant)
      end
    end

    private

    def offered_person
      id = User.type_for_attribute(:id).cast(@person.respond_to?(:id) ? @person.id : @person)
      return unless id

      Conversations::Recipients.for(user: current_user, organisation: @conversation.organisation).find_by(id: id)
    end

    def enqueue_jobs
      signal_open_pages(@entry.position)
    end
  end
end
