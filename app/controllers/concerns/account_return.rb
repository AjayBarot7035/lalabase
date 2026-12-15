# frozen_string_literal: true

# The first account page knows where the reader came from. Give it the full local
# path, even if it is too long for the cookie. The browser keeps it per tab.
# Short paths also survive account navigation without JavaScript via the session.
module AccountReturn
  extend ActiveSupport::Concern
  include ReturnPath

  SESSION_KEY = :account_return_path

  included do
    before_action :remember_account_return
    helper_method :account_return_path
  end

  private

  def remember_account_return
    return unless user_signed_in? && full_page_request?
    return unless NavigationHelper.account_page?(controller_name)

    uri = same_host_referer
    return if uri && account_referer?(uri.path)

    # A direct visit must also replace any previous destination in this tab.
    @account_return_entry = true
    path = return_path_of(uri) if uri && controller_name_of(uri.path)
    @account_return_origin = path if ReturnPath.local_path?(path)
    if ReturnPath.path?(path)
      session[SESSION_KEY] = path
    else
      session.delete(SESSION_KEY)
    end
  end

  def account_return_path
    return @account_return_origin if @account_return_entry

    stored = session[SESSION_KEY]
    stored if ReturnPath.path?(stored)
  end

  # A refused non-Turbo form stays at its write URL (e.g. PUT /users). That is
  # still inside the account even when no GET route exists at that address.
  # Only GET routes may become a new return destination above.
  def account_referer?(path)
    %i[get post put patch delete].any? do |method|
      NavigationHelper.account_page?(controller_name_of(path, method: method))
    end
  end
end
