# frozen_string_literal: true

require 'rails_helper'

# What:  POST /api/v1/tickets/:ticket_id/posts with files, sent twice at the same
#        moment with one Idempotency-Key, over two connections with real commits:
#        one comment and one document are written, and the second request answers
#        what the first one answered.
# Why:   the store of the keys writes first and remembers then
#        (Mcp::IdempotencyStore), so two requests that arrive together both find
#        no stored answer. A client that retries an upload after a timeout while
#        the first request still runs would write the comment and its files twice.
#        PostsController#one_upload_per_key lets the requests of one token with one
#        key run one after the other.
RSpec.describe 'POST /api/v1/tickets/:ticket_id/posts with files sent twice at once', :ci_guard, type: :request do
  self.use_transactional_tests = false

  before do
    DatabaseCleaner.clean
    DatabaseCleaner.strategy = :truncation
    DatabaseCleaner.start
    Prosopite.pause
  end

  after { Prosopite.resume }

  let(:organisation) { create(:organisation) }
  let(:user) { create(:user, language_preference: 'en') }
  let(:project) { ActsAsTenant.with_tenant(organisation) { create(:project, organisation: organisation) } }
  let(:ticket) do
    ActsAsTenant.with_tenant(organisation) { create(:ticket, project: project, organisation: organisation, creator: user) }
  end
  let(:pat) do
    build(:personal_access_token, user: user, organisations: [organisation], read_only: false).tap do |token|
      token.token_hash = nil
      token.token_prefix = nil
      token.generate_token!
    end
  end
  let(:ready) { Queue.new }
  let(:release) { Queue.new }

  before do
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
      create(:project_permission, user: user, project: project, tickets_access: :read_write)
    end
    ticket
  end

  def counts = ActsAsTenant.without_tenant { [Post.count, PostDocument.count] }

  # One request on a session and a connection of its own. => [status, body]
  def send_in_thread(name, key)
    path = "/api/v1/tickets/#{ticket.id}/posts"
    headers = { 'Authorization' => "Bearer #{pat.token}", 'Idempotency-Key' => key }
    in_thread(name) do
      file = Rack::Test::UploadedFile.new(StringIO.new('A'), 'text/plain', original_filename: 'plan.txt')
      session = ActionDispatch::Integration::Session.new(Rails.application)
      session.post(path, params: { post: { body: 'Einmal' }, files: [file] }, headers: headers)
      [session.response.status, session.response.parsed_body]
    end
  end

  it 'writes the comment once: the second request waits for the key and answers what the first answered' do
    hold(Actors::SavePostDocuments, :call, :first, ready, release)
    first, first_pid = send_in_thread(:first, 'upload-race-1')
    Timeout.timeout(10) { ready.pop }
    second, second_pid = send_in_thread(:second, 'upload-race-1')

    expect(waiting_lock_kind(second_pid)).to eq('advisory')
    release << true
    answers = values_of(first, second)

    expect(answers.map(&:first)).to eq([201, 201])
    expect(answers.second.last).to eq(answers.first.last)
    expect(counts).to eq([1, 1])
  ensure
    stop([first, second], [first_pid, second_pid], release)
  end

  it 'lets a request with another key through while the first one still runs (the counterpart)' do
    hold(Actors::SavePostDocuments, :call, :first, ready, release)
    first, first_pid = send_in_thread(:first, 'upload-race-2')
    Timeout.timeout(10) { ready.pop }
    second, second_pid = send_in_thread(:second, 'upload-race-3')

    expect(values_of(second).first.first).to eq(201)
    expect(first).to be_alive
    release << true
    expect(values_of(first).first.first).to eq(201)
    expect(counts).to eq([2, 2])
  ensure
    stop([first, second], [first_pid, second_pid], release)
  end
end
