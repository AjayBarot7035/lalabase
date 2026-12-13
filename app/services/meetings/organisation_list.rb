# frozen_string_literal: true

# The meetings of one organisation across its projects, one page of them for a program
# (API 1.28.0, organisation_meetings.list).
#
# The caller hands in the meetings its reader may read: the policy scope inside the
# organisation's tenant, narrowed to the projects the token reaches. Everything here only
# narrows that relation (the reader's own meetings, the search, the page), so the rows, the
# hits of a search and the total never hold a meeting from outside it. The search matches
# inside transcripts (Meetings::ListQuery, Meeting.search_by_content); the order is the
# query's, one order over all projects.
#
# "Own" is one rule in two forms, a condition of the list and a question about a row: the
# reader created the meeting, or takes part in it with their account
# (meeting_participants.user_id). A participant who is a contact (person_id) or a name alone
# is nobody's account, whatever the name says. The condition is a subquery, not a join, so a
# meeting its reader created and takes part in is one row.
#
# Called inside the organisation's tenant: the participants and the projects are read there.
# Three statements beside the rows, whatever their number: the count, the projects of the
# page by name, and what Meetings::ListQuery preloads.
#
# Entry point: call
module Meetings
  class OrganisationList
    # One page: its meetings in order, the count of every hit, the names of their projects
    # by id and the ids of the reader's own meetings among them.
    Page = Struct.new(:meetings, :total, :project_names, :own_ids, keyword_init: true)

    def self.call(**) = new(**).call

    # @param scope [ActiveRecord::Relation] the meetings the reader may read
    # @param reader [User] whose own meetings `own_only` keeps and the rows mark
    # @param search [String] blank for no search
    def initialize(scope:, reader:, search:, own_only:, page:, per_page:)
      @scope = scope
      @reader = reader
      @search = search
      @own_only = own_only
      @page = page
      @per_page = per_page
    end

    def call
      rows = Meetings::ListQuery.call(scope: @own_only ? own(@scope) : @scope, search: @search)
      total = rows.count(:all)
      meetings = page_of(rows, total)
      Page.new(meetings: meetings, total: total, project_names: project_names(meetings),
               own_ids: meetings.select { |meeting| own?(meeting) }.to_set(&:id))
    end

    private

    def own(scope)
      taking_part = MeetingParticipant.where(user_id: @reader.id).select(:meeting_id)
      scope.where(creator_id: @reader.id).or(scope.where(id: taking_part))
    end

    # The same rule for a row of the page, from what the query preloaded.
    def own?(meeting)
      meeting.creator_id == @reader.id || meeting.meeting_participants.any? { |participant| participant.user_id == @reader.id }
    end

    # A page beyond the total reads no rows.
    def page_of(rows, total)
      offset = (@page - 1) * @per_page
      return [] if offset >= total

      rows.limit(@per_page).offset(offset).to_a
    end

    # Only of the projects on the page, and only what a row names of them. Each is a project
    # whose meetings the reader reads.
    def project_names(meetings)
      return {} if meetings.empty?

      Project.where(id: meetings.map(&:project_id).uniq).pluck(:id, :name).to_h
    end
  end
end
