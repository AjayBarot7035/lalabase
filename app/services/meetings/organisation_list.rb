# frozen_string_literal: true

# The meetings of one organisation across its projects, one page of them for a program
# (API 1.28.0, organisation_meetings.list).
#
# Which meetings those are is the read gate's answer (Meetings::Readable.relation: the
# policy scope inside the organisation's tenant, narrowed to the projects the token
# reaches), asked here and not handed in, so no caller can list from a wider relation.
# Everything else only narrows it (the reader's own meetings, the search, the page): the
# rows, the hits of a search and the total never hold a meeting from outside it. The search
# matches inside transcripts (Meetings::ListQuery, Meeting.search_by_content); the order is
# the query's, one order over all projects.
#
# "Own" is one rule in two forms: the condition of the list is Meeting.own_by (the reader
# created the meeting, or takes part in it with their account; a subquery, so each meeting is
# one row), and #own? asks the same of a row from what the query preloaded.
#
# Called inside the organisation's tenant: the participants and the projects are read there.
# Beside the rows it asks a fixed number of statements, whatever the number of projects and
# rows: the count, the projects of the page by name, the reader's own rows of the people list
# (only for a page with a participant linked to a row), and the two preloads of
# Meetings::ListQuery (participants, creators).
#
# Entry point: call
module Meetings
  class OrganisationList
    # One page: its meetings in order, the count of every hit, the names of their projects
    # by id and the ids of the reader's own meetings among them.
    Page = Struct.new(:meetings, :total, :project_names, :own_ids, keyword_init: true)

    def self.call(**) = new(**).call

    # @param reader [User] the owner of the token: who reads, whose own meetings `own_only`
    #   keeps and the rows mark
    # @param token [PersonalAccessToken] its reach narrows the projects
    # @param search [String] blank for no search
    def initialize(reader:, token:, search:, own_only:, page:, per_page:)
      @reader = reader
      @token = token
      @search = search
      @own_only = own_only
      @page = page
      @per_page = per_page
    end

    def call
      readable = Meetings::Readable.relation(user: @reader, token: @token)
      rows = Meetings::ListQuery.call(scope: @own_only ? readable.own_by(@reader) : readable, search: @search)
      total = rows.count(:all)
      meetings = ListPaging.rows_of(rows, page: @page, per_page: @per_page, total: total)
      Page.new(meetings: meetings, total: total, project_names: project_names(meetings),
               own_ids: meetings.select { |meeting| own?(meeting) }.to_set(&:id))
    end

    private

    # Meeting.own_by for a row of the page, from what the query preloaded. The reader's own
    # rows of the people list are read once, and only for a page with a participant linked
    # to a row.
    def own?(meeting)
      meeting.creator_id == @reader.id || meeting.meeting_participants.any? { |participant| reader?(participant) }
    end

    def reader?(participant)
      return participant.user_id == @reader.id if participant.user_id

      participant.person_id.present? && own_person_ids.include?(participant.person_id)
    end

    def own_person_ids
      @own_person_ids ||= Person.where(user_id: @reader.id).pluck(:id).to_set
    end

    # Only of the projects on the page, and only what a row names of them. Each is a project
    # whose meetings the reader reads.
    def project_names(meetings)
      return {} if meetings.empty?

      Project.where(id: meetings.map(&:project_id).uniq).pluck(:id, :name).to_h
    end
  end
end
