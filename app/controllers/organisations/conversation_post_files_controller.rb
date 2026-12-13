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
    include FileStreaming
    include MediaRefusalResponse

    REVALIDATE = { public: false, must_revalidate: true }.freeze

    # The stream of a file, which says how long the file is and never ends well
    # without it. Rails drops the length of a streamed answer, and closes the
    # stream of one that failed after its first bytes like a complete one: a
    # browser would keep the half file and have it confirmed by its validator
    # from then on. Raised where the web server reads, the connection is dropped
    # before the promised length, and a browser throws such an answer away.
    # ⚠️ An EOFError: Puma ends the connection for it without a word (as for any
    # IOError or SystemCallError out of the body). For an error it does not
    # know it writes an answer of its own behind the bytes that are out, and
    # these would fill the file up to its length.
    module WholeFile
      def promise(length)
        @length = length
        @written = 0
      end

      def write(string)
        unless @response.committed?
          @response.headers['Content-Length'] = @length.to_s
          @response.commit!
        end
        @written += string.bytesize
        super
      end

      def each(&)
        super.tap { break_off unless @written == @length }
      end

      private

      def break_off
        Rails.logger.error("A file of #{@length} bytes ended after #{@written}")
        raise EOFError, 'the file ended before its length'
      end
    end

    # Rails streams to HTTP/1.1 alone, and that answer comes without the headers
    # every other one has (nosniff among them). Asked in HTTP/1.0, as a proxy in
    # front may do, a file of several pieces ended after the first. One kind of
    # answer for both: with its length a file needs nothing of the newer version.
    def self.make_response!(request)
      ActionController::Live::Response.create.tap { |response| response.request = request }
    end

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
      send_revalidated @file.file.blob
    end

    # An image only. Everything else has no picture, and its original is opened.
    def preview
      raise ActiveRecord::RecordNotFound unless @file.picture?

      send_revalidated stored!(@file.preview_blob)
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

    # A row can outlive its bytes. Asked before the validator, or the answer for
    # a file that is gone would be "unchanged".
    def stored!(blob)
      raise ActiveRecord::RecordNotFound unless blob&.service&.exist?(blob.key)

      blob
    end

    # Not stale?: what it adds to a validator reads the flash of the session,
    # and a picture that loads beside a page would use that message up.
    def send_revalidated(blob)
      expires_in 0, **REVALIDATE
      response.strong_etag = [@file.id, blob.id, blob.checksum]
      return head(:not_modified) if request.fresh?(response)

      # A part is asked for by somebody who holds the rest: of another file than
      # this one it is no use, and the whole file is the answer.
      held = request.headers['If-Range']
      request.delete_header('HTTP_RANGE') if held.present? && held != response.etag
      response.stream.extend(WholeFile).promise(blob.byte_size)
      send_file_bytes(blob)
    end

    # An answer without a file (404, 416, an error before the first byte) says
    # nothing about one, and nobody keeps it.
    def head(status, options = nil)
      unless status == :not_modified
        no_store
        %w[ETag Content-Disposition Accept-Ranges].each { |name| response.delete_header(name) }
      end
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
