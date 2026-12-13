# frozen_string_literal: true

module Api
  module V1
    # GET /api/v1/organisations/:organisation_id/meetings?q=&mine=&page=&per_page=
    #
    # The meetings of one organisation across its projects (API 1.28.0,
    # organisation_meetings.list), for a client that lists them where the web shows "Alle
    # Meetings". A controller of its own: POST on the same path stays MeetingsController#create,
    # and the list of one project and the single read stay as they are.
    #
    # * The list holds the meetings GET /api/v1/meetings/:id shows the same token, no other:
    #   the organisation of the path through the token (with_organisation_scope, an active
    #   membership), inside its tenant the relation of the read gate
    #   (Meetings::Readable.relation: MeetingPolicy::Scope, narrowed to the projects the token
    #   reaches). Search, `mine`, the total and the page only narrow that relation
    #   (Meetings::OrganisationList).
    # * Every organisation the token does not open is the one 404: missing, malformed, not
    #   named by the token, of a member who was deactivated or removed. An organisation it
    #   opens without a readable meeting answers 200 with an empty list.
    # * `q`, `page` and `per_page` by the strict rule of the project list
    #   (Knowledge::Lookup); `mine` absent or empty for every readable meeting, `1` for the
    #   meetings the token's owner created or takes part in with the account. Anything else
    #   is a 422, checked before the organisation, so it does not depend on whether one exists.
    # * A row is the row of the project list plus `project` (id and name) and `mine`. No
    #   text of a meeting, no participant.
    class OrganisationMeetingsController < BaseController
      # A `mine` the list cannot read.
      class InvalidMine < StandardError; end

      rescue_from Knowledge::Lookup::InvalidOption, InvalidMine, with: :invalid_input

      def index
        # Read raw, not through strong parameters: those would drop a list and let a
        # malformed request through as "no search" or "every meeting".
        options = Knowledge::Lookup.options(%i[q page per_page].index_with { |key| params[key] }, strict: true)
        own_only = own_only?(params[:mine])

        # The policy materializes project ids before the count. Keep the access checks
        # and all page reads in one snapshot so a revoked grant cannot admit a later meeting.
        page = ApplicationRecord.transaction(isolation: :repeatable_read) do
          ApplicationRecord.connection.execute('SET TRANSACTION READ ONLY')
          with_organisation_scope(Organisation.find_by(id: params[:organisation_id])) do
            load_page(options, own_only)
          end
        end

        render json: { data: page.meetings.map { |meeting| row(meeting, page) },
                       meta: { page: options.page, per_page: options.per_page, total: page.total } }
      end

      private

      def load_page(options, own_only)
        # Meetings::Readable.relation applies the policy scope and the token's reach.
        skip_policy_scope
        page = Meetings::OrganisationList.call(reader: current_user, token: current_token, search: options.query,
                                               own_only: own_only, page: options.page, per_page: options.per_page)
        person_ref.preload(page.meetings.map(&:creator))
        page
      end

      def row(meeting, page)
        Meetings::Serializer.organisation_row(meeting, person_ref: person_ref,
                                                       project_name: page.project_names[meeting.project_id],
                                                       mine: page.own_ids.include?(meeting.id))
      end

      # In the language of the token's owner (built inside the action). A text is quoted
      # back by its start only, as ListPaging.strict_number does; a list or an object is not
      # shown at all.
      def own_only?(value)
        return false if value.nil? || value == ''
        return true if value == '1'

        shown = value.is_a?(String) ? " #{value.truncate(ListPaging::QUOTED_LENGTH).inspect}" : ''
        raise InvalidMine, I18n.t('services.organisation_meetings.invalid_mine', shown: shown)
      end

      def invalid_input(exception)
        render_error(error: 'invalid_input', code: 'invalid_input', message: exception.message,
                     status: :unprocessable_content)
      end
    end
  end
end
