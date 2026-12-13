# frozen_string_literal: true

# What every door that hands out the bytes of a stored file has in common: the
# stream, a byte range, the login asked in the thread that streams, and one 404
# for everything that is not there or not the reader's.
#
# ⚠️ It decides nothing about rights. Which record a request names, how it is
# found and who may read it is the including controller's, BEFORE it calls
# send_file_bytes. Included by Organisations::FileDownloadsController (the files
# of documents, comments, tickets and documentation pages) and by
# Organisations::ConversationPostFilesController (the files of a conversation).
module FileStreaming
  extend ActiveSupport::Concern
  include ActiveStorage::Streaming

  included do
    # Missing access, unknown kind and foreign/tampered IDs all respond UNIFORMLY
    # with 404 — so the response does not reveal the existence of foreign files (no 403/404 leak).
    rescue_from Pundit::NotAuthorizedError, with: :not_found
    rescue_from ActiveRecord::RecordNotFound, with: :not_found
    # A record whose file is gone from the service answers like a record that
    # is not there. send_blob_stream rescues this itself; the byte-range road
    # (download_chunk) does not, and answered 500 for a file that vanished
    # with a deleted worktree's storage/ (doc/dateivorschau_plan.md, S1).
    rescue_from ActiveStorage::FileNotFoundError, with: :not_found
  end

  private

  # Streams from the service (no full load into memory); content type and
  # filename come from the blob metadata. We REQUEST inline so previewable
  # files (PDF, images) open in the browser instead of force-downloading.
  # Rails keeps the final say on safety: send_blob_stream applies
  # blob.forced_disposition_for_serving, which overrides us back to :attachment
  # for every type NOT in ActiveStorage.content_types_allowed_inline — i.e.
  # script-capable uploads (text/html, image/svg+xml, xml, ...) are ALWAYS
  # downloaded, never rendered inline from our origin. So this restores preview
  # UX without re-opening the stored-XSS hole this proxy was built to close.
  #
  # A Range request gets the bytes it names (doc/dateivorschau_plan.md, D5):
  # 206 with Content-Range for a valid range, 416 for an invalid one, the
  # same 404s before it; the full answer says Accept-Ranges so a viewer in a
  # frame may ask. Bytes, not pages: what a viewer fetches is its business.
  def send_file_bytes(blob)
    if request.headers['Range'].present?
      send_blob_byte_range_data(blob, request.headers['Range'], disposition: 'inline')
    else
      response.headers['Accept-Ranges'] = 'bytes'
      send_blob_stream(blob, disposition: 'inline')
    end
  end

  # Devise answers a missing login with `throw :warden`. The catch for it sits in a
  # middleware of the request thread, and this action runs in a thread of its own
  # (ActionController::Live, through ActiveStorage::Streaming): there the throw arrives
  # nowhere, and until 2026-09-30 every request without a login ended as a 500 instead
  # of at the login. No file was ever sent, the request failed closed; but an expired
  # session looked like a server error, to the reader and in the error log.
  #
  # Caught here, in the thread that throws. A timed-out session throws the same way,
  # from inside Devise, and lands here too where this is what loads the user first.
  def authenticate_user!(*)
    signed_in = false
    catch(:warden) do
      super
      signed_in = true
    end
    redirect_to new_user_session_path unless signed_in
  end

  # A file is no page: opened in a tab it asks like one, but it must not move the
  # session's organisation (ApplicationController#full_page_request?).
  def serves_pages?
    false
  end

  def not_found
    head :not_found
  end
end
