# frozen_string_literal: true

module Organisations
  # A reply in a conversation.
  #
  # The conversation is found through the rule (policy_scope), so a reply into a
  # conversation somebody does not read, or no longer reads, answers 404 and
  # writes nothing: also from a page that was open when the access went.
  # Actors::PostToConversation asks the policy again under the conversation lock.
  #
  # A reply reads only what its page showed: the form carries seen_up_to, the id
  # of the newest post the reader was shown, and `after`, the position of the
  # newest post on the page. The answer appends what stands behind that
  # position, the new post and whatever others wrote in the meantime, in the
  # order of the conversation, and a fresh reply field (#shown_after_reply).
  class ConversationPostsController < BaseController
    include ViewportSwitchable
    include ConversationMessageFiles

    # On the answer to a reply: the id of the post it wrote. The answer is one
    # page of posts (Conversations::Timeline), and after a long gap it stops
    # before the reply: a live answer draws the rest, the reply among them.
    # The page keeps this id, so it does not take its own reply for a post
    # that arrived by itself (conversation_live_controller), and the read of
    # the reply stays the person's. Until 2026-11-30 it went out as the page's.
    # The open list of the conversations reads it too: a reply that was written
    # makes it ask for its rows once (conversation_list_live_controller).
    SENT_HEADER = 'X-Conversation-Sent'

    include ReaderTimeZone

    before_action :set_viewport_mode
    before_action :set_conversation

    def create
      authorize @conversation, :create_post?
      result = Actors::PostToConversation.call(conversation: @conversation, params: { body: body },
                                               current_user: current_user, seen_up_to: params[:seen_up_to].presence,
                                               files: message_files(:post))
      return refused(result) unless result.success?

      after = shown_position(result.resource)
      @page = Conversations::Timeline.call(conversation: @conversation, user: current_user, after: after, files: true)
      @conversation = policy_scope(Conversation).with_people.find(@conversation.id) if @page.audience_changed?
      @seen_up_to = shown_after_reply(after)
      response.set_header(SENT_HEADER, result.resource.id)
      respond_to do |format|
        format.turbo_stream
        format.html { redirect_to organisation_conversation_path(current_organisation, @conversation), status: :see_other }
      end
    end

    private

    def set_conversation
      @conversation = policy_scope(Conversation).find(params[:conversation_id])
    end

    def body
      value = params.dig(:post, :body)
      value.is_a?(String) ? value : nil
    end

    # The position the page had shown, as the form says it; without a usable one
    # the answer is the new post alone.
    def shown_position(post)
      params[:after].to_s.match?(/\A\d{1,18}\z/) ? params[:after] : post.position - 1
    end

    # What the fresh reply field names as shown (seen_up_to). The answer is the
    # reader's own action, and what it draws counts as shown: but only on top
    # of a page whose posts the reader had all seen, which is when their read
    # mark has reached the position the answer continues from (this reply moved
    # it up to the post it named, or the page said what stood on screen). A
    # page that also held posts which only arrived (a live answer draws, it
    # does not show) keeps naming what the form named. Until 2026-11-30 the
    # field named the newest post of the answer whatever stood in between, and
    # the NEXT reply booked a read past messages nobody had looked at.
    def shown_after_reply(after)
      return @page.items.last&.id if @conversation.read_position_of(current_user) >= after.to_i

      seen = params[:seen_up_to]
      seen.is_a?(String) ? seen.presence : nil
    end

    # The text stays in the field and the reason stands beside it; the files
    # stay in the field the page holds (ConversationMessageFiles). Without a
    # script the page is drawn anew and cannot keep them: the alert says so.
    # The alert travels in the session cookie, so it carries only the fixed
    # sentences of the writer's own refusals; a refusal of the files names a
    # file and becomes "not sent".
    def refused(result)
      @error = result.errors.to_sentence
      @body = body.to_s
      kept = keep_message_files(:post)
      respond_to do |format|
        format.turbo_stream { render :refused, status: :unprocessable_content }
        format.html do
          reason = own_refusal?(result) ? @error : t('views.organisations.conversations.composer.not_sent')
          alert = [reason, (t('views.organisations.conversations.files.reselect') if kept[:reselect])]
          redirect_to organisation_conversation_path(current_organisation, @conversation),
                      alert: alert.compact.join(' '), status: :see_other
        end
      end
    end

    # A refusal of Actors::PostToConversation itself (services.actors.conversations.<code>):
    # a fixed sentence that names nothing the reply carried.
    def own_refusal?(result)
      result.code.present? && I18n.exists?("services.actors.conversations.#{result.code}")
    end
  end
end
