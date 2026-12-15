# frozen_string_literal: true

# The list of the projects page for the two controllers that draw it: the page itself
# (Organisations::ProjectsController#index) and the pin endpoint, whose answer draws the list
# again after a pin was set from a row (Organisations::SidebarPinsController). One place, so
# both read the projects through the same scope and the same list state.
#
# Which projects: `policy_scope(Project)` over the active ones, the set the overview's project
# table and the project gate read as well. ⚠️ The sidebar lists by `ProjectPolicy#show?`, and the
# two disagree in two cases older than this page: a role that reads every project, with a grant
# that shuts its holder out of one (show? lets the project through, the scope does not), and a
# time permission alone (neither lists the project, but its times are open). Before the sidebar
# is made to show only what is pinned (slice 2 of the projects plan), both have to settle on one
# set, or the count of "Alle Projekte (n)" would not match this page.
module ProjectsListing
  extend ActiveSupport::Concern

  # The frame the list stands in, and the strip of its tabs. The search reloads the frame; the
  # tabs stand outside it and are drawn again by a stream (organisations/projects/_list).
  LIST_FRAME_ID = 'projects_list'
  TABS_ID = 'projects_list_tabs'
  # The value of `list` a pin form of the page sends, so the pin endpoint knows to draw the
  # list again and not only the sidebar.
  PIN_SOURCE = 'projects'

  private

  # @param state [Hash, ActionController::Parameters] the list state: the query of the page's
  #   address, or the body of a pin form (a PATCH carries its state there, not in the address)
  def projects_listing(state)
    Projects::Listing.new(
      user: current_user,
      organisation: current_organisation,
      projects: policy_scope(current_organisation.projects.active),
      params: state
    )
  end
end
