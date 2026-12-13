# frozen_string_literal: true

module Organisations
  # Authorized file proxy for ActiveStorage attachments.
  #
  # Why: The default blob route serves files only against a signed link —
  # without Devise auth, without Pundit, without tenant. These links never expired,
  # so a once-leaked link opened the file permanently, across project/org boundaries.
  #
  # This controller inherits from Organisations::BaseController and therefore runs WITH Devise auth
  # and a set tenant: record lookups are automatically org-scoped (cross-org => 404),
  # and delivery happens only after a Pundit check of the owning record.
  # What it has in common with every other door that hands out the bytes of a file
  # (the stream, a byte range, the login in the action's own thread, one 404) is
  # FileStreaming; what may be read, and by whom, stands here.
  class FileDownloadsController < Organisations::BaseController
    include FileStreaming

    # Whitelist of deliverable attachments. Per `kind`: model, attachment name and the
    # Pundit target resolver (owning record -> policy). An unknown `kind` leads to 404 —
    # a raw model name or a signed_id from the params is NEVER resolved, only
    # these explicitly allowed types. Phase 2 adds post_document/ticket_document here.
    # The model is a lambda returning the class, not a name: nothing here is ever
    # turned into a constant from a string (and reloading stays safe in development).
    DOWNLOADABLES = {
      'document_version' => {
        model: -> { DocumentVersion },
        attachment: :document_version_file,
        authorize_target: ->(record) { record.document }
      },
      # A comment's attachment is as readable as the comment: PostPolicy#show?
      # (area :tickets, then Post#readable_by? for private comments).
      'post_document' => {
        model: -> { PostDocument },
        attachment: :post_document_file,
        authorize_target: ->(record) { record.post }
      },
      # Ticket documents hang off the ticket → TicketPolicy#show? (area :tickets).
      'ticket_document' => {
        model: -> { TicketDocument },
        attachment: :ticket_document_file,
        authorize_target: ->(record) { record.ticket }
      },
      # An image of a synced documentation page is as readable as the documentation:
      # DocumentationSetPolicy#show? (area :documentation). The cached page HTML holds
      # this address by id and without a signature, so every request is checked here.
      # `version` lets the browser keep the file for a moment (VERSIONED_MAX_AGE): the
      # address does not change when the file does, the version does.
      'documentation_asset' => {
        model: -> { DocumentationAsset },
        attachment: :file,
        authorize_target: ->(record) { record.documentation_set },
        version: ->(record) { record.git_blob_sha }
      }
    }.freeze

    # How long a browser may show a versioned file without asking. Short, because the
    # address stays the same when the file changes; after that it asks with the ETag and
    # gets a 304. One image is one request through Rails, and the general throttle counts
    # each (rack_attack, requests/ip): a page with thirty images must not cost thirty
    # requests on every visit.
    VERSIONED_MAX_AGE = 5.minutes

    def show
      config = DOWNLOADABLES.fetch(params[:kind]) { raise ActiveRecord::RecordNotFound }

      record = config.fetch(:model).call.find(params[:id])
      # Reading the file = being allowed to read the owning record: uniformly `show?` of the
      # associated policy (e.g. DocumentPolicy#show? -> project read access in the documents area).
      authorize config.fetch(:authorize_target).call(record), :show?

      attachment = record.public_send(config.fetch(:attachment))
      raise ActiveRecord::RecordNotFound unless attachment.attached?

      # AFTER the right and the file were checked: a 304 is an answer about this file too.
      return if fresh_version?(config, record)

      send_file_bytes(attachment.blob)
    end

    private

    # For a kind that names a version: says so to the browser, and answers 304 (true)
    # when the browser already holds it.
    def fresh_version?(config, record)
      version = config[:version]&.call(record)
      return false if version.blank?

      expires_in VERSIONED_MAX_AGE, public: false
      !stale?(etag: version, public: false)
    end
  end
end
