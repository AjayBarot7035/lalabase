# frozen_string_literal: true

module Projects
  # One row of a project table: the name, open tickets, overdue tickets, hours not billed yet and
  # the last activity of one project, from a Projects::Portfolio::Row. Drawn by the project table
  # of the overview (Overview::ProjectsTableComponent) and by the projects page
  # (organisations/projects/_list), so a figure reads and links the same in both.
  #
  # Every count links to the list that shows exactly those tickets or hours: the project's ticket
  # list with the project's own inactive status values excluded (open), with the due preset
  # "overdue" on top (overdue), and the time list narrowed to the project and to what is not
  # billed.
  #
  # A number that needs attention is marked in colour AND weight, never with a state word like
  # "Achtung" (rule 3 of the surface rules, F54): overdue counts are red, the colour of too late;
  # the last activity of a stale project (Portfolio::Row#stale?) is amber, with its reason in the
  # title and for a screen reader. Colour alone would say nothing to somebody who cannot tell red
  # from green.
  #
  # Where the row stands (`variant`) decides the few things the two tables draw differently:
  #
  #   :overview       the widget of the overview: cells inside a framed box, the name leads to
  #                   the project's ticket list, as it did before the projects page existed
  #   :projects_page  the page of the projects: cells on the edge of the page, the name leads to
  #                   the project itself (ProjectsController#show, its start page), a dot behind
  #                   the name for unread inbox rows, a pin in front of it; the hours and the date
  #                   hide on a narrow screen, so the pin, the name and the two counts fit a phone
  #
  # Figures and dates stand in the font of the page, as in the lists of tickets and meetings, with
  # digits of one width (tabular-nums), so they line up down a column.
  #
  # The heads of both tables read CELL_PADDING and HIDDEN_WHEN_NARROW as well, so a head cell and
  # the cells below it cannot drift apart.
  class TableRowComponent < ViewComponent::Base
    VARIANTS = %i[overview projects_page].freeze

    CELL_PADDING = {
      overview: 'px-5 py-3',
      # The page has no frame: the outer cells take the row inset (.projects-table).
      projects_page: 'px-4 py-3'
    }.freeze

    # Below 640 px (Tailwind's sm) the cell goes.
    HIDDEN_WHEN_NARROW = 'hidden sm:table-cell'

    # What a cell without a figure shows (a count of zero, or no last activity).
    EMPTY_SIGN = '—'

    # Whether a table draws the column of the hours: only for a reader with time access in some
    # project of the organisation. Portfolio scopes the hours of everybody else to zero, and a
    # column of zeros would read as "nothing to bill" instead of "not yours to see". Asked by the
    # head of each table and by each row, so head and rows always agree; Current memoises the
    # answer for the request.
    def self.hours_column?(user:, organisation:)
      Current.area_access_anywhere?(user, organisation, :time_sessions, :read)
    end

    # Hours by the reader's number format ("12,5 h"). The footer of the overview's table sums the
    # rows and writes its total through this as well.
    def self.hours_text(value)
      I18n.t('dashboard.briefing.sections.projects.table.hours',
             hours: ActiveSupport::NumberHelper.number_to_rounded(value, precision: 1))
    end

    # @param row [Projects::Portfolio::Row]
    # @param variant [Symbol] one of VARIANTS
    # @param pinned [Boolean] projects page only: whether the reader pinned the project
    # @param pin_form_params [Hash] projects page only: what the pin form sends besides the
    #   project, i.e. the list state the answer draws the list in again (ProjectsListing)
    def initialize(row:, organisation:, user:, variant: :overview, pinned: false, pin_form_params: {})
      super()
      raise ArgumentError, "unknown variant #{variant.inspect}" unless VARIANTS.include?(variant)

      @row = row
      @organisation = organisation
      @user = user
      @variant = variant
      @pinned = pinned
      @pin_form_params = pin_form_params
    end

    private

    attr_reader :row, :organisation, :user

    def project
      row.project
    end

    def projects_page?
      @variant == :projects_page
    end

    def pinned?
      @pinned
    end

    def hours_column?
      self.class.hours_column?(user: user, organisation: organisation)
    end

    def unread_dot?
      projects_page? && row.unread?
    end

    def cell_classes
      CELL_PADDING.fetch(@variant)
    end

    # The hours and the date: the two cells a phone can do without on the projects page.
    def detail_cell_classes
      class_names(cell_classes, HIDDEN_WHEN_NARROW => projects_page?)
    end

    def name_path
      if projects_page?
        helpers.organisation_project_path(organisation_id: organisation.id, id: project.id)
      else
        helpers.organisation_project_tickets_path(organisation_id: organisation.id, project_id: project.id)
      end
    end

    # A count above zero as a link to its list, else the empty sign. `text` differs from the
    # value only for the hours, which carry their unit.
    def figure_cell_content(value, path:, link_classes:, text: value)
      return tag.span(EMPTY_SIGN, class: 'text-cream-500') unless value.positive?

      link_to text, path, class: "#{link_classes} hover:underline decoration-2 underline-offset-2"
    end

    def stale_reason
      t('dashboard.briefing.sections.projects.table.stale', count: Projects::Portfolio::STALE_DAYS)
    end

    def last_activity_classes
      return 'text-amber-800 font-bold' if row.stale?

      row.last_activity_at ? 'text-cream-600' : 'text-cream-500'
    end

    # The date in the format the reader chose for dates (ApplicationHelper#display_date).
    def last_activity_text
      return EMPTY_SIGN unless row.last_activity_at

      helpers.display_date(row.last_activity_at.to_date, user: user)
    end

    # The project's ticket list, narrowed to its open tickets: the inactive status values (done and
    # backlog, by the project's own options) excluded. A project without such values needs no filter.
    def open_tickets_path(due_date: nil)
      inactive = row.inactive_statuses
      filter = {}
      filter[:status] = inactive if inactive.any?
      filter[:due_date] = [due_date] if due_date
      params = filter.any? ? { filter: filter } : {}
      params[:filter_op] = { status: 'not' } if inactive.any?
      helpers.organisation_project_tickets_path(organisation_id: organisation.id, project_id: project.id, **params)
    end

    def overdue_tickets_path
      open_tickets_path(due_date: 'overdue')
    end

    # The time list narrowed to the project and to the two billing states of a booking that is
    # not billed yet (already in a billing, or in none: Projects::Portfolio counts both), over all
    # time, as the overview's other hours link there (Overview::PortfolioLinks).
    def unbilled_hours_path
      helpers.time_list_path(organisation, project: project, date_range: 'all',
                                           status_filters: Overview::PortfolioLinks::UNBILLED_STATUS_KEYS)
    end

    def pin_label
      t(pinned? ? 'navigation.unpin_project' : 'navigation.pin_project')
    end

    # The endpoint of the sidebar's pins (Organisations::SidebarPinsController): a pin set here is
    # the same pin as one set in the sidebar, there is no second store.
    def pin_path
      helpers.organisation_sidebar_pins_path(organisation_id: organisation.id)
    end

    # `pinned` is the state a click asks for, not a toggle: the row may be stale (a pin set in the
    # sidebar meanwhile), and the click must do what the button's name says.
    def pin_form_params
      @pin_form_params.merge(project_id: project.id, pinned: pinned? ? '0' : '1')
    end
  end
end
