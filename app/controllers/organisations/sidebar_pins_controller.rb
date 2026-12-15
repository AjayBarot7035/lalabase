# frozen_string_literal: true

module Organisations
  class SidebarPinsController < BaseController
    include ProjectsListing

    # The states a pin form may name (`pinned`), see #set_project_pin.
    PIN_STATES = { '1' => true, '0' => false }.freeze

    skip_after_action :verify_authorized
    skip_after_action :verify_policy_scoped

    def update
      project = current_organisation.projects.find_by(id: params[:project_id])
      return head :not_found if project.nil? || !policy(project).show?

      toggle_pin(project)

      respond_to do |format|
        format.turbo_stream do
          render turbo_stream: [
            turbo_stream.replace('sidebar-project-list', partial: 'common/sidebar_project_list'),
            *projects_page_streams
          ]
        end
        format.html { redirect_to after_pin_path }
      end
    end

    private

    # A pin set from a row of the projects page says so with `list` (Projects::TableRowComponent).
    # A pin set in the sidebar sends no `list`, and its answer stays what it was.
    def pinned_on_projects_page?
      params[:list] == PIN_SOURCE
    end

    # The list in the state the pin form carried. The form sends it in its body
    # (request_parameters): a PATCH has no list state in its address.
    def projects_page_listing
      @projects_page_listing ||= projects_listing(request.request_parameters)
    end

    # From the projects page the answer also draws that list and its tabs again: the row shows its
    # new pin, the count of "Angepinnt" follows, and on that tab an unpinned row goes.
    def projects_page_streams
      return [] unless pinned_on_projects_page?

      [
        turbo_stream.replace(TABS_ID, partial: 'organisations/projects/tabs', locals: { listing: projects_page_listing }),
        turbo_stream.replace(LIST_FRAME_ID, partial: 'organisations/projects/list', locals: { listing: projects_page_listing })
      ]
    end

    # Without Turbo: back to where the pin was set, the projects page in its state or the overview.
    def after_pin_path
      if pinned_on_projects_page?
        organisation_projects_path(current_organisation, projects_page_listing.state)
      else
        organisation_root_path(organisation_id: current_organisation.id)
      end
    end

    def toggle_pin(project)
      section = params[:section].presence

      if section
        if current_user.sidebar_pins.pinned_sections_for(current_organisation, project.id).include?(section)
          current_user.sidebar_pins.unpin_section!(current_organisation, project.id, section)
        else
          current_user.sidebar_pins.pin_section!(current_organisation, project.id, section)
        end
      else
        set_project_pin(project)
      end
    end

    # A row of the projects page names the state it offers (`pinned`: 1 pins, 0 unpins), because
    # the row can be stale: a pin set in the sidebar of the same page, or in another tab, does not
    # draw the list again, and a toggle would then do the opposite of what the row's button says.
    # A state that holds already changes nothing (a pinned project keeps its place), and neither
    # does a value that names no state: guessing would be the toggle again. The sidebar's own pin
    # names no state and toggles, as it did before.
    def set_project_pin(project)
      pins = current_user.sidebar_pins
      pinned = pins.project_pinned?(current_organisation, project.id)
      wanted = params.key?(:pinned) ? PIN_STATES[params[:pinned]] : !pinned
      return if wanted.nil? || wanted == pinned

      wanted ? pins.pin_project!(current_organisation, project.id) : pins.unpin_project!(current_organisation, project.id)
    end
  end
end
