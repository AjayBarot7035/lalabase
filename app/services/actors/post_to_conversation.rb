# frozen_string_literal: true

module Actors
  # Writes one message into a conversation and tells the other participants.
  #
  # Order of the locks, the same in every write of a conversation: the
  # conversation row (FOR NO KEY UPDATE) first, then participant rows, then
  # notification rows. One lock per conversation puts a post and a read one
  # after the other.
  #
  # Under the lock: the person must read the conversation
  # (ConversationPolicy#create_post?), and somebody else must still read it or
  # be invited into it with an invitation that can still be accepted
  # (Conversation#somebody_else_for?, which the state a token reads asks too). The text comes as plain text and is
  # stored as escaped HTML (Posts::PlainTextBody). The post takes the next
  # position of the conversation (Conversation.take_post_position!, the order
  # of its posts), and the conversation's last_post_at moves to the post.
  # Writing reads nothing by itself: a reply may
  # come from a page that did not show the latest messages, or from a door that
  # shows none (a token, the assistant). The caller names the newest message it
  # showed (seen_up_to:, a post id); the author has read up to that one
  # (Actors::MarkConversationRead, in this transaction). The notifier writes the
  # rows of the others in the same transaction and starts their mail clocks;
  # the rows that are new to their reader are broadcast after the commit, and so
  # is the live signal of the conversation (a stamp, never the post:
  # Conversations::LiveSignal), and the clocks that started get their jobs
  # (Conversations::MailJob.schedule_first_looks). The push hears of the new
  # rows and of the unread rows the post folded into
  # (Notifications::PushAnnounce), so every message is pushed while the web is
  # told only of rows new to their reader. All of these are hints about a
  # message that is written: none raises in production (each reports a failure
  # of its own, a bug included), so nothing after the commit turns the answer
  # into "not sent", and one does not keep another from being sent. Outside
  # production a bug in any of them but the push raises, so a spec shows it;
  # the push raises nowhere (it also runs inside the fanout's transaction).
  #
  # A message takes the conversation out of the archive of every participant
  # who did not mute it, the author's included, before the notifier
  # brings their archived row back (as their read mark leaves it, with the
  # message on it); a muted participant keeps it archived and
  # gets no row (Conversation#muted_by?).
  #
  # A message may carry files (files:, a list, empty by default): each entry an
  # uploaded file of a request or `{ io:, filename:, content_type: }`, at most
  # as many and as large as Lalabase::UploadLimits allows, and a message has a
  # text or at least one file. Before the lock, in this order: the entries are
  # checked, an empty message is refused, and the bytes are stored
  # (Conversations::MessageFiles). So an empty message is `blank_body` also
  # where one with a text would be `forbidden` or `alone`; every door finds
  # the conversation through the read rule before it calls this writer, so
  # the answer tells nobody whether they take part. The conversation row is
  # never held while bytes are copied, and a storage that takes none refuses
  # the message before anything of it is written. Under the lock the message
  # is created with its rows (conversation_post_files, position 1 to n in the
  # order of the list) in one step. A write that fails leaves no row and no
  # bytes.
  class PostToConversation < BaseActor
    include ConversationWrite

    def initialize(conversation:, params:, current_user:, origin: 'web', seen_up_to: nil, files: [])
      super()
      @conversation = conversation
      @files = files
      @seen_up_to = seen_up_to
      @params = params.to_h.with_indifferent_access
      @current_user = current_user
      @origin = origin
      @outcome = nil
    end

    def record
      @post
    end

    def perform
      files = Conversations::MessageFiles.call(files: @files)
      html = message_html
      refuse!(:blank_body) if html.blank? && files.empty?
      files.store!

      under_conversation_lock(:create_post?) do
        refuse!(:alone) unless @conversation.somebody_else_for?(current_user)

        @post = write_post(html, files.blobs)
        files.written!
        @conversation.advance_last_post_at!(@post)
        bring_back_from_archives
        # The author's read between the mail clocks (participant rows) and the
        # inbox rows of the others: the order of the locks.
        @outcome = Notifications::ConversationNotifier.call(post: @post) { read_up_to_seen }
      end
    end

    private

    # After the commit, under the tenant of the conversation
    # (Notifications::AnnounceRows: the badge count is read inside it, and the
    # commit may come after the caller's tenant ended). The mail jobs come last:
    # outside production a bug there raises, and it must not keep the signal
    # from the open pages.
    def enqueue_jobs
      rows = @outcome.rows
      organisation = @conversation.organisation
      enqueue_after_commit { Notifications::AnnounceRows.call(rows: rows, organisation: organisation) }
      announce_to_push
      signal_open_pages(@post.position)
      schedule_mail_clocks
    end

    # After the commit: the rows new to their reader and the unread rows the
    # post folded into, each to the push subscriptions of its reader.
    def announce_to_push
      rows = @outcome.rows + @outcome.folded
      enqueue_after_commit { Notifications::PushAnnounce.call(rows: rows) }
    end

    # The first look of every mail clock the post started, FIRST_WAIT later.
    def schedule_mail_clocks
      conversation = @conversation
      users = @outcome.mail_clocks
      enqueue_after_commit { Conversations::MailJob.schedule_first_looks(conversation: conversation, users: users) }
    end

    # The text as it is stored, empty for a message without one.
    def message_html
      body = @params[:body]
      refuse!(:invalid_body) if body.is_a?(String) && !body.valid_encoding?
      body.is_a?(String) ? Posts::PlainTextBody.call(body: body) : ''
    end

    # The message and its file rows in one save. A message without a text gets
    # no `content`: assigning one would build a rich text record for it.
    def write_post(html, blobs)
      organisation = @conversation.organisation
      post = @conversation.conversation_posts.build(organisation: organisation, user: current_user,
                                                    kind: 'message', origin: @origin)
      post.content = html if html.present?
      blobs.each.with_index(1) do |blob, position|
        post.conversation_post_files.build(organisation: organisation, position: position, file: blob)
      end
      post.tap(&:save!)
    end

    # One statement over the participant rows, after the conversation lock and
    # before the author's read takes a notification row (the order of the locks).
    def bring_back_from_archives
      @conversation.conversation_participants.where.not(archived_at: nil)
                   .where.not(user_id: @conversation.muted_user_ids)
                   .update_all(archived_at: nil, updated_at: Time.current)
    end

    def read_up_to_seen
      return if @seen_up_to.blank?

      result = MarkConversationRead.call(conversation: @conversation, current_user: current_user, up_to: @seen_up_to)
      raise ActorError.new(result.errors, code: result.code) unless result.success?
    end
  end
end
