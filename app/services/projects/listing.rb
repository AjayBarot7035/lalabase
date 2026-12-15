# frozen_string_literal: true

# The list of the projects page (Organisations::ProjectsController#index): the rows of
# Projects::Portfolio, narrowed by the search and the tab, in the order asked for, and the
# addresses that change one of those three.
#
# `projects` is the relation the reader may see (the controller's policy_scope); `params` are the
# parameters as they came. Only what this list knows is read from them, and only as text:
#   q     a part of the project's name, upper and lower case alike
#   show  the tab: all (default), pinned, open (projects with open tickets)
#   sort  the column: activity (default), name, open, overdue, unbilled
# A value that is no text (a list, a hash) or no known word counts as absent: the page shows the
# default list for it, never an error.
#
# Search, tabs and order run in Ruby over all rows, not in SQL: the figures come from one grouped
# statement each (Projects::Portfolio), an organisation has tens of projects, and the sidebar
# already holds every project in the page. No paging either, for the same reason. Once an
# organisation has hundreds of projects, the search and the paging move into the statement.
#
# Entry point: rows, counts, state, state_for
module Projects
  class Listing
    TABS = %w[all pinned open].freeze
    DEFAULT_TAB = 'all'
    SORTS = %w[activity name open overdue unbilled].freeze
    DEFAULT_SORT = 'activity'
    # A term longer than this narrows nothing a shorter one would not.
    MAX_QUERY_LENGTH = 100

    # @param params [Hash, ActionController::Parameters] the query of the page, or the body of a
    #   pin form that carries the list state (Organisations::SidebarPinsController)
    def initialize(user:, organisation:, projects:, params:)
      @user = user
      @organisation = organisation
      @projects = projects
      @params = plain_hash(params)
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

    # The rows of the tab, in order.
    # @return [Array<Projects::Portfolio::Row>]
    def rows
      @rows ||= sorted(in_tab(searched_rows, tab))
    end

    # How many rows each tab holds under the search, whichever tab is shown: the counts on the
    # tabs say what a click would show.
    # @return [Hash{String => Integer}]
    def counts
      @counts ||= TABS.index_with { |name| in_tab(searched_rows, name).size }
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

    attr_reader :user, :organisation, :projects, :params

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

      @searched_rows ||= all_rows.select { |row| row.project.name.to_s.downcase.include?(query.downcase) }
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
