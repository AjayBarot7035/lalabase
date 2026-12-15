# frozen_string_literal: true

# The list of the projects page for the two controllers that draw it: the page itself
# (Organisations::ProjectsController#index) and the pin endpoint, whose answer draws the list
# again after a pin was set from a row (Organisations::SidebarPinsController). One place, so
# both read the projects through the same policy scope and the same list state.
module ProjectsListing
  extend ActiveSupport::Concern

  # The frame the list stands in, and the strip of its tabs. The search reloads the frame; the
  # tabs stand outside it and are drawn again by a stream.
  LIST_FRAME_ID = 'projects_list'
  TABS_ID = 'projects_list_tabs'
  # The value of `list` a pin form of the page sends, so the answer knows what to draw again.
  PIN_SOURCE = 'projects'

  private

  # @param state [Hash, ActionController::Parameters] the list state as the request named it
  def projects_listing(state)
    Projects::Listing.new(
      user: current_user,
      organisation: current_organisation,
      projects: policy_scope(current_organisation.projects.active),
      params: state
    )
  end
end
