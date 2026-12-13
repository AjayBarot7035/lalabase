# frozen_string_literal: true

require 'rails_helper'

# API 1.28.0: GET /api/v1/organisations/:organisation_id/meetings, the meetings of one
# organisation across its projects, for a client that lists them where the web shows
# "Alle Meetings".
#
# What: one sorted, paged list over every project of the organisation whose meetings the
#   token's owner reads, each row with its project by name and whether the meeting is the
#   reader's own.
# Why: the list reads across projects and its search matches inside transcripts. It has to
#   hold exactly the meetings GET /api/v1/meetings/:id shows the same token, organisation by
#   organisation: in the rows, in the hits of a search and in every total.
RSpec.describe 'REST meetings of an organisation', :ci_guard, :real_transactions, type: :request do
  let(:organisation) { create(:organisation) }
  let(:other) { create(:organisation) }
  let(:project) { new_project(name: 'Website') }
  let(:creator) { Prosopite.pause { create(:user, first_name: 'Clara', last_name: 'Creator') } }
  let(:reader) { member(reads: [project], first_name: 'Rita', last_name: 'Reader') }
  let(:token) { token_for(reader) }
  let(:not_found_body) { { error: 'not_found', code: 'not_found' }.to_json }

  def within(owner, &) = Prosopite.pause { ActsAsTenant.with_tenant(owner, &) }

  def role_of(owner)
    @roles ||= {}
    @roles[owner.id] ||= within(owner) { create(:role, organisation: owner) }
  end

  def new_project(owner = organisation, **attributes)
    within(owner) { create(:project, organisation: owner, **attributes) }
  end

  def grant(user, to, meetings: 'read_only', tickets: 'no_access')
    within(to.organisation) do
      create(:project_permission, user: user, project: to, meetings_access: meetings, tickets_access: tickets)
    end
  end

  def join(user, owner, role: role_of(owner))
    within(owner) { create(:membership, user: user, organisation: owner, role: role, active: true) }
    user
  end

  def member(owner = organisation, reads: [], **names)
    user = join(Prosopite.pause { create(:user, **names) }, owner)
    reads.each { |readable| grant(user, readable) }
    user
  end

  def account_admin(owner = organisation)
    join(Prosopite.pause { create(:user) }, owner, role: within(owner) { create(:admin_role, organisation: owner) })
  end

  def token_for(user, organisations: [organisation], **reach)
    Prosopite.pause do
      build(:personal_access_token, user: user, read_only: true, organisations: organisations, **reach).tap do |pat|
        pat.token_hash = nil
        pat.token_prefix = nil
        pat.generate_token!
        pat.save!
      end
    end
  end

  def meeting(in_project = project, **attributes)
    within(in_project.organisation) do
      create(:meeting, { project: in_project, organisation: in_project.organisation, creator: creator,
                         title: 'Sprint review', occurred_at: 1.day.ago }.merge(attributes))
    end
  end

  def takes_part(in_meeting, **attributes)
    within(in_meeting.organisation) do
      create(:meeting_participant, { meeting: in_meeting, organisation: in_meeting.organisation }.merge(attributes))
    end
  end

  def read(path, pat: token)
    get path, headers: { 'Authorization' => "Bearer #{pat.token}" }
    response
  end

  def list(query = '', owner: organisation, pat: token)
    read("/api/v1/organisations/#{owner.id}/meetings#{query}", pat: pat)
  end

  def rows = response.parsed_body['data']
  def ids = rows.pluck('id')
  def total = response.parsed_body.dig('meta', 'total')

  # Every row of a list, page by page, as a client reads it. nil for a list that is not
  # answered at all.
  def every_row(owner, pat:, query: '', per_page: 2)
    Prosopite.pause do
      found = []
      (1..50).each do |page|
        list("?per_page=#{per_page}&page=#{page}#{query}", owner: owner, pat: pat)
        return nil unless response.status == 200

        expect(total).to be_an(Integer)
        break if rows.empty?

        found.concat(rows)
      end
      found
    end
  end

  # The ids among `meetings` that GET /api/v1/meetings/:id shows the token.
  def shown_one_by_one(meetings, pat:)
    Prosopite.pause do
      meetings.select { |candidate| read("/api/v1/meetings/#{candidate.id}", pat: pat).status == 200 }.map(&:id)
    end
  end

  def every_meeting
    Prosopite.pause { ActsAsTenant.without_tenant { Meeting.all.to_a } }
  end

  # The rule of the list: per organisation, the rows of all its pages are the meetings of
  # that organisation the single read shows the same token. match_array counts, so a row
  # that is missing and a row that comes twice both fail.
  def expect_pages_to_be_the_single_reads(pat, *owners)
    meetings = every_meeting
    shown = shown_one_by_one(meetings, pat: pat)

    owners.to_h do |owner|
      expected = meetings.select { |candidate| candidate.organisation_id == owner.id && shown.include?(candidate.id) }
      listed = every_row(owner, pat: pat)
      expect(listed&.pluck('id') || []).to match_array(expected.map(&:id))
      expect(total).to eq(expected.size) if listed
      [owner, expected.map(&:id)]
    end
  end

  describe 'the rows' do
    it 'lists the meetings of every readable project newest first, with the project and the page in meta' do
      second = new_project(name: 'Handbook')
      grant(reader, second)
      older = meeting(second, title: 'Older', occurred_at: 3.days.ago, duration_minutes: 45)
      newer = meeting(title: 'Newer', occurred_at: 1.day.ago)

      expect(list).to have_http_status(:ok)
      expect(response.parsed_body['meta']).to eq('page' => 1, 'per_page' => 10, 'total' => 2)
      expect(rows).to eq([
                           { 'id' => newer.id, 'project_id' => project.id, 'title' => 'Newer',
                             'occurred_at' => newer.occurred_at.iso8601, 'duration_minutes' => nil,
                             'creator' => { 'id' => creator.id, 'name' => 'Clara Creator', 'picture' => nil },
                             'project' => { 'id' => project.id, 'name' => 'Website' }, 'mine' => false },
                           { 'id' => older.id, 'project_id' => second.id, 'title' => 'Older',
                             'occurred_at' => older.occurred_at.iso8601, 'duration_minutes' => 45,
                             'creator' => { 'id' => creator.id, 'name' => 'Clara Creator', 'picture' => nil },
                             'project' => { 'id' => second.id, 'name' => 'Handbook' }, 'mine' => false }
                         ])
    end

    it 'carries no text of a meeting, no participant and no organisation' do
      held = meeting(notes: 'private notes', transcript: 'Anna: spoken words', generated_summary: 'Summary text')
      takes_part(held, display_name: 'Anna Albers')
      within(organisation) { held.update_columns(plain_text_version: 'plain words', summary_creation_error: 'boom') }

      expect(list).to have_http_status(:ok)
      expect(rows.first.keys).to contain_exactly('id', 'project_id', 'title', 'occurred_at', 'duration_minutes',
                                                 'creator', 'project', 'mine')
      expect(rows.first['project'].keys).to contain_exactly('id', 'name')
      expect(response.parsed_body.keys).to contain_exactly('data', 'meta')
      expect(response.parsed_body['meta'].keys).to contain_exactly('page', 'per_page', 'total')
      expect(response.body).not_to include('private notes', 'spoken words', 'Summary text', 'plain words', 'boom',
                                           'Anna Albers', organisation.id, organisation.name)
    end

    # Three creators with a picture: a picture read per row would be read three times.
    it 'names the picture of each creator, in one go, and answers a creator whose account is gone with the id alone' do
      painted = give_picture(member)
      gone = member
      meeting(creator: painted, occurred_at: 1.day.ago)
      meeting(creator: give_picture(member), occurred_at: 2.days.ago)
      meeting(creator: give_picture(member), occurred_at: 3.days.ago)
      meeting(creator: gone, occurred_at: 4.days.ago)
      within(organisation) { gone.soft_delete! }

      expect(list).to have_http_status(:ok)
      expect_picture_of(rows.first.dig('creator', 'picture'), painted)
      expect(rows.first(3).map { |row| row.dig('creator', 'picture', 'url') }.uniq.size).to eq(3)
      expect(rows.last['creator']).to eq('id' => gone.id, 'name' => nil, 'picture' => nil)
    end

    it 'lets a read-only token read and answers 401 without a token' do
      held = meeting

      expect(list).to have_http_status(:ok)
      expect(token).to be_read_only
      expect(ids).to eq([held.id])

      get "/api/v1/organisations/#{organisation.id}/meetings"
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'the order and the pages' do
    it 'sorts the projects together: by date, then by entry time, then by id, over every page' do
      second = new_project
      grant(reader, second)
      at = 2.days.ago.change(usec: 0)
      same_moment = %w[1 4 2 5 3].each_with_index.map do |digit, index|
        meeting(index.even? ? project : second, id: "00000000-0000-4000-8000-00000000000#{digit}",
                                                occurred_at: at, created_at: at)
      end
      entered_later = meeting(second, id: '00000000-0000-4000-8000-000000000000', occurred_at: at,
                                      created_at: at + 1.hour)
      newest = meeting(occurred_at: 1.day.ago)
      oldest = meeting(second, occurred_at: 9.days.ago)

      expect(every_row(organisation, pat: token).pluck('id'))
        .to eq([newest.id, entered_later.id, *same_moment.map(&:id).sort.reverse, oldest.id])
    end

    it 'answers the second page and counts every row on each page' do
      made = Array.new(5) { |index| meeting(occurred_at: (index + 1).days.ago) }

      list('?per_page=2&page=2')
      expect(ids).to eq(made[2..3].map(&:id))
      expect(response.parsed_body['meta']).to eq('page' => 2, 'per_page' => 2, 'total' => 5)

      list('?per_page=2&page=3')
      expect(ids).to eq([made[4].id])
      expect(total).to eq(5)
    end

    it 'answers a page beyond the end without rows, with the total, and reads no meeting for it' do
      meeting
      token
      statements = []
      counter = ->(*, payload) { statements << payload[:sql] }

      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record') { list('?page=2') }

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 2, 'per_page' => 10, 'total' => 1 })
      expect(statements.grep(/FROM "meetings"/).grep_v(/COUNT/i)).to be_empty
    end

    it 'takes 100 rows a page and an empty value as the default' do
      expect(list('?per_page=100&page=')).to have_http_status(:ok)
      expect(response.parsed_body['meta']).to include('per_page' => 100, 'page' => 1)

      expect(list('?per_page=&page=1&q=&mine=')).to have_http_status(:ok)
      expect(response.parsed_body['meta']).to include('per_page' => 10, 'page' => 1)
    end
  end

  describe 'an organisation without readable meetings' do
    let(:empty_answer) { { 'data' => [], 'meta' => { 'page' => 1, 'per_page' => 10, 'total' => 0 } } }

    it 'answers 200 and an empty list where there is no meeting' do
      expect(list).to have_http_status(:ok)
      expect(response.parsed_body).to eq(empty_answer)
    end

    it 'answers 200 and an empty list to a member who reads no meetings anywhere' do
      meeting(transcript: 'the secret word')
      tickets_only = member
      grant(tickets_only, project, meetings: 'no_access', tickets: 'read_only')
      without_project = member

      # Paused: Prosopite reads one call site asked for two tokens as an N+1.
      Prosopite.pause do
        [tickets_only, without_project].each do |user|
          expect(list(pat: token_for(user))).to have_http_status(:ok)
          expect(response.parsed_body).to eq(empty_answer)
          expect(list('?q=secret', pat: token_for(user))).to have_http_status(:ok)
          expect(response.parsed_body).to eq(empty_answer)
        end
      end
    end

    it 'answers 200 and an empty list to a token that reaches none of the projects with meetings' do
      meeting
      aside = new_project
      grant(reader, aside)

      expect(list(pat: token_for(reader, project_scopes: { organisation => [aside] }))).to have_http_status(:ok)
      expect(response.parsed_body).to eq(empty_answer)

      expect(list(pat: token_for(reader, project_scopes: { organisation => [] }))).to have_http_status(:ok)
      expect(response.parsed_body).to eq(empty_answer)
    end
  end

  describe 'the organisation in the path: one 404 in status and body' do
    before { meeting }

    def expect_not_found(answer)
      expect(answer).to have_http_status(:not_found)
      expect(answer.body).to eq(not_found_body)
    end

    it 'for a missing and for a malformed id' do
      expect_not_found(read("/api/v1/organisations/#{SecureRandom.uuid}/meetings"))
      expect_not_found(read('/api/v1/organisations/not-a-uuid/meetings'))
      expect_not_found(read('/api/v1/organisations/1/meetings'))
      expect_not_found(read('/api/v1/organisations/a%00b/meetings'))
    end

    it 'for an organisation the owner is no member of, whatever the token names' do
      meeting(new_project(other))

      expect_not_found(list(owner: other))
      expect_not_found(list(owner: other, pat: token_for(reader, all_organisations: true, organisations: [])))
    end

    it 'reads the organisation from the path, whatever a parameter of that name says' do
      join(reader, other)
      there = meeting(new_project(other).tap { |place| grant(reader, place) })
      here = within(organisation) { Meeting.pluck(:id) }
      pat = token_for(reader, organisations: [organisation, other])

      expect(list("?organisation_id=#{other.id}", pat: pat)).to have_http_status(:ok)
      expect(ids).to match_array(here)
      expect(list("?organisation_id=#{organisation.id}", owner: other, pat: pat)).to have_http_status(:ok)
      expect(ids).to eq([there.id])
    end

    it 'for an organisation of the owner that the token does not name' do
      join(reader, other)
      there = new_project(other)
      grant(reader, there)
      meeting(there)

      expect_not_found(list(owner: other))
      expect(list(owner: other, pat: token_for(reader, organisations: [organisation, other]))).to have_http_status(:ok)
    end

    it 'for a member who was deactivated, and for one who was removed' do
      within(organisation) { Membership.find_by!(user: reader, organisation: organisation).update!(active: false) }
      expect_not_found(list)
      expect_not_found(list('?mine=1&q=sprint'))

      within(organisation) { Membership.find_by!(user: reader, organisation: organisation).destroy! }
      expect_not_found(list)
    end

    it 'for an account admin who was deactivated' do
      admin = account_admin
      pat = token_for(admin)
      expect(list(pat: pat)).to have_http_status(:ok)

      within(organisation) { Membership.find_by!(user: admin, organisation: organisation).update!(active: false) }
      expect_not_found(list(pat: pat))
    end
  end

  describe 'the parameters, checked before the organisation' do
    ['per_page=0', 'per_page=101', 'per_page=-1', 'per_page=abc', 'per_page=1.5', 'page=0', 'page=abc',
     'page=100001', 'page[]=1', 'per_page[]=1', 'page[a]=1', 'q=a%00b', 'q[]=a', 'q[a]=b', 'mine=0', 'mine=2',
     'mine=true', 'mine=yes', 'mine=%201', 'mine=11', 'mine=1%00', 'mine[]=1', 'mine[]=', 'mine[a]=1'].each do |query|
      it "refuses #{query} with 422, whether the organisation exists, is reached or not" do
        meeting
        expect(list("?#{query}")).to have_http_status(:unprocessable_content)
        answer = response.body
        expect(response.parsed_body).to include('error' => 'invalid_input', 'code' => 'invalid_input')
        expect(response.parsed_body.keys).to contain_exactly('error', 'code', 'message')

        expect(read("/api/v1/organisations/#{SecureRandom.uuid}/meetings?#{query}"))
          .to have_http_status(:unprocessable_content)
        expect(response.body).to eq(answer)
        expect(list("?#{query}", owner: other)).to have_http_status(:unprocessable_content)
        expect(response.body).to eq(answer)
      end
    end

    it 'names a refused mine in the language of the token owner, by its start only' do
      list('?mine=true')
      expect(response.parsed_body['message']).to eq('ungültiger Wert für mine "true" (erwartet ist 1 oder kein Wert)')

      list('?mine[]=1')
      expect(response.parsed_body['message']).to eq('ungültiger Wert für mine (erwartet ist 1 oder kein Wert)')

      within(organisation) { reader.update!(language_preference: 'en') }
      list("?mine=#{'x' * 40}")
      expect(response.parsed_body['message']).to eq(%(invalid mine "#{'x' * 17}..." (expected 1 or no value)))

      list('?per_page=101')
      expect(response.parsed_body['message']).to eq('invalid per_page "101" (expected a whole number from 1 to 100)')
    end

    it 'takes a blank q for no search and trims the term' do
      found = meeting(title: 'Budget review')
      meeting(title: 'Something else')

      list('?q=%20')
      expect(total).to eq(2)
      list('?q=%20budget%20')
      expect(ids).to eq([found.id])
    end
  end

  describe 'what the list holds: the meetings the single read shows' do
    # Organisation A: a project read by a grant, one written by a grant, one without a
    # grant, one whose grant covers tickets only, one archived with a grant. Organisation B:
    # a granted project and one without a grant. The reader is a member of both.
    let(:written) { new_project(name: 'Written') }
    let(:closed) { new_project(name: 'Closed') }
    let(:tickets_only) { new_project(name: 'Tickets only') }
    let(:archived) { new_project(name: 'Archived') }
    let(:there) { new_project(other, name: 'There') }
    let(:closed_there) { new_project(other, name: 'Closed there') }
    let(:both) { token_for(reader, organisations: [organisation, other]) }
    let!(:world) do
      join(reader, other)
      grant(reader, written, meetings: 'read_write')
      grant(reader, tickets_only, meetings: 'no_access', tickets: 'read_write')
      grant(reader, archived)
      grant(reader, there)
      made = {
        here: [meeting(occurred_at: 1.day.ago), meeting(occurred_at: 4.days.ago), meeting(written, occurred_at: 2.days.ago)],
        hidden_here: [meeting(closed), meeting(tickets_only), meeting(archived)],
        there: [meeting(there, occurred_at: 3.days.ago), meeting(there, occurred_at: 5.days.ago)],
        hidden_there: [meeting(closed_there)]
      }
      within(organisation) { archived.update!(archived_at: Time.current) }
      made.transform_values { |meetings| meetings.map(&:id) }
    end

    it 'holds, per organisation, exactly the meetings a token of both organisations reads one by one' do
      listed = expect_pages_to_be_the_single_reads(both, organisation, other)

      expect(listed[organisation]).to match_array(world[:here])
      expect(listed[other]).to match_array(world[:there])
    end

    it 'does the same for a token of every organisation of its owner' do
      listed = expect_pages_to_be_the_single_reads(token_for(reader, all_organisations: true, organisations: []),
                                                   organisation, other)

      expect(listed[organisation]).to match_array(world[:here])
      expect(listed[other]).to match_array(world[:there])
    end

    it 'keeps the rows, the hits and the totals of two organisations apart' do
      within(other) { Meeting.where(id: world[:there].first).update_all(transcript: 'zirbelholz', plain_text_version: 'zirbelholz') }
      within(organisation) { Meeting.where(id: world[:here].first).update_all(title: 'Fichte') }

      list('?q=zirbelholz', pat: both)
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 10, 'total' => 0 })
      list('?q=zirbelholz', owner: other, pat: both)
      expect(ids).to eq([world[:there].first])
      expect(total).to eq(1)

      list('?q=fichte', owner: other, pat: both)
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 10, 'total' => 0 })
      list('?q=fichte', pat: both)
      expect(ids).to eq([world[:here].first])

      list(pat: both)
      expect(total).to eq(3)
      expect(rows.pluck('project_id')).to all(be_in([project.id, written.id]))
      list(owner: other, pat: both)
      expect(total).to eq(2)
      expect(rows.pluck('project_id')).to all(eq(there.id))
    end

    it 'never finds a meeting the reader cannot read, by its transcript or in the count' do
      within(organisation) do
        Meeting.where(id: world[:hidden_here]).update_all(transcript: 'the secret word', plain_text_version: 'the secret word')
      end
      within(other) do
        Meeting.where(id: world[:hidden_there]).update_all(transcript: 'the secret word', plain_text_version: 'the secret word')
      end

      expect(list('?q=secret', pat: both)).to have_http_status(:ok)
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 10, 'total' => 0 })
      expect(list('?q=secret', owner: other, pat: both)).to have_http_status(:ok)
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 10, 'total' => 0 })
    end

    it 'holds only the projects a token names, in rows, hits and totals' do
      limited = token_for(reader, organisations: [organisation, other], project_scopes: { organisation => [written, closed] })

      listed = expect_pages_to_be_the_single_reads(limited, organisation, other)
      expect(listed[organisation]).to eq([world[:here].last])
      expect(listed[other]).to match_array(world[:there])

      list('?q=sprint', pat: limited)
      expect(ids).to eq([world[:here].last])
      expect(total).to eq(1)
    end

    it 'holds only the projects a token names for an account admin as well' do
      limited = token_for(account_admin, project_scopes: { organisation => [written, archived] })

      listed = expect_pages_to_be_the_single_reads(limited, organisation, other)

      expect(listed[organisation]).to contain_exactly(world[:here].last, world[:hidden_here].last)
      expect(list('?q=sprint&per_page=100', pat: limited)).to have_http_status(:ok)
      expect(total).to eq(2)
    end

    it 'follows a grant that was removed and kept as a row' do
      within(organisation) { ProjectPermission.find_by!(user: reader, project: written).update!(deleted_at: Time.current) }

      listed = expect_pages_to_be_the_single_reads(both, organisation, other)

      expect(listed[organisation]).to match_array(world[:here].first(2))
    end

    it 'follows a role that only writes the meetings of every project' do
      writer = member
      within(organisation) { create(:project_write_permission, role: role_of(organisation), area: 'meetings') }

      listed = expect_pages_to_be_the_single_reads(token_for(writer), organisation, other)

      expect(listed[organisation]).to match_array(world[:here] + world[:hidden_here].first(2))
    end

    it 'follows a role that reads the meetings of every project, a refusal for one project included' do
      roamer = member
      within(organisation) { create(:project_read_permission, role: role_of(organisation), area: 'meetings') }
      grant(roamer, closed, meetings: 'no_access')

      listed = expect_pages_to_be_the_single_reads(token_for(roamer), organisation, other)

      expect(listed[organisation]).to match_array(world[:here] + [world[:hidden_here].second])
      expect(listed[other]).to be_empty
    end

    it 'shows an account admin every project, the archived one included, by name' do
      pat = token_for(account_admin)

      listed = expect_pages_to_be_the_single_reads(pat, organisation, other)

      expect(listed[organisation]).to match_array(world[:here] + world[:hidden_here])
      list('?per_page=100', pat: pat)
      expect(rows.to_h { |row| [row['id'], row.dig('project', 'name')] }[world[:hidden_here].last]).to eq('Archived')
    end

    it 'keeps an archived project from a member and from a role that reads every project' do
      within(organisation) { create(:project_read_permission, role: role_of(organisation), area: 'meetings') }

      list('?per_page=100', pat: both)
      expect(ids).not_to include(world[:hidden_here].last)
      expect(ids).to include(*world[:here])
    end

    it 'follows a right that is taken away, on the same token' do
      within(organisation) do
        ProjectPermission.find_by!(user: reader, project: written).update!(meetings_access: 'no_access')
      end
      listed = expect_pages_to_be_the_single_reads(both, organisation, other)
      expect(listed[organisation]).to match_array(world[:here].first(2))

      within(other) { Membership.find_by!(user: reader, organisation: other).update!(active: false) }
      listed = expect_pages_to_be_the_single_reads(both, organisation, other)
      expect(listed[organisation]).to match_array(world[:here].first(2))
      expect(listed[other]).to be_empty
      expect(list(owner: other, pat: both)).to have_http_status(:not_found)
      expect(response.body).to eq(not_found_body)
    end

    it 'follows a meeting that moves out of reach' do
      within(organisation) { Meeting.find(world[:here].first).update!(project: closed) }

      listed = expect_pages_to_be_the_single_reads(both, organisation, other)
      expect(listed[organisation]).to match_array(world[:here].last(2))
    end

    # The scope and show? agree on every grant there is. Each is held here on its own, as
    # the single read holds them: the list reads through the scope and nothing else.
    it 'lists nothing when the policy scope refuses everything' do
      allow_any_instance_of(MeetingPolicy::Scope).to receive(:resolve).and_return(Meeting.unscoped.none)

      expect(list('?per_page=100', pat: both)).to have_http_status(:ok)
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 100, 'total' => 0 })
    end
  end

  describe 'q' do
    it 'finds title, notes, transcript and summary across the projects, and counts only the hits' do
      second = new_project
      grant(reader, second)
      hits = [meeting(title: 'Budget review'), meeting(second, notes: 'the budget was cut'),
              meeting(transcript: 'Anna: about the budget'), meeting(second, generated_summary: 'Budget agreed')]
      meeting(title: 'Something else')

      list('?q=budget')
      expect(ids).to match_array(hits.map(&:id))
      expect(total).to eq(4)
    end

    it 'matches a percent sign as text' do
      meeting(title: 'Plain')

      list('?q=%25')
      expect(ids).to be_empty
    end
  end

  describe 'mine' do
    let(:colleague) { member(reads: [project], first_name: 'Rita', last_name: 'Reader') }
    let!(:created) { meeting(creator: reader, occurred_at: 1.day.ago, title: 'Budget, created') }
    let!(:joined) { meeting(occurred_at: 2.days.ago, title: 'Budget, joined').tap { |held| takes_part(held, user: reader, display_name: 'Rita Reader') } }
    let!(:created_and_joined) do
      meeting(creator: reader, occurred_at: 3.days.ago, title: 'Planning').tap do |held|
        takes_part(held, user: reader, display_name: 'Rita Reader')
        takes_part(held, user: colleague, display_name: 'Rita R.')
        takes_part(held, display_name: 'Anna Albers')
      end
    end
    let!(:not_mine) do
      contact = within(organisation) { create(:person, organisation: organisation, name: 'Rita Reader') }
      [
        meeting(occurred_at: 4.days.ago, title: 'Budget, a contact').tap { |held| takes_part(held, person: contact, display_name: 'Rita Reader') },
        meeting(occurred_at: 5.days.ago, title: 'Budget, a name').tap { |held| takes_part(held, display_name: 'Rita Reader') },
        meeting(occurred_at: 6.days.ago, title: 'Budget, a colleague', creator: colleague).tap do |held|
          takes_part(held, user: colleague, display_name: 'Rita Reader')
        end,
        meeting(occurred_at: 7.days.ago, title: 'Nobody')
      ]
    end

    it 'leaves everything in without it, and with an empty value' do
      list
      expect(total).to eq(7)
      list('?mine=')
      expect(total).to eq(7)
    end

    it 'holds what the owner created or takes part in with the account, each once' do
      expect(list('?mine=1')).to have_http_status(:ok)

      expect(ids).to eq([created.id, joined.id, created_and_joined.id])
      expect(total).to eq(3)
      expect(rows.pluck('mine')).to all(be(true))
    end

    it 'counts neither a contact nor a name nor the account of somebody else, whatever they are called' do
      list('?mine=1&per_page=100')

      expect(ids & not_mine.map(&:id)).to be_empty
    end

    # The participant was linked to a row of the people list that belongs to the owner's
    # account now (the row was linked to the account afterwards, or the participant was linked
    # to it while the owner was deactivated, and the owner came back): Meetings::AccountParticipants
    # and People::Contacts count it as the owner.
    it 'counts a participant linked to the owner\'s own row of the people list' do
      own_row = within(organisation) { create(:person, organisation: organisation, name: 'Rita Reader', user: reader) }
      through_row = meeting(occurred_at: 8.days.ago, title: 'Budget, through the row')
      takes_part(through_row, person: own_row, display_name: 'Rita Reader')

      list('?mine=1&per_page=100')
      expect(ids).to eq([created.id, joined.id, created_and_joined.id, through_row.id])

      list('?per_page=100')
      expect(rows.find { |row| row['id'] == through_row.id }['mine']).to be(true)
      expect(rows.count { |row| row['mine'] }).to eq(4)
    end

    it 'counts a row of the people list that belongs to another account for that account alone' do
      their_row = within(organisation) { create(:person, organisation: organisation, name: 'Rita Reader', user: colleague) }
      through_theirs = meeting(occurred_at: 8.days.ago, title: 'Budget, their row')
      takes_part(through_theirs, person: their_row, display_name: 'Rita Reader')

      list('?per_page=100')
      expect(total).to eq(8)
      expect(rows.find { |row| row['id'] == through_theirs.id }['mine']).to be(false)

      list('?mine=1&per_page=100')
      expect(ids).to eq([created.id, joined.id, created_and_joined.id])

      list('?mine=1&per_page=100', pat: token_for(colleague))
      expect(ids).to include(through_theirs.id)
    end

    it 'says on every row of the whole list whether it is the owner\'s own' do
      list('?per_page=100')

      expect(rows.to_h { |row| [row['id'], row['mine']] }).to eq(
        [created, joined, created_and_joined].to_h { |held| [held.id, true] }
          .merge(not_mine.to_h { |held| [held.id, false] })
      )
    end

    it 'narrows together with a search, in the rows and in the total' do
      list('?mine=1&q=budget')
      expect(ids).to eq([created.id, joined.id])
      expect(total).to eq(2)

      list('?mine=1&q=nobody')
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 10, 'total' => 0 })
    end

    it 'pages its rows without a gap and without a row twice' do
      expect(every_row(organisation, pat: token, query: '&mine=1', per_page: 1).pluck('id'))
        .to eq([created.id, joined.id, created_and_joined.id])
      expect(total).to eq(3)
    end

    it 'is the owner of the token, not the creator of the row' do
      list('?mine=1', pat: token_for(colleague))

      expect(ids).to eq([created_and_joined.id, not_mine.third.id])
      expect(rows.pluck('mine')).to all(be(true))
    end

    it 'never opens a meeting the owner created but reads no longer' do
      closed = new_project
      gone = meeting(closed, creator: reader, title: 'Budget, out of reach')
      takes_part(gone, user: reader, display_name: 'Rita Reader')

      list('?mine=1&per_page=100')
      expect(ids).not_to include(gone.id)
      expect(total).to eq(3)

      list('?mine=1', pat: token_for(reader, project_scopes: { organisation => [closed] }))
      expect(response.parsed_body).to eq('data' => [], 'meta' => { 'page' => 1, 'per_page' => 10, 'total' => 0 })
    end

    it 'never leaves the organisation of the path' do
      join(reader, other)
      there = new_project(other)
      grant(reader, there)
      own_there = meeting(there, creator: reader, title: 'Budget there')
      joined_there = meeting(there, occurred_at: 2.days.ago).tap { |held| takes_part(held, user: reader, display_name: 'Rita Reader') }
      pat = token_for(reader, organisations: [organisation, other])

      expect(every_row(organisation, pat: pat, query: '&mine=1').pluck('id'))
        .to eq([created.id, joined.id, created_and_joined.id])
      expect(total).to eq(3)
      expect(every_row(other, pat: pat, query: '&mine=1').pluck('id')).to eq([own_there.id, joined_there.id])
      expect(total).to eq(2)

      list('?mine=1&q=budget', pat: pat)
      expect(ids).to eq([created.id, joined.id])
      list('?mine=1&q=budget', owner: other, pat: pat)
      expect(ids).to eq([own_there.id])
    end
  end

  describe 'one snapshot per request' do
    count_sql = /SELECT COUNT\(\*\) FROM "meetings"/

    # sql.active_record fires after the statement, before Rails preloads the next
    # association. Wait here for the other connection to commit, even on a fast run.
    def list_with_change_after(statement, query, &change)
      pat = token
      reading = Thread.current
      writer = writer_pid = nil
      inject = lambda do |*, payload|
        next if writer || Thread.current != reading || !payload[:sql].match?(statement)

        writer, writer_pid = in_thread(tenant: organisation, &change)
        expect(writer_pid).not_to eq(backend_pid)
        values_of(writer)
      end

      ActiveSupport::Notifications.subscribed(inject, 'sql.active_record') { list(query, pat: pat) }
      expect(writer).to be_present, "request never ran #{statement.inspect}"
      expect(response).to have_http_status(:ok)
    ensure
      stop([writer], [writer_pid], nil) if writer&.alive?
    end

    it 'checks membership in the same snapshot as the organisation lookup' do
      held = meeting
      membership = within(organisation) { Membership.find_by!(user: reader, organisation: organisation) }

      list_with_change_after(/FROM "organisations" WHERE "organisations"\."id"/, '') { membership.update!(active: false) }

      expect(ids).to eq([held.id])
      expect(list).to have_http_status(:not_found)
    end

    # Starting a transaction at the count would pass the second case alone.
    # The policy already has the project ids in a Ruby array by then.
    {
      'the project id lookup' => /SELECT "project_permissions"\."project_id" FROM "project_permissions"/,
      'the count' => count_sql
    }.each do |moment, statement|
      it "excludes new meetings when access is revoked after #{moment}" do
        author = member
        grant(author, project, meetings: 'read_write')
        original = meeting(creator: author)
        permission = within(organisation) { ProjectPermission.find_by!(user: reader, project: project) }
        added = nil

        list_with_change_after(statement, '?per_page=1') do
          # Separate commits. The reader never had access to this newer meeting.
          permission.update!(meetings_access: 'no_access')
          added = Meeting.create!(project: original.project, creator: author, title: 'After revocation', occurred_at: Time.current)
        end

        expect(ids).to eq([original.id])
        expect(total).to eq(1)
        expect(read("/api/v1/meetings/#{added.id}")).to have_http_status(:not_found)
        expect(list).to have_http_status(:ok)
        expect(total).to eq(0)
      end
    end

    {
      'the count' => count_sql,
      'the page' => /SELECT "meetings"\."id", .* FROM "meetings".* LIMIT /,
      'the participant preload' => /SELECT "meeting_participants"\.\* FROM "meeting_participants"/
    }.each do |moment, statement|
      it "keeps the count, page and mine flag together when a participant leaves after #{moment}" do
        held = meeting
        participant = takes_part(held, user: reader, display_name: 'Rita Reader')

        list_with_change_after(statement, '?mine=1') { participant.destroy! }

        expect(total).to eq(1)
        expect(rows.pluck('id', 'mine')).to eq([[held.id, true]])
        expect(list('?mine=1')).to have_http_status(:ok)
        expect(total).to eq(0)
      end
    end

    it 'keeps the mine flag when the linked person disappears just before the people lookup' do
      person = within(organisation) { create(:person, organisation: organisation, name: 'Rita Reader', user: reader) }
      held = meeting
      takes_part(held, person: person, display_name: person.name)

      list_with_change_after(/SELECT "projects"\."id", "projects"\."name" FROM "projects"/, '?mine=1') { person.destroy! }

      expect(rows.pluck('id', 'mine')).to eq([[held.id, true]])
      expect(list('?mine=1')).to have_http_status(:ok)
      expect(total).to eq(0)
    end

    it 'keeps the original 25 rows when a new participant would push the last row onto page two' do
      original = Array.new(25) { |i| meeting(creator: reader, occurred_at: (i + 1).days.ago) }
      newer = meeting(occurred_at: 1.hour.ago)

      list_with_change_after(count_sql, '?mine=1&per_page=25') do
        MeetingParticipant.create!(meeting: newer, user: reader, display_name: 'Rita Reader')
      end

      expect(total).to eq(25)
      expect(ids).to eq(original.map(&:id))
      expect(list('?mine=1&per_page=25&page=2')).to have_http_status(:ok)
      expect(total).to eq(26)
      expect(ids).to eq([original.last.id])
    end
  end

  describe 'the statements' do
    # Each statement of a request with the values it was sent with: an array of
    # [sql, values], read as its SQL alone where only the text is asked.
    def statements_of(&)
      statements = []
      counter = lambda do |*, payload|
        next if payload[:name] == 'SCHEMA'

        statements << [payload[:sql], Array(payload[:type_casted_binds])]
      end
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
      statements
    end

    def sql_of(statements) = statements.map(&:first)

    it 'reads the rows once without a text column, and creators, projects and participants in one go each' do
      second = new_project
      grant(reader, second)
      [project, second, project].each do |place|
        held = meeting(place, transcript: 'long words', creator: member)
        takes_part(held, user: reader, display_name: 'Rita Reader')
        takes_part(held, display_name: 'Anna Albers')
      end
      token

      statements = sql_of(statements_of { list })

      expect(ids.size).to eq(3)
      meetings = statements.grep(/FROM "meetings"/).grep_v(/COUNT/i)
      expect(meetings.size).to eq(1)
      expect(meetings.first).not_to match(/transcript|notes|generated_summary|"meetings"\.\*|plain_text_version/)
      expect(statements.grep(/FROM "meetings"/).grep(/COUNT/i).size).to eq(1)
      expect(statements.grep(/FROM "meeting_participants"/).size).to eq(1)
      expect(statements.grep(/SELECT "projects"\."id", "projects"\."name" FROM "projects"/).size).to eq(1)
      # The three rows have three creators: read in one go, none for a row of its own. The
      # one account read by its id is the owner of the token.
      users = statements.grep(/FROM "users"/)
      expect(users.grep(/"users"\."id" IN \(/).size).to be_between(1, 2)
      expect(users.grep(/"users"\."id" = /).size).to eq(1)
      expect(users.size).to be <= 3
      # No participant here is linked to a row of the people list: no people are read.
      expect(statements.grep(/FROM "people"/)).to be_empty
    end

    # Every participant of the page is asked (none is the owner), so a name alone would reach
    # the people read if it did not wait for a participant linked to a row.
    it 'reads no people for a page whose participants are names and the accounts of others' do
      held = meeting(creator: member)
      takes_part(held, display_name: 'Anna Albers')
      takes_part(held, user: member, display_name: 'Bert Bauer')
      token

      statements = sql_of(statements_of { list })

      expect(rows.pluck('mine')).to eq([false])
      expect(statements.grep(/FROM "people"/)).to be_empty
    end

    it 'reads the owner\'s rows of the people list once, in the organisation, for a page that links participants to rows' do
      own_row = within(organisation) { create(:person, organisation: organisation, name: 'Rita Reader', user: reader) }
      contact = within(organisation) { create(:person, organisation: organisation, name: 'Anna Albers') }
      3.times do
        held = meeting(creator: member)
        takes_part(held, person: own_row, display_name: 'Rita Reader')
        takes_part(held, person: contact, display_name: 'Anna Albers')
      end
      token

      statements = statements_of { list }

      expect(rows.pluck('mine')).to eq([true, true, true])
      people = statements.select { |sql, _| sql.match?(/FROM "people"/) }
      expect(people.size).to eq(1)
      sql, values = people.first
      place = sql[/"people"\."organisation_id" = (\$\d+|'[^']+')/, 1]
      expect(place).to be_present, "without the organisation: #{sql}"
      expect(place.start_with?('$') ? values[place.delete('$').to_i - 1] : place.delete("'")).to eq(organisation.id)
    end

    it 'names the organisation in every statement that reads meetings, participants or projects' do
      takes_part(meeting, user: reader, display_name: 'Rita Reader')
      requests = { token => '?mine=1&q=sprint', token_for(account_admin) => '',
                   token_for(reader, project_scopes: { organisation => [project] }) => '?q=sprint' }

      # Three requests in one example: the same statements again are no N+1.
      Prosopite.pause do
        requests.each do |pat, query|
          statements = statements_of { list(query, pat: pat) }

          expect(ids.size).to eq(1)
          %w[meetings meeting_participants projects].each do |table|
            reads = statements.select { |sql, _| sql.match?(/FROM "#{table}"/) }
            expect(reads).not_to be_empty, "no statement read #{table}"
            reads.each do |sql, values|
              place = sql[/"#{table}"\."organisation_id" = (\$\d+|'[^']+')/, 1]
              expect(place).to be_present, "without the organisation: #{sql}"
              named = place.start_with?('$') ? values[place.delete('$').to_i - 1] : place.delete("'")
              expect(named).to eq(organisation.id), "another organisation: #{sql}"
            end
          end
        end
      end
    end

    # Cached statements count as well: whether one is answered from the query cache depends
    # on the order of the ids it names.
    it 'asks the same number of statements for one project with one row and for many of both' do
      admin_token = token_for(account_admin)
      meeting(creator: member)
      count = ->(pat) { statements_of { expect(list('?per_page=100', pat: pat)).to have_http_status(:ok) }.size }

      Prosopite.pause do
        [token, admin_token].each { |pat| count.call(pat) } # the first request of a token also stamps its use
        few = [token, admin_token].map { |pat| count.call(pat) }

        6.times do
          place = new_project
          grant(reader, place)
          3.times do
            held = meeting(place, creator: member)
            takes_part(held, user: reader, display_name: 'Rita Reader')
          end
        end

        # A token stamps its use again after a while; the rows above may have taken that long.
        [token, admin_token].each { |pat| pat.update_columns(last_used_at: Time.current) }
        expect([token, admin_token].map { |pat| count.call(pat) }).to eq(few)
        expect(rows.size).to eq(19)
      end
    end
  end

  describe 'beside the other meeting routes' do
    it 'is an action of its own, and the other three keep theirs' do
      routes = Rails.application.routes
      id = SecureRandom.uuid

      expect(routes.recognize_path("/api/v1/organisations/#{id}/meetings", method: :get))
        .to include(controller: 'api/v1/organisation_meetings', action: 'index', organisation_id: id)
      expect(routes.recognize_path("/api/v1/organisations/#{id}/meetings", method: :post))
        .to include(controller: 'api/v1/meetings', action: 'create', organisation_id: id)
      expect(routes.recognize_path("/api/v1/projects/#{id}/meetings", method: :get))
        .to include(controller: 'api/v1/meetings', action: 'index', project_id: id)
      expect(routes.recognize_path("/api/v1/meetings/#{id}", method: :get))
        .to include(controller: 'api/v1/meetings', action: 'show', id: id)
    end

    it 'leaves the list of a project and the single read without the new fields' do
      held = meeting

      read("/api/v1/projects/#{project.id}/meetings")
      expect(rows.first.keys).to contain_exactly('id', 'project_id', 'title', 'occurred_at', 'duration_minutes', 'creator')
      read("/api/v1/meetings/#{held.id}")
      expect(response.parsed_body['data'].keys).not_to include('project', 'mine')
    end

    it 'is named in the capabilities of the server' do
      read('/api/v1/me')

      expect(response.parsed_body.dig('data', 'capabilities')).to include('organisation_meetings.list')
      expect(Api::V1::Capabilities::ENDPOINTS['organisation_meetings.list'])
        .to eq(['GET', '/api/v1/organisations/:organisation_id/meetings'])
    end
  end
end
