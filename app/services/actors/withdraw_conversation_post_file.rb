# frozen_string_literal: true

# Takes one file of a message back ("Zurückziehen" at the file,
# Organisations::ConversationPostFilesController#destroy).
#
# Whoever sent the message takes its files back, while they read the
# conversation (ConversationPostFilePolicy#destroy?), and nobody else: not the
# person who started the conversation, not an account admin, not a participant
# who reads the file. There is no time limit. The question is asked again under
# the lock of the conversation row, after the message and the file were read
# again inside that conversation: a participation that ended, a membership that
# was deactivated or a second request for the same file meanwhile is a refusal,
# which the door answers as the 404 of a file that does not exist.
#
# One row goes, through the model (ConversationPostFile#destroy: the
# attachment, the purge after the commit, the entry in the register of
# deletions without the name of the file). The message stays, with its text and
# its other files, also when it carried nothing but this file; its counters move
# in one statement (files_count down, withdrawn_files_count up), so a page says
# how many were taken back and never which.
#
# Nobody is told: no system entry, no notification, no live signal, no mail. An
# open page of another reader shows the file until it draws the message again,
# and the file's addresses answer the 404 from now on.
#
# A conversation deleted while this waited for its row is a file that is gone
# as well (the lock raises the RecordNotFound of the conversation): refused as
# `file_gone`, never an unexpected error.
#
# Lock order: the conversation row, then the file row. The counters change in
# the message row only where a file is left to count: an update of no row (a
# counter that says none while a row stood) is an unexpected error, and the
# transaction rolls the row back.
module Actors
  class WithdrawConversationPostFile < BaseActor
    include ConversationWrite

    def initialize(file:, current_user:)
      super()
      @file = file
      @conversation = file.conversation_post.conversation
      @current_user = current_user
    end

    # The message, read again with its files after the withdrawal.
    def record
      @post
    end

    def perform
      under_conversation_lock(:show?) { withdraw }
    rescue ActiveRecord::RecordNotFound => e
      raise unless e.model == Conversation.name

      refuse!(:file_gone)
    end

    private

    def withdraw
      posts = @conversation.conversation_posts
      post = posts.find_by(id: @file.conversation_post_id, kind: 'message') || refuse!(:file_gone)
      file = post.conversation_post_files.lock.find_by(id: @file.id) || refuse!(:file_gone)
      refuse!(:forbidden) unless ConversationPostFilePolicy.new(current_user, file).destroy?

      file.destroy!
      counted = posts.where(id: post.id).where('files_count > 0')
                     .update_all('files_count = files_count - 1, withdrawn_files_count = withdrawn_files_count + 1')
      raise ActiveRecord::StatementInvalid, 'the counters of the message did not move' unless counted == 1

      @post = posts.with_files.find(post.id)
    end
  end
end
