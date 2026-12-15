# frozen_string_literal: true

# Overview widget: the per-project table (plan of the overview 5.4): open tickets, overdue tickets,
# hours not billed yet, last activity. A thin wrapper around Dashboard::DailyBriefing#projects_overview
# (already policy-scoped, sorted by overdue tickets). Permission-only should_render? (always true): the
# table is org-wide and self-scopes, so an empty result is shown via the in-component empty state, not
# a hidden widget.
#
# A row is drawn by Projects::TableRowComponent (variant :overview), the row of the projects page as
# well: the links of the counts, the red of overdue tickets and the amber of a stale project are
# described and decided there, the figures in Projects::Portfolio::Row. This widget adds the head,
# the footer with the totals and the choice of projects.
#
# No column "without a person" (the plan asked for one): the ticket list cannot filter for "nobody
# assigned" yet, and a count whose link cannot show its tickets waits for that filter.
#
# The total of the hours links nowhere: it sums the rows shown, and the time list filters one project
# or none (and then shows archived and left-out projects too). "Zeit und Abrechnung" links them all.
#
# Project selection (config from the editor): `mode` picks WHICH projects show — all (default),
# `selected` (an explicit `selected_ids` list), `pinned` (sidebar-nav pins), or `with_entries`
# (Portfolio::Row#entries?: open tickets, unread notifications OR not-yet-billed hours). The filter
# runs in-memory over the shared briefing's already policy-scoped projects_overview, so it adds no
# query and can never surface a project the viewer may not see (stale/inaccessible ids simply drop out).
class Overview::ProjectsTableComponent < ViewComponent::Base
  # Single source of truth for the selection modes, shared by all three call sites: the registry
  # `parse` (save whitelist), this component (render whitelist + filter), and the editor radio group.
  # DEFAULT_MODE is the unfiltered table and is never persisted (parse strips it). The editor offers
  # DEFAULT_MODE first, then the SELECTION_MODES; each mode's i18n label is "...mode_<mode>".
  DEFAULT_MODE = 'all'
  SELECTION_MODES = %w[selected pinned with_entries].freeze
  EDITOR_MODES = ([DEFAULT_MODE] + SELECTION_MODES).freeze

  def initialize(organisation:, user:, briefing:, mode: nil, selected_ids: nil)
    @organisation = organisation
    @user = user
    @briefing = briefing
    @mode = mode.to_s.presence_in(SELECTION_MODES) # nil/forged => all
    @selected_ids = Array(selected_ids).map(&:to_s)
  end

  def should_render?
    true
  end

  private

  attr_reader :organisation, :user, :briefing

  # The column of the hours, in the head and the footer: the rule of the row, so head, rows and
  # footer agree (Projects::TableRowComponent.hours_column?).
  def hours_column?
    Projects::TableRowComponent.hours_column?(user: user, organisation: organisation)
  end

  # The padding of the row's cells, for the head and the footer.
  def cell_padding
    Projects::TableRowComponent::CELL_PADDING.fetch(:overview)
  end

  def project_rows
    @project_rows ||= filter_rows(briefing.projects_overview)
  end

  # Applies the configured selection mode. One place so body, footer totals and the empty state
  # all agree on the same filtered set.
  def filter_rows(rows)
    case @mode
    when 'selected'     then rows.select { |row| @selected_ids.include?(row.project.id.to_s) }
    when 'pinned'       then rows.select { |row| user.sidebar_pins.project_pinned?(organisation, row.project.id) }
    when 'with_entries' then rows.select(&:entries?)
    else rows
    end
  end

  def hours(value)
    Projects::TableRowComponent.hours_text(value)
  end

  # Mode-specific empty-state copy so an empty table explains WHY it is empty (no selection / no
  # pins / nothing open) instead of the generic "no access" line, which only fits the `all` mode.
  def empty_state_message
    case @mode
    when 'selected'     then t('dashboard.briefing.sections.projects.empty_selected')
    when 'pinned'       then t('dashboard.briefing.sections.projects.empty_pinned')
    when 'with_entries' then t('dashboard.briefing.sections.projects.empty_with_entries')
    else t('dashboard.briefing.sections.projects.empty')
    end
  end

  # Footer totals. Rounded to match the per-row hour formatting.
  def total_open
    project_rows.sum(&:open_count)
  end

  def total_overdue
    project_rows.sum(&:overdue_count)
  end

  def total_unbilled
    project_rows.sum(&:unbilled_hours).round(1)
  end

  def current_organisation
    organisation
  end
end
