# frozen_string_literal: true

module Api
  module V1
    # A file of a message of a conversation over a token (API 1.28): the file
    # itself (show) and the small picture the web shows of an image (preview).
    # Read only, a read-only token included; no token writes or takes back a file.
    #
    # Every request walks the whole chain again, as the web's door does
    # (Organisations::ConversationPostFilesController): the conversation through
    # the reach of the token and the read rule (ConversationsController::Door),
    # the message through ConversationPost.visible_to inside it, the row through
    # the message, then ConversationPostFilePolicy, then the bytes on the
    # storage. Everything else is the one 404 of the conversations, as JSON: a
    # conversation the owner does not read, an organisation the token does not
    # reach with every project, an id of another message, a system entry, a file
    # taken back, bytes that are gone, and a preview of a file that has none or
    # whose image is not decoded (MediaLimits). Never a 403 and never a
    # redirect: a client gets no placeholder picture.
    #
    # How the bytes leave is the web's (ConversationFileDelivery): the length of
    # a whole file and a connection broken off where it ends short, a byte
    # range, the validator after the right, and a client that keeps the file
    # asks again before every use. An answer without a file carries no
    # validator, no name and no cache.
    class ConversationPostFilesController < BaseController
      include ConversationsController::Door
      include ConversationFileDelivery

      # A conversation deleted while its picture was being made: the row of the
      # picture finds no original any more.
      rescue_from ActiveRecord::InvalidForeignKey, with: :not_found
      # An image the instance does not decode has no picture here: the client
      # shows what it shows for a file without one.
      rescue_from MediaLimits::Refused, with: :not_found

      # GET /api/v1/conversations/:conversation_id/posts/:post_id/files/:id
      def show
        with_conversation(params[:conversation_id]) do |conversation, _organisation|
          file = file_in(conversation)
          send_revalidated(file, file.file.blob)
        end
      end

      # GET /api/v1/conversations/:conversation_id/posts/:post_id/files/:id/preview
      def preview
        with_conversation(params[:conversation_id]) do |conversation, _organisation|
          file = file_in(conversation)
          raise ActiveRecord::RecordNotFound unless file.picture?

          send_revalidated(file, stored!(file.preview_blob))
        end
      end

      private

      # The file the path names in a conversation the door opened, under its
      # tenant, found through the rule. Raises RecordNotFound or
      # Pundit::NotAuthorizedError (the one 404) for everything else.
      def file_in(conversation)
        authorize conversation, :show?
        post = ConversationPost.visible_to(current_user).where(conversation_id: conversation.id, kind: 'message')
                               .find(params[:post_id])
        file = post.conversation_post_files.find(params[:id])
        authorize file, :show?
        raise ActiveRecord::RecordNotFound unless file.file.attached?

        stored!(file.file.blob)
        file
      end

      # The 404 of BaseController, written here: FileStreaming's own (an empty
      # head) stands between the two and would answer without a body.
      def not_found
        forget_the_file
        render_error(error: 'not_found', status: :not_found)
      end

      # The type of the file goes as well: the streaming sets it before the
      # first read, and an error body after that is JSON.
      def forget_the_file
        super
        response.delete_header('Content-Type')
      end

      # The streaming of Rails answers without a body where it gives up before
      # the first byte (a range that does not fit: 416). Over a token every
      # answer without a file is a JSON body; a 304 stays empty.
      def head(status, options = nil)
        return super if status == :not_modified
        return not_found if status == :not_found

        forget_the_file
        render_error(error: Rack::Utils::SYMBOL_TO_STATUS_CODE.key(Rack::Utils.status_code(status)).to_s, code: 'invalid_input',
                     status: status)
      end
    end
  end
end
