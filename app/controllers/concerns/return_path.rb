# frozen_string_literal: true

# What the two ways back out of an area share (navigation plan D5): the management area
# (Organisations::ManagementReturn) and the account area (AccountReturn) each keep the page
# the reader came from in the session, as the referer of the first page of the area.
#
# Only a path is kept, never a host: a referer of another host is no way back, and neither is
# a path that a browser would read as a host ("//example.com"). The session lives in a 4 KB
# encrypted cookie, so a kept path has a size limit, the same for both areas.
module ReturnPath
  # Both areas keep a path at once: 512 bytes each reserves at most 1 KB of raw
  # paths, leaving room for authentication, flash and the encrypted cookie's encoding.
  MAX_RETURN_PATH_BYTES = 512

  def self.local_path?(value)
    value.is_a?(String) && value.start_with?('/') && !value.start_with?('//') && !value.match?(/[\\\x00-\x1f]/)
  end

  # The size limit applies to the cookie, including when reading an old value.
  def self.path?(value)
    local_path?(value) && value.bytesize <= MAX_RETURN_PATH_BYTES
  end

  # The Rails controller_name and action of the page at `path` (a query is ignored),
  # nil for a path no route answers.
  def self.route_of(path, method: :get)
    return unless path.is_a?(String)

    route = Rails.application.routes.recognize_path(path.split('?', 2).first, method: method)
    [route[:controller].to_s.split('/').last, route[:action]]
  rescue ActionController::RoutingError
    nil
  end

  private

  # The referer as a URI when it is a page of this host, else nil. Whether its path may be
  # followed is ReturnPath.path?'s question, asked of what is kept.
  def same_host_referer
    uri = URI.parse(request.referer.to_s)
    uri if uri.host == request.host
  rescue URI::InvalidURIError
    nil
  end

  # The path and query of a URI, the form a way back is kept in.
  def return_path_of(uri)
    [uri.path, uri.query].compact.join('?')
  end

  # The controller_name of the page at `path`, nil for a path no route answers.
  def controller_name_of(path, method: :get)
    ReturnPath.route_of(path, method: method)&.first
  end
end
