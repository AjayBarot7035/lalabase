# frozen_string_literal: true

module SidebarHelper
  # Whether the sidebar of an organisation shows its projects: the row "Projekte" (with its plus)
  # and the list of projects below the rows. For somebody who reads a project here or may create
  # one. A guest of a conversation does neither and gets neither: a row and a line over nothing
  # would promise an area that is not theirs.
  #
  # One question for both places (common/_navigation_application draws the row,
  # common/_sidebar_project_list the list), so the row never stands without its list or the list
  # without its row. Until 2026-12-15 each asked it in a form of its own.
  def sidebar_projects_section?
    sidebar_any_project? || policy(Project).create?
  end

  # Whether the sidebar lists a project at all (pinned, active or the rest). Without one the list
  # shows the first-run link to create a project instead (common/_sidebar_project_list).
  def sidebar_any_project?
    groups = sidebar_project_groups
    groups[:pinned].any? || groups[:active].any? || groups[:rest].any?
  end

  # Determines the active sidebar tab based on controller and action.
  # Computed once and passed through to the sidebar components.
  #
  # @return [String] the active tab name or '' if none is active
  def current_sidebar_tab
    return '' unless current_project.present?

    case controller_name
    when 'projects' then action_name == 'edit' ? 'settings' : 'dashboard'
    when 'chats' then 'chats'
    when 'tickets' then 'tickets'
    when 'knowledge' then 'knowledge'
    when 'notes' then 'knowledge'
    when 'documents' then 'knowledge'
    when 'documentation' then 'documentation'
    when 'documentation_sets' then 'documentation'
    when 'time_sessions' then 'time_sessions'
    when 'meetings' then 'meetings'
    when 'project_permissions' then 'members'
    when 'smart_folders' then 'smart_folders'
    when 'dashboard_configurations' then 'dashboard'
    when 'activities' then 'activities'
    when 'ticket_attribute_definitions' then 'settings'
    else ''
    end
  end
end
