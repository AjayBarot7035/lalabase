# frozen_string_literal: true

# How a file of a conversation message, or the small picture of one, leaves the
# instance: the same for the page (Organisations::ConversationPostFilesController)
# and for a token (Api::V1::ConversationPostFilesController). It decides nothing
# about rights: each door finds the file through the read rule of its
# conversation, and only then calls stored! and send_revalidated.
#
# The browser or client keeps a file and asks before every use (REVALIDATE): a
# 304 saves the bytes, never the question whether the person still reads the
# conversation. The validator is read after the right and after the file was
# found, so a 304 is never an answer about a file that is closed or gone.
#
# What a door answers without a file (a 404, a 416, an error before the first
# byte) is its own: the page an empty status, a token a JSON body. Both first
# forget the file (forget_the_file), so such an answer says nothing about one
# and nobody keeps it.
module ConversationFileDelivery
  extend ActiveSupport::Concern
  include FileStreaming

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

  class_methods do
    # Rails streams to HTTP/1.1 alone, and that answer comes without the headers
    # every other one has (nosniff among them). Asked in HTTP/1.0, as a proxy in
    # front may do, a file of several pieces ended after the first. One kind of
    # answer for both: with its length a file needs nothing of the newer version.
    def make_response!(request)
      ActionController::Live::Response.create.tap { |response| response.request = request }
    end
  end

  private

  # A row can outlive its bytes. Asked before the validator, or the answer for
  # a file that is gone would be "unchanged".
  def stored!(blob)
    raise ActiveRecord::RecordNotFound unless blob&.service&.exist?(blob.key)

    blob
  end

  # Not stale?: what it adds to a validator reads the flash of the session,
  # and a picture that loads beside a page would use that message up.
  #
  # @param file [ConversationPostFile] the row the door found through the rule
  # @param blob [ActiveStorage::Blob] its original or its small picture, stored!
  def send_revalidated(file, blob)
    expires_in 0, **REVALIDATE
    response.strong_etag = [file.id, blob.id, blob.checksum]
    return head(:not_modified) if request.fresh?(response)

    # A part is asked for by somebody who holds the rest: of another file than
    # this one it is no use, and the whole file is the answer.
    held = request.headers['If-Range']
    request.delete_header('HTTP_RANGE') if held.present? && held != response.etag
    response.stream.extend(WholeFile).promise(blob.byte_size)
    send_file_bytes(blob)
  end

  # Before an answer that carries no file: nothing names one, nobody keeps it.
  def forget_the_file
    no_store
    %w[ETag Content-Disposition Accept-Ranges].each { |name| response.delete_header(name) }
  end
end
