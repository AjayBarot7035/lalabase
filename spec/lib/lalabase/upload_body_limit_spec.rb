# frozen_string_literal: true

require 'rails_helper'

# What:  Lalabase::UploadBodyLimit on its own: where its boundary lies, which requests it
#        reads at all, and that its doors come from the routes.
# Type:  Unit spec of the middleware with an application that only says it was reached.
#        :ci_guard. The same refusal through the whole stack, with the rows that are not
#        written: spec/requests/upload_body_limit_spec.rb.
RSpec.describe Lalabase::UploadBodyLimit, :ci_guard do
  let(:limit) { Lalabase::UploadLimits::MAX_REQUEST_BYTES }
  let(:reached) { [] }
  let(:app) { ->(env) { reached << env['PATH_INFO'] and [200, {}, ['reached']] } }
  let(:middleware) { described_class.new(app) }
  let(:tickets_path) { '/org/o-1/projects/p-1/tickets' }

  def answer(path, method: 'POST', **headers)
    env = Rack::MockRequest.env_for(path, method: method, input: 'x')
    env.delete('CONTENT_LENGTH')
    headers.each { |name, value| env[name.to_s] = value }
    middleware.call(env)
  end

  it 'takes a body exactly at the limit and refuses one byte more' do
    status, = answer(tickets_path, CONTENT_LENGTH: limit.to_s)
    expect(status).to eq(200)

    status, = answer(tickets_path, CONTENT_LENGTH: (limit + 1).to_s)
    expect(status).to eq(413)
    expect(reached).to eq([tickets_path])
  end

  it 'bounds all three API writes before parsing and returns JSON' do
    %w[/api/v1/tickets/t/posts /api/v1/organisations/o/conversations /api/v1/conversations/c/posts].each do |path|
      status, headers, body = answer(path, CONTENT_LENGTH: (limit + 1).to_s)
      expect(status).to eq(413), path
      expect(headers['content-type']).to eq('application/json')
      expect(JSON.parse(body.join)).to eq('error' => 'body_too_large', 'code' => 'invalid_input')
      expect(answer(path, HTTP_TRANSFER_ENCODING: 'chunked').first).to eq(411)
    end
    expect(reached).to be_empty
  end

  it 'leaves every other path alone, whatever its body' do
    ['/api/v1/tickets/t-1/posts/p-1', '/org/o-1/projects/p-1/tickets/t-1/create_summary',
     '/org/o-1/projects/p-1/codebase_import_files', '/rails/active_storage/direct_uploads',
     '/users/edit'].each do |path|
      status, = answer(path, CONTENT_LENGTH: (limit + 1).to_s)

      expect(status).to eq(200), path
    end
  end

  it 'still refuses, in plain text, where public/413.html is missing' do
    allow(Lalabase::ErrorPages).to receive(:path).with('413').and_return(Rails.public_path.join('no-such-page.html'))

    status, headers, body = answer(tickets_path, CONTENT_LENGTH: (limit + 1).to_s)

    expect(status).to eq(413)
    expect(headers['content-type']).to eq('text/plain')
    expect(headers['content-length']).to eq(body.join.bytesize.to_s)
  end

  describe 'a body without a length' do
    it 'is refused at an upload door: its size is not known before it is read' do
      status, headers, = answer(tickets_path, HTTP_TRANSFER_ENCODING: 'chunked')

      expect(status).to eq(411)
      expect(headers['content-type']).to eq('text/plain')
      expect(reached).to be_empty
    end

    it 'is left alone elsewhere, and so is an upload with a length' do
      expect(answer('/users/edit', HTTP_TRANSFER_ENCODING: 'chunked').first).to eq(200)
      expect(answer(tickets_path, HTTP_TRANSFER_ENCODING: 'chunked', CONTENT_LENGTH: '10').first).to eq(200)
      expect(answer(tickets_path, method: 'GET').first).to eq(200)
    end
  end

  describe 'its doors' do
    let(:pattern) { described_class.door_pattern }
    let(:paths) do
      helpers = Rails.application.routes.url_helpers
      [helpers.organisation_project_tickets_path('o-1', 'p-1'),
       helpers.organisation_project_ticket_path('o-1', 'p-1', 't-1'),
       helpers.organisation_project_ticket_posts_path('o-1', 'p-1', 't-1'),
       helpers.organisation_project_ticket_post_path('o-1', 'p-1', 't-1', 'c-1'),
       helpers.organisation_project_documents_path('o-1', 'p-1'),
       helpers.organisation_project_document_path('o-1', 'p-1', 'd-1'),
       helpers.create_version_organisation_project_document_path('o-1', 'p-1', 'd-1')]
    end

    it 'are the paths of the actions that take files, as the router knows them' do
      paths.each { |path| expect(pattern).to match(path), path }
    end

    it 'are not their neighbours' do
      ['/org/o-1/projects/p-1/tickets/t-1/create_summary', '/org/o-1/projects/p-1/tickets/t-1/posts/c-1/edit',
       '/org/o-1/projects/p-1/documents/d-1/destroy_version', '/org/o-1/projects/p-1/tickets/t-1/subtasks',
       '/api/v1/projects/p-1/tickets'].each { |path| expect(pattern).not_to match(path), path }
    end

    it 'are read once, and again once they were forgotten (a reload in development)' do
      first = described_class.door_pattern
      expect(described_class.door_pattern).to equal(first)

      described_class.forget_doors!

      expect(described_class.door_pattern).to eq(first)
      expect(described_class.door_pattern).not_to equal(first)
    end

    # What a reload runs, without running it: the other blocks would attach their parts twice.
    it 'are forgotten by what a reload in development runs' do
      blocks = Rails.application.config.to_prepare_blocks
                    .select { |block| block.source_location.first.end_with?('config/initializers/upload_body_limit.rb') }
      expect(blocks.size).to eq(1)
      expect(described_class).to receive(:forget_doors!).once

      blocks.first.call
    end

    it 'raise when an action has no route, instead of leaving the limit silently' do
      routes = Rails.application.routes.routes.reject { |route| route.defaults[:action] == 'create_version' }

      expect { described_class.build_door_pattern(routes) }
        .to raise_error(ArgumentError, %r{organisations/documents#create_version})
    end
  end
end
