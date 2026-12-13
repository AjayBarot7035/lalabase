# frozen_string_literal: true

module Organisations
  # The files of the messages of a conversation: the file itself (show) and the
  # small picture a page shows of an image (preview). The one way to either.
  # And the one way to take a file back (destroy): its sender, while they read
  # the conversation (ConversationPostFilePolicy#destroy?,
  # Actors::WithdrawConversationPostFile), with the same 404 for everybody else.
  #
  # Who reads a file is the read rule of its conversation, asked at every
  # request and before anything is said about the file: the conversation through
  # policy_scope, the message through ConversationPost.visible_to inside it, the
  # row through the message, then ConversationPostFilePolicy. Everything else is
  # the 404 of a file that does not exist: somebody who does not take part (an
  # admin included), an ended participation, another organisation, an id from
  # another message, a file that is gone from the storage. Never a 403 and never
  # the way to the organisation picker.
  #
  # The addresses are plain ids. They hold no name, no signature and no key of
  # the storage, they never expire, and none of them opens a file by itself.
  #
  # The browser keeps a file and asks before every use (REVALIDATE): a 304 saves
  # the bytes, never the question whether the person still reads the
  # conversation. Unlike the images of the documentation there is no time in
  # which it may show one without asking: a participation that ended would not
  # end there. The validator is read after the right and after the file was
  # found, so a 304 is never an answer about a file that is closed or gone.
  class ConversationPostFilesController < BaseController
    # The stream, its length, HTTP/1.0 and the validator, shared with the door
    # of a token (Api::V1::ConversationPostFilesController).
    include ConversationFileDelivery
    include MediaRefusalResponse

    # The login first, ahead of the language: choosing the language loads the
    # user, and a session that has timed out is thrown right there. The thread
    # this action runs in has no catch for it but the one around
    # authenticate_user! (FileStreaming).
    prepend_before_action :authenticate_user!
    # A preview is asked for by the page, also by one nobody looks at (a message
    # that arrived). It keeps no session alive and is no sign of the person.
    prepend_before_action :leave_the_session, only: :preview
    skip_before_action :touch_last_seen, only: :preview
    # The organisation is the one of the address, and one the person is not an
    # active member of is not found (set_organisation). The session's
    # organisation says nothing here; asked first, it led to the picker.
    skip_before_action :load_tenant_from_session

    before_action :set_file, except: :destroy
    before_action :set_withdrawn_file, only: :destroy

    # A conversation deleted while its picture was being made: the row of the
    # picture finds no original any more.
    rescue_from ActiveRecord::InvalidForeignKey, with: :not_found

    def show
      send_revalidated @file, @file.file.blob
    end

    # An image only. Everything else has no picture, and its original is opened.
    def preview
      raise ActiveRecord::RecordNotFound unless @file.picture?

      send_revalidated @file, stored!(@file.preview_blob)
    end

    # Takes the file back. The answer draws the files of its message again in
    # the opening that asked (conversation_view), and nowhere else: nobody else
    # is told. A refusal under the lock (the participation ended meanwhile, the
    # file went with another request) is the 404 as well; an unexpected error a
    # 500 without its text.
    def destroy
      result = Actors::WithdrawConversationPostFile.call(file: @file, current_user: current_user)
      raise ActiveRecord::RecordNotFound if refused?(result)
      return head(:internal_server_error) unless result.success?

      @post = result.resource
      respond_to do |format|
        format.turbo_stream
        format.html do
          redirect_to organisation_conversation_path(current_organisation, @post.conversation_id), status: :see_other
        end
      end
    end

    private

    # The file through its message and its conversation, each through the read rule.
    def find_file
      conversation = policy_scope(Conversation).find(params[:conversation_id])
      post = ConversationPost.visible_to(current_user).where(conversation_id: conversation.id, kind: 'message')
                             .find(params[:post_id])
      post.conversation = conversation # the policy reads it, and it was just found
      post.conversation_post_files.find(params[:id])
    end

    def set_file
      @file = find_file
      authorize @file, :show?
      raise ActiveRecord::RecordNotFound unless @file.file.attached?

      stored!(@file.file.blob)
    end

    # Whether the bytes are still stored does not matter here: a row without
    # them is taken back like any other.
    def set_withdrawn_file
      @file = find_file
      authorize @file, :destroy?
    end

    def refused?(result)
      !result.success? && %i[forbidden file_gone].include?(result.code)
    end

    # An answer without a file (404, 416, an error before the first byte) says
    # nothing about one, and nobody keeps it.
    def head(status, options = nil)
      forget_the_file unless status == :not_modified
      super
    end

    # Read and never written back, the clock that Devise moves included. The
    # session is the cookie, and the first picture takes a moment to make: an
    # answer that arrives late would put back the session it was asked with.
    def leave_the_session
      request.session_options[:skip] = true
    end
  end
end
