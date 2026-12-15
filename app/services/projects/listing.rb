# frozen_string_literal: true

# The list of the projects page (Organisations::ProjectsController#index): the rows of
# Projects::Portfolio, narrowed by the search and the tab, in the order asked for, and the
# addresses that change one of those three.
#
# `projects` is the relation the reader may see (the controller's policy_scope); `archived` the
# archived projects for a reader who may restore one, nil for everybody else; `params` are the
# parameters as they came. Only what this list knows is read from them, and only as text:
#   q     a part of the project's name, upper and lower case alike
#   show  the tab: all (default), pinned, open (projects with open tickets), archived
#   sort  the column: activity (default), name, open, overdue, unbilled
# A value that is no text (a list, a hash) or no known word counts as absent: the page shows the
# default list for it, never an error. Without `archived` the word "archived" is such an unknown
# one: the tab does not exist for that reader, and neither does its count.
#
# The archived tab has rows of its own (#archived_projects, records without figures): an archived
# project is in no other tab, "all" included, and its order is fixed, the latest one first.
#
# Search, tabs and order run in Ruby over all rows, not in SQL: the figures come from one grouped
# statement each (Projects::Portfolio), an organisation has tens of projects, and the sidebar
# already holds every project in the page. No paging either, for the same reason. Once an
# organisation has hundreds of projects, the search and the paging move into the statement.
#
# Entry point: rows, archived_projects, counts, state, state_for
module Projects
  class Listing
    TABS = %w[all pinned open].freeze
    DEFAULT_TAB = 'all'
    # Behind the others, and only where `archived` is handed in (#tabs).
    ARCHIVED_TAB = 'archived'
    SORTS = %w[activity name open overdue unbilled].freeze
    DEFAULT_SORT = 'activity'
    # A term longer than this narrows nothing a shorter one would not.
    MAX_QUERY_LENGTH = 100

    # @param archived [ActiveRecord::Relation, nil] the archived projects, nil for a reader who
    #   may not open the archive
    # @param params [Hash, ActionController::Parameters] the query of the page, or the body of a
    #   pin form that carries the list state (Organisations::SidebarPinsController)
    def initialize(user:, organisation:, projects:, params:, archived: nil)
      @user = user
      @organisation = organisation
      @projects = projects
      @archived = archived
      @params = plain_hash(params)
    end

    # The tabs this reader has, in their order.
    # @return [Array<String>]
    def tabs
      archived.nil? ? TABS : [*TABS, ARCHIVED_TAB]
    end

    def query
      @query ||= text('q')&.strip&.first(MAX_QUERY_LENGTH).presence
    end

    def tab
      @tab ||= text('show').presence_in(tabs) || DEFAULT_TAB
    end

    def archived_tab?
      tab == ARCHIVED_TAB
    end

    def sort
      @sort ||= text('sort').presence_in(SORTS) || DEFAULT_SORT
    end

    # The list state as the address carries it.
    # @return [Hash{String => String}]
    def state
      state_for
    end

    # The list state with some of its parts changed: the address of a tab, of a column head, of
    # "clear the search". Only what differs from the default is named, so the plain list has the
    # plain address, and `nil` drops a part.
    #
    #   state_for('sort' => 'name')  # a column head
    #   state_for('show' => 'open')  # a tab
    #   state_for('q' => nil)        # the search cleared
    #
    # @return [Hash{String => String}]
    def state_for(changes = {})
      wanted = { 'q' => query, 'show' => tab, 'sort' => sort }.merge(changes.stringify_keys)
      wanted.delete('show') if wanted['show'] == DEFAULT_TAB
      wanted.delete('sort') if wanted['sort'] == DEFAULT_SORT
      wanted.compact
    end

    # The rows of the tab, in order. None on the archived tab: see #archived_projects.
    # @return [Array<Projects::Portfolio::Row>]
    def rows
      @rows ||= archived_tab? ? [] : sorted(in_tab(searched_rows, tab))
    end

    # The archived projects under the search, the latest one first; none for a reader without the
    # tab. Whoever archived each comes along, the row names them.
    # @return [Array<Project>]
    def archived_projects
      return [] if archived.nil?

      @archived_projects ||= archived.includes(:archived_by).order(archived_at: :desc, name: :asc)
                                     .select { |project| found?(project) }
    end

    # How many rows each tab holds under the search, whichever tab is shown: the counts on the
    # tabs say what a click would show.
    # @return [Hash{String => Integer}]
    def counts
      @counts ||= tabs.index_with do |name|
        name == ARCHIVED_TAB ? archived_projects.size : in_tab(searched_rows, name).size
      end
    end

    # Where a search that finds nothing on the open tab has its hits: among the active projects,
    # else in the archive, nil where nothing matches at all.
    # @return [String, nil]
    def other_tab_with_hits
      return unless query

      [DEFAULT_TAB, ARCHIVED_TAB].find { |name| name != tab && counts.fetch(name, 0).positive? }
    end

    # Whether the reader may see any project here at all, whatever the search and the tab say.
    # It decides between "no project yet" and "nothing matches".
    def any_project?
      all_rows.any?
    end

    # Whether the reader pinned the project of the row in this organisation. The same question
    # the sidebar and the overview's widget ask (User::SidebarPins): one pin, three places.
    def pinned?(row)
      user.sidebar_pins.project_pinned?(organisation, row.project.id)
    end

    private

    attr_reader :user, :organisation, :projects, :archived, :params

    # Reading the parameters unfiltered (to_unsafe_h) is safe here: nothing is assigned from them,
    # three keys are read and each only as a string (#text). String keys, so a plain hash from a
    # spec and the parameters of a request read alike.
    def plain_hash(params)
      hash = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
      hash.to_h.stringify_keys
    end

    def text(key)
      value = params[key]
      value if value.is_a?(String)
    end

    def all_rows
      @all_rows ||= Projects::Portfolio.call(user: user, organisation: organisation, projects: projects)
    end

    def searched_rows
      return all_rows unless query

      @searched_rows ||= all_rows.select { |row| found?(row.project) }
    end

    def found?(project)
      query.nil? || project.name.to_s.downcase.include?(query.downcase)
    end

    def in_tab(rows, name)
      case name
      when 'pinned' then rows.select { |row| pinned?(row) }
      when 'open'   then rows.select(&:open?)
      else rows
      end
    end

    def sorted(rows)
      rows.sort_by { |row| sort_key(row) }
    end

    # Every key ends with the name, so rows that tie keep one order from request to request.
    # Counts sort from the highest: who sorts by overdue tickets wants the worst project on top.
    # A column asked for by name sorts all rows by it, pinned or not.
    def sort_key(row)
      name = row.project.name.to_s.downcase
      case sort
      when 'name'     then [name]
      when 'open'     then [-row.open_count, name]
      when 'overdue'  then [-row.overdue_count, name]
      when 'unbilled' then [-row.unbilled_hours, name]
      else [pinned?(row) ? 0 : 1, newest_first(row.last_activity_at), name]
      end
    end

    # The default order: the pinned projects first (what the reader chose to keep at hand), then
    # each group by its last activity, newest first. A project where no ticket ever changed comes
    # last in its group.
    def newest_first(time)
      time ? -time.to_f : Float::INFINITY
    end
  end
end
