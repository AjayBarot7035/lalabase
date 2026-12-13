# frozen_string_literal: true

module Organisations
  # The files of the messages of a conversation: the file itself (show) and the
  # small picture a page shows of an image (preview). The one way to either.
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

    # The body of an answer that can end badly. Rails closes the stream of an
    # answer that failed after its first bytes like one that is complete, and a
    # browser would keep the half file and have it confirmed by its validator
    # from then on. Raised where the web server reads, the connection is dropped
    # without the end of the body, and a browser throws such an answer away.
    module Breakable
      class CutShort < StandardError; end

      def cut_short!
        @cut_short = true
      end

      def each(&)
        super.tap { raise CutShort, 'a file could not be read to its end' if @cut_short }
      end
    end

    # The login first, ahead of the language: choosing the language loads the
    # user, and a session that has timed out is thrown right there. The thread
    # this action runs in has no catch for it but the one around
    # authenticate_user! (FileStreaming).
    prepend_before_action :authenticate_user!
    # A preview is asked for by the page, also by one nobody looks at (a message
    # that arrived). It keeps no session alive and is no sign of the person.
    # Before the login, which is what moves the clock of the session.
    prepend_before_action :leave_the_session_clock, only: :preview
    skip_before_action :touch_last_seen, only: :preview
    # The organisation is the one of the address, and one the person is not an
    # active member of is not found (set_organisation). The session's
    # organisation says nothing here; asked first, it led to the picker.
    skip_before_action :load_tenant_from_session

    before_action :set_file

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

    private

    def set_file
      conversation = policy_scope(Conversation).find(params[:conversation_id])
      post = ConversationPost.visible_to(current_user).where(conversation_id: conversation.id, kind: 'message')
                             .find(params[:post_id])
      @file = post.conversation_post_files.find(params[:id])
      authorize @file, :show?
      raise ActiveRecord::RecordNotFound unless @file.file.attached?

      stored!(@file.file.blob)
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
      send_file_bytes(blob)
    end

    # Marked before the stream is closed (send_stream closes it on the way out).
    def send_stream(**)
      response.stream.extend(Breakable)
      super do |stream|
        yield stream
      rescue StandardError
        stream.cut_short!
        raise
      end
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

    def leave_the_session_clock
      request.env['devise.skip_trackable'] = true
    end
  end
end
