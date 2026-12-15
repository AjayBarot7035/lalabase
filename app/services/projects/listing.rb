# frozen_string_literal: true

# The list of the projects page (Organisations::ProjectsController#index): the rows of
# Projects::Portfolio, each with whether the reader pinned the project, narrowed by the search
# and the tab, in the order asked for.
#
# `projects` is the relation the reader may see (the controller's policy_scope); `params` are the
# query parameters as they came. Only what this list knows is read from them, and only as text:
#   q     a part of the project's name, upper and lower case alike
#   show  the tab: all (default), pinned, open (projects with open tickets)
#   sort  the column: activity (default), name, open, overdue, unbilled
#
# The default order puts the pinned projects first and sorts both groups by their last
# activity, newest first. A column asked for by name sorts all rows by it, pinned or not:
# somebody who sorts by overdue tickets wants the worst project on top.
#
# Entry point: rows, counts, state
module Projects
  class Listing
    TABS = %w[all pinned open].freeze
    DEFAULT_TAB = 'all'
    SORTS = %w[activity name open overdue unbilled].freeze
    DEFAULT_SORT = 'activity'
    # A term longer than this narrows nothing a shorter one would not.
    MAX_QUERY_LENGTH = 100

    def initialize(user:, organisation:, projects:, params:)
      @user = user
      @organisation = organisation
      @projects = projects
      @params = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
    end

    # The list state as the address carries it: only what differs from the default.
    # @return [Hash{String => String}]
    def state
      @state ||= { 'q' => query, 'show' => (tab unless tab == DEFAULT_TAB), 'sort' => (sort unless sort == DEFAULT_SORT) }.compact
    end

    def query
      @query ||= text('q')&.strip&.first(MAX_QUERY_LENGTH).presence
    end

    def tab
      @tab ||= text('show').presence_in(TABS) || DEFAULT_TAB
    end

    def sort
      @sort ||= text('sort').presence_in(SORTS) || DEFAULT_SORT
    end

    # The rows of the tab, in order.
    def rows
      @rows ||= sorted(in_tab(searched, tab))
    end

    # How many rows each tab holds under the search.
    def counts
      @counts ||= TABS.index_with { |name| in_tab(searched, name).size }
    end

    # Whether the reader may see any project here at all, whatever the search and the tab say.
    def any_project?
      all_rows.any?
    end

    # Whether the column of the hours is drawn: only for a reader with time access in some
    # project. The figures are scoped to zero for everybody else, and a column of zeros would
    # read as "nothing to bill" (the rule of the overview's table).
    def show_billing?
      Current.area_access_anywhere?(user, organisation, :time_sessions, :read)
    end

    # The status values that close a ticket in this project, for the links of its counts
    # (Projects::TableRowComponent). One read for all rows of the list.
    def inactive_statuses_for(project)
      inactive_status_options.fetch(project.id, [])
    end

    private

    attr_reader :user, :organisation, :projects, :params

    def text(key)
      value = params[key] || params[key.to_sym]
      value if value.is_a?(String)
    end

    def all_rows
      @all_rows ||= begin
        pinned = pinned_ids
        Projects::Portfolio.call(user: user, organisation: organisation, projects: projects).map do |row|
          row.merge(pinned: pinned.include?(row[:project].id.to_s))
        end
      end
    end

    def inactive_status_options
      @inactive_status_options ||= Tickets::OpenWork.new(
        user: user, organisation: organisation, project_ids: rows.map { |row| row[:project].id }
      ).inactive_status_options
    end

    def pinned_ids
      user.sidebar_pins.pins_for(organisation)['projects'].to_set
    end

    def searched
      @searched ||= if query
                      needle = query.downcase
                      all_rows.select { |row| row[:project].name.to_s.downcase.include?(needle) }
                    else
                      all_rows
                    end
    end

    def in_tab(rows, name)
      case name
      when 'pinned' then rows.select { |row| row[:pinned] }
      when 'open'   then rows.select { |row| row[:open_count].positive? }
      else rows
      end
    end

    def sorted(rows)
      rows.sort_by { |row| sort_key(row) }
    end

    # Every key ends with the name, so rows that tie keep one order from request to request.
    def sort_key(row)
      name = row[:project].name.to_s.downcase
      case sort
      when 'name'     then [name]
      when 'open'     then [-row[:open_count], name]
      when 'overdue'  then [-row[:overdue_count], name]
      when 'unbilled' then [-row[:unbilled_hours], name]
      else [row[:pinned] ? 0 : 1, -(row[:last_activity_at]&.to_f || 0), name]
      end
    end
  end
end
