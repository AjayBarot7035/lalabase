# frozen_string_literal: true

# The figures of the projects of one organisation for one reader: open and overdue tickets,
# hours not billed yet, unread inbox rows, the last change of a ticket. The one reader behind
# the project table of the overview (Dashboard::DailyBriefing#projects_overview) and the
# projects page (Projects::Listing): a new figure of a project goes in here, never into one of
# the two pages, so both keep showing the same numbers.
#
# `projects` is a relation the caller has already narrowed to what the reader may see
# (ProjectPolicy::Scope). Every figure goes through the scope of its own kind on top of that,
# so a reader without the tickets or the times of a project counts none there:
#   - open / overdue:  Tickets::OpenWork (the tickets the reader may read, by the project's own
#     inactive status values)
#   - hours not billed: TimeSessionPolicy::Scope. "Not billed" is billed: false, which holds both
#     buckets (already in a billing, and in none): the money still owed, the sum the drill-down
#     list shows. Not narrowed by billing_id: that would leave out what stands in a billing.
#   - unread:          Notification.inbox_unread, the inbox rule (areas, active projects)
#   - last activity:   TicketPolicy::Scope
#
# One grouped statement per figure, whatever the number of projects: a page of 60 projects
# costs what a page of 3 costs.
#
# The rows come back in the order of `projects`. Each page sorts them by its own rule (the
# overview by overdue tickets, the projects page by what the reader picked), so the portfolio
# does not pick an order a caller would only undo.
module Projects
  class Portfolio
    # A project with open tickets none of which moved for this many calendar days counts as stale
    # (Row#stale?). The number is the one the plan of the overview set (5.4); it gives no reason
    # beyond it, so a change needs no other place than this one.
    STALE_DAYS = 10

    # One project and its figures. A value, not a record: built here, read by the tables.
    #
    #   open_count, overdue_count  tickets the reader may read that are open (overdue: and due
    #                              before today)
    #   unbilled_hours             hours not billed yet, rounded to one decimal
    #   unread_count               unread inbox rows about the project
    #   last_activity_at           the last change of ANY ticket the reader may read (nil: none)
    #   open_moved_at              the last change of an OPEN ticket (nil: no open ticket); the
    #                              stale mark asks this one, see #stale?
    #   inactive_statuses          the status values that close a ticket in this project, as the
    #                              ticket list spells them: the links of the counts exclude them
    #                              to show exactly the tickets counted here
    Row = Data.define(:project, :open_count, :overdue_count, :unbilled_hours, :unread_count,
                      :last_activity_at, :open_moved_at, :inactive_statuses) do
      def open?
        open_count.positive?
      end

      # Open tickets, and none of them moved for STALE_DAYS days. A project without open tickets
      # is never stale, however old its last activity: nothing waits there. And a closed ticket
      # that moved yesterday does not make the open ones fresh, which is why this asks
      # open_moved_at and not last_activity_at.
      def stale?
        open? && (open_moved_at.nil? || open_moved_at < STALE_DAYS.days.ago)
      end

      def unread?
        unread_count.positive?
      end

      # Something to look at: an open ticket, an unread inbox row or hours still to bill. The
      # overview's widget in the mode "with_entries" shows only these projects.
      def entries?
        open? || unread? || unbilled_hours.positive?
      end
    end

    def self.call(**kwargs)
      new(**kwargs).call
    end

    def initialize(user:, organisation:, projects:)
      @user = user
      @organisation = organisation
      @projects = projects.to_a
    end

    # @return [Array<Row>] one row per project, in the order of `projects`
    def call
      return [] if projects.empty?

      projects.map { |project| row_for(project) }
    end

    private

    attr_reader :user, :organisation, :projects

    def row_for(project)
      open_count, open_moved_at = open_stats.fetch(project.id, [0, nil])

      Row.new(
        project: project,
        open_count: open_count,
        overdue_count: overdue_counts.fetch(project.id, 0),
        unbilled_hours: (unbilled_minutes.fetch(project.id, 0) / 60.0).round(1),
        unread_count: unread_counts.fetch(project.id, 0),
        last_activity_at: last_activity[project.id],
        open_moved_at: open_moved_at,
        inactive_statuses: inactive_statuses.fetch(project.id, [])
      )
    end

    def project_ids
      @project_ids ||= projects.map(&:id)
    end

    def open_work
      @open_work ||= Tickets::OpenWork.new(user: user, organisation: organisation, project_ids: project_ids)
    end

    # Per project: [how many tickets are open, when the latest of them moved]. One statement for
    # both, because the stale mark needs the second and costs no extra read that way.
    def open_stats
      @open_stats ||= open_work.open.group(:project_id)
                               .pluck(:project_id, Arel.sql('COUNT(*)'), Ticket.arel_table[:updated_at].maximum)
                               .to_h { |id, count, moved_at| [id, [count, moved_at]] }
    end

    def overdue_counts
      @overdue_counts ||= open_work.open.due_in_past.group(:project_id).count
    end

    def unbilled_minutes
      @unbilled_minutes ||= TimeSessionPolicy::Scope.new(
        user, TimeSession.where(project_id: project_ids, organisation: organisation)
      ).resolve.where(billed: false).group(:project_id).sum(:duration)
    end

    def unread_counts
      @unread_counts ||= Notification.inbox_unread(user, organisation)
                                     .where(project_id: project_ids)
                                     .group(:project_id)
                                     .count
    end

    def last_activity
      @last_activity ||= TicketPolicy::Scope.new(user, Ticket.where(project_id: project_ids))
                                            .resolve.group(:project_id).maximum(:updated_at)
    end

    # Read here, beside the counts they belong to, so the tables that draw the links do not each
    # ask OpenWork for them again.
    def inactive_statuses
      @inactive_statuses ||= open_work.inactive_status_options
    end
  end
end
