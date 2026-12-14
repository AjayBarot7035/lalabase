# frozen_string_literal: true

# The one rule of a comment written through a token: the MCP tool post_comment
# and POST /api/v1/tickets/:ticket_id/posts both write through it, so the two
# surfaces cannot drift apart again (before REST R3a, REST took every body as
# HTML and checked neither its encoding nor NUL bytes).
#
# Entry point: parse
#
# Three steps, because the callers authorize in between (cut like
# TimeSessions::Booking): `parse` checks the format and the body and converts
# a plain body, `build` makes the unsaved post on a ticket the caller has found
# readable, through Actors::SavePost (the web form's write: the post_added
# activity, the notifications, the author's read marks, the embedding), and
# `save` writes it once the caller has authorized the post (:create?). Rights
# stay with the callers; this object holds none.
#
# The body arrives as ActionText HTML (format html, the default, stored as
# sent) or as literal text (format plain): Posts::PlainTextBody escapes it and
# turns line breaks into paragraphs and <br>, so body_text comes back as the
# client sent it, up to its blank lines: line endings become LF, blank lines at
# the edges are dropped, and a run of blank lines inside (a line of only spaces
# and tabs counts as blank) comes back as one. A body that is no string is
# taken as its text (`to_s`), as both surfaces always did.
module Posts
  class Comment
    # The body formats a client may name.
    FORMATS = %w[html plain].freeze
    DEFAULT_FORMAT = 'html'
    PLAIN_FORMAT = 'plain'

    # Why `parse` turns a comment away, in the order it checks. Each caller
    # words it for its surface.
    REFUSALS = %i[format_not_string format_unknown body_invalid_utf8 body_nul body_empty].freeze

    attr_reader :refusal

    # `format` absent is html; given, it must be one of FORMATS as a String.
    def self.parse(body:, format: DEFAULT_FORMAT, is_private: nil, visible_to_user_id: nil)
      new(body: body, format: format, is_private: is_private, visible_to_user_id: visible_to_user_id)
    end

    def initialize(body:, format:, is_private:, visible_to_user_id:)
      @format = format
      @attributes = { is_private: [true, 'true'].include?(is_private), visible_to_user_id: visible_to_user_id }
      @refusal = refusal_for(body.to_s)
    end

    def refused?
      !@refusal.nil?
    end

    def plain?
      @format == PLAIN_FORMAT
    end

    # The unsaved post on `ticket`, for the caller's :create? check: the actor
    # builds it before it saves, so the policy sees the post it is asked about.
    # An empty body can be built, the model refuses it on save; a body the rule
    # could not read (format, encoding, NUL) cannot.
    def build(ticket:, current_user:)
      raise ArgumentError, "unreadable comment: #{@refusal}" if @content.nil?

      @actor = Actors::SavePost.new(ticket: ticket, current_user: current_user,
                                    params: { content: @content, **@attributes })
      @actor.record
    end

    # => Actors::BaseActor::Result. A model refusal (an empty content, an
    # addressee outside the organisation) comes back as :validation_failed,
    # nothing written.
    #
    # A failure after the commit (an after_commit callback or a job enqueue
    # that raised) leaves the comment written, yet BaseActor answers it as
    # :internal_error where it does not re-raise, having logged it. It counts
    # as saved here: answered as a failure, it would be retried, and a retry
    # with the same Idempotency-Key, whose store keeps only successes, would
    # write the comment a second time. A rollback marks the post new again, so
    # a persisted post was committed.
    def save(files: [])
      raise ArgumentError, 'build the comment before saving it' if @actor.nil?

      return save_with_uploads(files) if files.any?

      result = @actor.call
      return result if result.success? || !@actor.record.persisted?

      Actors::BaseActor::Result.new(success: true, resource: @actor.record)
    end

    private

    # The bytes are copied before the comment is written, so a storage that
    # takes none refuses the comment (Conversations::MessageFiles). Comment and
    # files are one savepoint: a failure of either leaves neither, and the
    # rollback removes the copied bytes, whatever transaction the caller holds
    # around it (the API holds one with its Idempotency-Key). Nothing has
    # committed here, so every failure of the actor counts as one.
    def save_with_uploads(files)
      result = nil
      ApplicationRecord.transaction(requires_new: true) do
        batch = Conversations::MessageFiles.call(files: files, context: :post)
        batch.store!
        result = @actor.call
        result = Actors::SavePostDocuments.call(post: @actor.record, files: batch.blobs) if result.success?
        raise ActiveRecord::Rollback unless result.success?
      end
      result
    rescue Actors::ActorError => e
      Actors::BaseActor::Result.new(success: false, code: e.code, errors: e.messages)
    end

    def refusal_for(body)
      return :format_not_string unless @format.is_a?(String)
      return :format_unknown unless FORMATS.include?(@format)

      # The JSON parser lets invalid UTF-8 through inside a string, and
      # String#strip raises on it: refused for both formats before any string
      # method runs on the body.
      body = readable(body)
      return :body_invalid_utf8 unless body&.valid_encoding?

      # plain promises body_text as sent (up to its blank lines), so a byte
      # that cannot round-trip is refused rather than cleaned. html keeps its
      # legacy behaviour: the HTML parser drops a NUL byte on its own.
      return :body_nul if plain? && body.include?("\0")

      # Decided on what would be stored: a plain body of Unicode whitespace
      # only converts to nothing (String#strip knows ASCII whitespace only).
      @content = plain? ? Posts::PlainTextBody.call(body: body) : body
      :body_empty if @content.strip.empty?
    end

    # The body in the encoding the rule reads it in, nil when it has none.
    # JSON and forms give UTF-8 on both surfaces. Only a multipart part (REST)
    # can name a charset of its own: html, stored as sent, keeps it, and
    # ActionText reads it as it always did (a Latin-1 comment keeps its
    # letters; a byte without a character in its charset fails the save, as
    # before); plain transcodes it. A binary part names no charset, so plain
    # reads its bytes as UTF-8.
    def readable(body)
      return body.dup.force_encoding(Encoding::UTF_8) if body.encoding == Encoding::UTF_8
      return body unless plain?
      return body.dup.force_encoding(Encoding::UTF_8) if body.encoding == Encoding::BINARY

      body.encode(Encoding::UTF_8)
    rescue EncodingError
      nil
    end
  end
end
