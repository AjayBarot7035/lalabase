# frozen_string_literal: true

# The files the web forms of a conversation send with a message: the reply
# (`post[files][]`) and the first message of a new conversation
# (`conversation[files][]`), in the same multipart request as the text.
#
# What reaches the writer is a list of uploaded files of the request and
# nothing else. No field is no file (an empty file field sends a part without a
# file name, which Rack drops). Anything else that was sent (a string, a signed
# id, a hash, a single file outside a list, a list that mixes files with other
# values) is handed on as an entry Conversations::MessageFiles refuses, so the
# whole message is refused as `invalid_file`: nothing is filtered away until a
# text alone is left to send. The check of the files themselves (their number, their size,
# their names) is the writer's.
#
# A refused form keeps its files where the browser holds them: the field that
# carries them (the "+" button, organisations/conversations/_message_files_button)
# has an id with a key of its own, new with every form drawn. The form sends
# that key back (`message_files_key`), and the answer to a refusal draws the
# field with the same key, so the page keeps the field it holds, with its
# files (message_files_controller.js). Every other answer draws a new key, and
# a sent message leaves an empty field. The key names a field of one page and
# grants nothing. The field reads the kept key through
# ConversationsHelper#message_files_key: every controller that draws one of
# the two forms (the list, the inbox lanes, the page above the organisations)
# draws it, and only the two that write ever keep a key.
module ConversationMessageFiles
  extend ActiveSupport::Concern

  # What stands in for a value that is no uploaded file: no entry the writer
  # takes, so it refuses the message.
  NOT_A_FILE = ''
  KEY_PATTERN = /\A\h{32}\z/

  private

  # => the files `<scope>[files][]` sent, as Actors::PostToConversation and
  # Actors::StartConversation take them (files:).
  def message_files(scope)
    fields = params[scope]
    return [] unless fields.is_a?(ActionController::Parameters) && fields.key?(:files)

    list = fields[:files]
    return [NOT_A_FILE] unless list.is_a?(Array)

    list.map { |entry| entry.is_a?(ActionDispatch::Http::UploadedFile) ? entry : NOT_A_FILE }
  end

  # A refused form: its field keeps the key it was sent with, and says that its
  # files have to be chosen again where the page could not keep them (a full
  # page without a script). => what was kept; `reselect` is true when the
  # refused request carried files.
  def keep_message_files(scope)
    key = params[:message_files_key]
    Current.kept_message_files = { scope: scope, key: (key if key.is_a?(String) && key.match?(KEY_PATTERN)),
                                   reselect: message_files(scope).any? }
  end
end
