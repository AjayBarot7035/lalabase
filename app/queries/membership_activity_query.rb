# frozen_string_literal: true

# The overview always describes the entire membership. Filters only narrow the log.
class MembershipActivityQuery
  FILTERS = %i[category status action_type date_from date_to].freeze

  attr_reader :filters

  def initialize(membership:, filters:)
    @scope = UserActivity.for_user(membership.user_id).for_organisation(membership.organisation_id)
    @filters = filters.to_h.symbolize_keys.compact_blank
  end

  def filtered?
    filters.any?
  end

  def results
    rows = @scope.includes(:trackable).recent.order(id: :desc)
    rows = rows.for_category(filters[:category]) if filters[:category]
    rows = rows.for_action(filters[:action_type]) if filters[:action_type]
    rows = rows.where(status: filters[:status]) if filters[:status]
    from = date(:date_from)
    to = date(:date_to)
    rows = rows.where(created_at: from.beginning_of_day..) if from
    rows = rows.where(created_at: ..to.end_of_day) if to
    rows
  end

  def category_counts
    @category_counts ||= @scope.group(:category).count.sort_by { |category, count| [-count, category] }.to_h
  end

  def total
    category_counts.values.sum
  end

  def logins
    @scope.for_action(UserActivity::ACTIONS[:login]).count
  end

  def last_login
    @scope.for_action(UserActivity::ACTIONS[:login]).maximum(:created_at)
  end

  def failed_logins
    @scope.for_action(UserActivity::ACTIONS[:login_failed]).where(created_at: 24.hours.ago..).count
  end

  private

  def date(key)
    Date.iso8601(filters[key]) if filters[key].present?
  rescue Date::Error
    nil
  end
end
