# frozen_string_literal: true

# The figures of the projects of one organisation for one reader: open and overdue tickets,
# hours not billed yet, unread inbox rows, the last change of a ticket. The one reader behind
# the project table of the overview (Dashboard::DailyBriefing#projects_overview) and the
# projects page (Projects::Listing).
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
# Five grouped statements, whatever the number of projects. The rows come back with the
# projects that need attention first: most overdue tickets, then by name.
module Projects
  class Portfolio
    def self.call(**kwargs)
      new(**kwargs).call
    end

    def initialize(user:, organisation:, projects:)
      @user = user
      @organisation = organisation
      @projects = projects.to_a
    end

    # @return [Array<Hash>] one hash per project: :project, :open_count, :overdue_count,
    #   :unbilled_hours, :unread_count, :last_activity_at, :open_moved_at
    def call
      return [] if projects.empty?

      open_stats = open_stats_by_project
      rows = projects.map { |project| row_for(project, *open_stats[project.id]) }
      rows.sort_by { |row| [-row[:overdue_count], row[:project].name.to_s.downcase] }
    end

    private

    attr_reader :user, :organisation, :projects

    def row_for(project, open_count = nil, open_moved_at = nil)
      {
        project: project,
        open_count: open_count || 0,
        overdue_count: overdue_counts[project.id] || 0,
        unbilled_hours: ((unbilled_minutes[project.id] || 0) / 60.0).round(1),
        unread_count: unread_counts[project.id] || 0,
        last_activity_at: last_activity[project.id],
        open_moved_at: open_moved_at
      }
    end

    def project_ids
      @project_ids ||= projects.map(&:id)
    end

    def open_tickets
      @open_tickets ||= Tickets::OpenWork.new(user: user, organisation: organisation, project_ids: project_ids).open
    end

    # Per project: how many tickets are open, and when the latest of them moved.
    def open_stats_by_project
      open_tickets.group(:project_id)
                  .pluck(:project_id, Arel.sql('COUNT(*)'), Ticket.arel_table[:updated_at].maximum)
                  .to_h { |id, count, moved_at| [id, [count, moved_at]] }
    end

    def overdue_counts
      @overdue_counts ||= open_tickets.due_in_past.group(:project_id).count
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
  end
end
