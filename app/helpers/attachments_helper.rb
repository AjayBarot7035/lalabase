# frozen_string_literal: true

module AttachmentsHelper
  # Paths to the authorized file proxy for post-/ticket-document attachments. Centralises the
  # `kind` key + URL construction (mirrors DocumentsHelper#document_version_download_path) so
  # views never link the unprotected default blob route for these project-scoped files. Each
  # kind must be registered in FileDownloadsController::DOWNLOADABLES.
  def post_document_download_path(post_document)
    organisation_file_download_path(
      organisation_id: post_document.post.ticket.project.organisation_id,
      kind: 'post_document',
      id: post_document.id
    )
  end

  def ticket_document_download_path(ticket_document)
    organisation_file_download_path(
      organisation_id: ticket_document.ticket.project.organisation_id,
      kind: 'ticket_document',
      id: ticket_document.id
    )
  end

  # Dispatches to the right proxy path for the shared attachment partial, which handles both
  # PostDocument and TicketDocument.
  def attachment_download_path(document)
    case document
    when PostDocument then post_document_download_path(document)
    when TicketDocument then ticket_document_download_path(document)
    end
  end

  # The file's KIND by content type, ONE table for the icon and the word: the
  # file chip signals the kind (a PDF as a PDF, not just "a link"), and the
  # document's attribute row names it (S3 of doc/dokumentansicht_plan.md).
  # First match wins, so the order is the icon's old case order; :text is new
  # and used to fall through to the generic file.
  FILE_KINDS = [
    [%r{\Aapplication/pdf\z}, :pdf],
    [%r{\Aimage/}, :image],
    [/word|opendocument\.text/, :word],
    [/sheet|excel|csv/, :sheet],
    [/zip|compressed|x-tar|x-7z/, :archive],
    [%r{\Atext/plain\z}, :text]
  ].freeze
  FILE_KIND_ICONS = {
    pdf: 'bi-file-earmark-pdf', image: 'bi-file-earmark-image', word: 'bi-file-earmark-word',
    sheet: 'bi-file-earmark-spreadsheet', archive: 'bi-file-earmark-zip', text: 'bi-file-earmark-text',
    file: 'bi-file-earmark'
  }.freeze

  # :pdf, :image, :word, :sheet, :archive, :text, or :file for everything else.
  def attachment_file_kind(file)
    type = file.content_type.to_s
    FILE_KINDS.find { |pattern, _kind| type.match?(pattern) }&.last || :file
  end

  # Bootstrap-Icon name for a non-previewable attachment, by kind.
  def attachment_file_icon(file)
    FILE_KIND_ICONS.fetch(attachment_file_kind(file))
  end

  # A file of a message of a conversation: the address of the file itself and of the
  # small picture of an image (Organisations::ConversationPostFilesController). Plain
  # ids below the message, no signature and no name, so the address of a file is the
  # same on every page and a browser that kept the file finds it again.
  def conversation_file_path(post, file, preview: false)
    ids = [post.organisation_id, post.conversation_id, post.id, file.id]
    preview ? preview_organisation_conversation_post_file_path(*ids) : organisation_conversation_post_file_path(*ids)
  end

  # The link that takes a file of one's own message back: DELETE on the address of
  # the file (Actors::WithdrawConversationPostFile), after a question, for the
  # opening it stands in (conversation_view), so the answer redraws the files of
  # this message there and nowhere else. Drawn only beside a file the reader sent:
  # the page came through the read rule, so the author id is the rest of
  # ConversationPostFilePolicy#destroy?, which the door asks again. Never inside
  # another link or a form: Turbo makes a form of its own from it.
  #
  # With a mouse it shows while the pointer is on the file or the keyboard is in
  # it (the group `file` of the partial); a touch screen shows it always.
  def conversation_file_withdraw_link(post, file, called)
    label = t('views.organisations.conversations.show.files.withdraw', name: called)
    link_to organisation_conversation_post_file_path(post.organisation_id, post.conversation_id, post.id, file.id,
                                                     conversation_view: conversation_view_token),
            class: 'inline-flex h-6 w-6 shrink-0 items-center justify-center rounded-sm text-cream-600 hover:text-red-700 ' \
                   'focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ink ' \
                   'can-hover:opacity-0 group-hover/file:opacity-100 group-focus-within/file:opacity-100 ' \
                   'aria-disabled:opacity-50 aria-disabled:cursor-wait ' \
                   '[@media(pointer:coarse)]:h-9 [@media(pointer:coarse)]:w-9',
            title: label, aria: { label: label },
            data: { turbo_method: :delete, turbo_confirm: t('views.confirm.withdraw_conversation_file', name: called),
                    controller: 'conversation-file-withdraw', action: 'click->conversation-file-withdraw#click',
                    conversation_file_withdraw: true } do
      tag.i(class: 'bi bi-trash3', aria: { hidden: true })
    end
  end

  # Pictures Active Storage lets open in the browser and most browsers download.
  UNOPENED_PICTURES = %w[image/tiff image/vnd.adobe.photoshop].freeze

  # Whether a browser shows the file when it is opened, or downloads it whatever the
  # link says: the answer of Active Storage, which the door of the file keeps to, but
  # for the pictures above.
  def conversation_file_opens?(file)
    blob = file.file.blob
    blob.forced_disposition_for_serving.nil? && UNOPENED_PICTURES.exclude?(blob.content_type)
  end

  # Files of one message that carry the same name, told apart by their place among
  # them: { file id => "1 von 2" }, nothing for a name that stands once.
  def conversation_file_marks(files)
    files.group_by { |file| file.file.filename.to_s }.values.select(&:many?).each_with_object({}) do |same, marks|
      same.each.with_index(1) do |file, number|
        marks[file.id] = t('views.organisations.conversations.show.files.same_name', number: number, count: same.size)
      end
    end
  end

  # "PDF", "Bild", "Tabelle": the kind as a word (views.shared.file_kinds).
  def attachment_file_kind_word(file)
    t("views.shared.file_kinds.#{attachment_file_kind(file)}")
  end
end
