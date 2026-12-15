# frozen_string_literal: true

module Organisations
  class SidebarPinsController < BaseController
    include ProjectsListing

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

    # A pin set from a row of the projects page (it says so with `list`) also draws that list
    # and its tabs again, in the state the form carried: the row shows its new pin, the count of
    # "Angepinnt" follows, and on that tab the row goes.
    def projects_page_streams
      return [] unless params[:list] == PIN_SOURCE

      listing = projects_listing(request.request_parameters)
      [
        turbo_stream.replace(TABS_ID, partial: 'organisations/projects/tabs', locals: { listing: listing }),
        turbo_stream.replace(LIST_FRAME_ID, partial: 'organisations/projects/list', locals: { listing: listing })
      ]
    end

    # Without Turbo: back to where the pin was set.
    def after_pin_path
      return organisation_root_path(organisation_id: current_organisation.id) unless params[:list] == PIN_SOURCE

      organisation_projects_path(current_organisation, projects_listing(request.request_parameters).state)
    end

    def toggle_pin(project)
      section = params[:section].presence

      if section
        if current_user.sidebar_pins.pinned_sections_for(current_organisation, project.id).include?(section)
          current_user.sidebar_pins.unpin_section!(current_organisation, project.id, section)
        else
          current_user.sidebar_pins.pin_section!(current_organisation, project.id, section)
        end
      elsif current_user.sidebar_pins.project_pinned?(current_organisation, project.id)
        current_user.sidebar_pins.unpin_project!(current_organisation, project.id)
      else
        current_user.sidebar_pins.pin_project!(current_organisation, project.id)
      end
    end
  end
end
