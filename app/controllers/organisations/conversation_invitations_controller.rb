# frozen_string_literal: true

module Organisations
  # The invitations into a conversation that exists: an address sent from the
  # participants panel behind "+ Person" (`create`), and "Erneut einladen" at
  # the line of an invitation that expired (`resend`).
  #
  # The conversation is found through the rule (policy_scope), so somebody who
  # does not read it gets the 404 of a conversation that does not exist. Neither
  # door answers 403: whoever reads the conversation and may not invite (a
  # guest) is refused by the actor, and that refusal is the same 404 for an
  # address sent from the panel, whose form was never drawn for them.
  #
  # An address from the panel (Actors::InviteToConversation): the actor asks
  # ConversationPolicy#invite_guest? and asks it again under the lock of the
  # conversation row. The answer is the same for every address: the door looks
  # nothing up by it. It is drawn into the opening that asked (its
  # conversation_view token): the panel with its form empty again, the waiting
  # line, and the notice of somebody left alone, which an invitation that runs
  # ends (conversation-head opens the reply field by it). Never the reply field,
  # so a draft stays, and no header that makes a list ask again: no row of a
  # list shows an invitation. A refusal draws the panel alone, with the reason
  # at the form and the address as it was typed. Without a script the invitation
  # leads back to the conversation, and a refusal is the panel on its page. No
  # flash and no address of the answer names the address.
  #
  # "Erneut einladen": whoever reads the conversation gets the line as it
  # stands, whether or not anything was sent: a participant who may not invite
  # (a guest), an invitation accepted or withdrawn meanwhile, one of another
  # conversation. The line is what the reader may see anyway, and an empty frame
  # or an error page in its place would leave a stale button standing or blank
  # the line. The actor decides whether anything is sent, and asks
  # ConversationPolicy#invite_guest? again with the invitation locked. The
  # button stands in a frame of its own (the waiting line), so the answer is
  # that line drawn again: the reply field and its draft stay as they are.
  #
  # Both answers name the end of a period, so they run in the zone the page of
  # the conversation runs in, the reader's own (ReaderTimeZone): the line must
  # not say another time after the click than before it.
  class ConversationInvitationsController < BaseController
    include ReaderTimeZone
    include ViewportSwitchable
    include ConversationHead

    # The answer to an address sent from the panel, and the panel's own page.
    PANEL_ANSWER = 'organisations/conversation_participants/invitation'
    PANEL_PAGE = 'organisations/conversation_participants/new'

    before_action :set_viewport_mode, only: :create

    def create
      @conversation = readable_conversation
      authorize @conversation, :show?
      typed = typed_address
      result = Actors::InviteToConversation.call(conversation: @conversation, email: typed, current_user: current_user)
      return if answered_head_failure?(result)

      # Found again through the rule: the write locked the record, which drops
      # the people it was loaded with.
      @conversation = readable_conversation
      result.success? ? answer_invited(typed) : answer_refused(typed, result.errors.to_sentence)
    end

    def resend
      conversation = policy_scope(Conversation).find(params[:conversation_id])
      authorize conversation, :show?
      Actors::ResendConversationInvitation.call(conversation: conversation, invitation_id: params[:id].to_s,
                                                current_user: current_user)
      render partial: 'organisations/conversations/waiting', locals: { conversation: conversation }, layout: false
    end

    private

    def readable_conversation
      policy_scope(Conversation).with_people.find(params[:conversation_id])
    end

    # What the form named as the address, as it came. A form that is none (a
    # text in the place of its fields) names nothing; the actor refuses nothing
    # and every value that is no text.
    def typed_address
      form = params[:invitation]
      form[:email] if form.is_a?(ActionController::Parameters)
    end

    # What was typed, for the field of a refusal: text only, and as text the page can
    # hold. A part of a hand-made form can name a charset of its own, and drawn in that
    # one beside the page's own text it would be an error of the template. A charset
    # nothing converts leaves the field empty.
    def typed_again(typed)
      typed.encode(Encoding::UTF_8, invalid: :replace, undef: :replace) if typed.is_a?(String)
    rescue EncodingError
      nil
    end

    def answer_invited(typed)
      invited = Conversations::GuestInvitation.addresses([typed]).first
      respond_to do |format|
        format.turbo_stream do
          render PANEL_ANSWER, locals: { conversation: @conversation, written: true,
                                         panel: participants_panel_locals(@conversation, invited: invited) }
        end
        format.html do
          redirect_to organisation_conversation_path(current_organisation, @conversation),
                      status: :see_other, notice: t('controllers.conversation_invitations.create.invited')
        end
      end
    end

    def answer_refused(typed, reason)
      panel = participants_panel_locals(@conversation, invite_error: reason, invite_address: typed_again(typed))
      respond_to do |format|
        format.turbo_stream do
          render PANEL_ANSWER, status: :unprocessable_content,
                               locals: { conversation: @conversation, written: false, panel: panel }
        end
        format.html { render PANEL_PAGE, status: :unprocessable_content, locals: { panel: panel } }
      end
    end
  end
end
