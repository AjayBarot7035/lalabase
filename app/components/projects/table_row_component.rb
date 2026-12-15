# frozen_string_literal: true

module Projects
  # One row of a project table: the name, open tickets, overdue tickets, hours not billed yet and
  # the last activity of one project, from a row of Projects::Portfolio. Drawn by the project
  # table of the overview (Overview::ProjectsTableComponent) and by the projects page
  # (organisations/projects/_list), so a figure reads and links the same in both.
  #
  # Every count links to the list that shows exactly those tickets or hours: the project's ticket
  # list with the project's own inactive status values excluded (open), with the due preset
  # "overdue" on top (overdue), and the time list narrowed to the project and to what is not
  # billed. `inactive_statuses` are that project's values from Tickets::OpenWork, read once for
  # the whole table by whoever draws it.
  #
  # A number that needs attention is marked in colour AND weight, never with a state word (rule 3
  # of the surface rules, F54): overdue counts are red; the last activity of a project with open
  # tickets none of which moved for STALE_DAYS days is amber, with its reason in the title and for
  # a screen reader. The mark asks the open tickets only (open_moved_at); the date shown is the
  # last change of any ticket.
  #
  # The hours cell is drawn only for a viewer with time access (show_billing): the figure is
  # scoped to zero for everybody else, and a column of zeros would read as "nothing to bill".
  #
  # What only the projects page draws:
  #   pin         a last cell with the pin button (the row then needs row[:pinned]); it posts to
  #               the endpoint of the sidebar's pins with pin_params, the list state the answer
  #               draws the list in again
  #   unread_dot  the marker of unread inbox rows behind the name
  #   detail_cell_classes  classes of the hours and the date cells alone: the page hides those two
  #               on a narrow screen, where the name, the two counts and the pin fill the width
  class TableRowComponent < ViewComponent::Base
    # A project with open tickets where no ticket moved for this long: its last activity is marked.
    STALE_DAYS = 10
    UNBILLED_STATUS_FILTERS = %w[in_billing without_billing].freeze
    # The cells of the overview's framed box. The projects page stands on the edge of the page
    # and hands in its own.
    DEFAULT_CELL_CLASSES = 'px-5 py-3'
    EMPTY_SIGN = '—'

    # Hours by the reader's number format ("12,5 h"); the footer of the overview's table sums
    # the rows and writes its total the same way.
    def self.hours_text(value)
      I18n.t('dashboard.briefing.sections.projects.table.hours',
             hours: ActiveSupport::NumberHelper.number_to_rounded(value, precision: 1))
    end

    def initialize(row:, organisation:, user:, show_billing:, inactive_statuses: [], name_path: nil,
                   cell_classes: DEFAULT_CELL_CLASSES, detail_cell_classes: nil, pin: false, pin_params: {},
                   unread_dot: false)
      super()
      @row = row
      @organisation = organisation
      @user = user
      @show_billing = show_billing
      @inactive_statuses = Array(inactive_statuses)
      @name_path = name_path
      @cell_classes = cell_classes
      @detail_cell_classes = detail_cell_classes
      @pin = pin
      @pin_params = pin_params
      @unread_dot = unread_dot
    end

    private

    attr_reader :row, :organisation, :user, :cell_classes, :detail_cell_classes

    def project
      row[:project]
    end

    def show_billing?
      @show_billing
    end

    def pin?
      @pin
    end

    def unread_dot?
      @unread_dot && row[:unread_count].to_i.positive?
    end

    # Where the name leads: the ticket list unless the caller names another page of the project.
    def name_path
      @name_path || helpers.organisation_project_tickets_path(organisation_id: organisation.id, project_id: project.id)
    end

    # Open tickets, and none of them moved for STALE_DAYS days.
    def stale?
      row[:open_count].positive? &&
        (row[:open_moved_at].nil? || row[:open_moved_at] < STALE_DAYS.days.ago)
    end

    def stale_reason
      t('dashboard.briefing.sections.projects.table.stale', count: STALE_DAYS)
    end

    def last_activity_classes
      return 'text-amber-800 font-bold' if stale?

      row[:last_activity_at] ? 'text-cream-600' : 'text-cream-500'
    end

    # The date in the format the reader chose for dates (ApplicationHelper#display_date).
    def last_activity_text
      return EMPTY_SIGN unless row[:last_activity_at]

      helpers.display_date(row[:last_activity_at].to_date, user: user)
    end

    def hours(value)
      self.class.hours_text(value)
    end

    # The project's ticket list, narrowed to its open tickets: the inactive status values (done and
    # backlog, by the project's own options) excluded. A project without such values needs no filter.
    def open_tickets_path(due_date: nil)
      filter = {}
      filter[:status] = @inactive_statuses if @inactive_statuses.any?
      filter[:due_date] = [due_date] if due_date
      params = filter.any? ? { filter: filter } : {}
      params[:filter_op] = { status: 'not' } if @inactive_statuses.any?
      helpers.organisation_project_tickets_path(organisation_id: organisation.id, project_id: project.id, **params)
    end

    def overdue_tickets_path
      open_tickets_path(due_date: 'overdue')
    end

    def unbilled_hours_path
      helpers.organisation_time_sessions_path(
        organisation, project_id_filter: project.id, status_filters: UNBILLED_STATUS_FILTERS, date_range: 'all'
      )
    end

    def pinned?
      row[:pinned] == true
    end

    def pin_label
      t(pinned? ? 'navigation.unpin_project' : 'navigation.pin_project')
    end

    def pin_path
      helpers.organisation_sidebar_pins_path(organisation_id: organisation.id)
    end

    def pin_form_params
      @pin_params.merge(project_id: project.id)
    end
  end
end
