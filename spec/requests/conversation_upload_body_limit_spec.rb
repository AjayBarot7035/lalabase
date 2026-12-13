# frozen_string_literal: true

require 'rails_helper'

# What:  The two doors a message of a conversation is written through (a reply, and the
#        first message of a new conversation) refuse a body over
#        Lalabase::UploadLimits::MAX_REQUEST_BYTES before anything parses it, and a body
#        without a length; a body under the limit is answered as before.
# Type:  Request spec through the whole middleware stack, with a signed-in participant.
#        :ci_guard. The twin of spec/requests/upload_body_limit_spec.rb for the fourth
#        carrier of files.
# Why:   The files of a message travel in the body of the request. Rack writes every file
#        part of a body to a temporary file before a controller sees it, so the bound has
#        to stand in front of the parser. Under the limit both doors take the files of the
#        form with the message, and the control shows that each file arrives whole.
#
# A refused body is never read, so the examples claim its size (Content-Length) and carry a
# small one. Where the boundary lies: spec/lib/lalabase/upload_body_limit_spec.rb.
RSpec.describe 'Upload body limit of the conversation doors', :ci_guard, type: :request do
  include UploadFiles
  include ConversationFiles

  let(:limit) { Lalabase::UploadLimits::MAX_REQUEST_BYTES }
  let(:organisation) { create(:organisation) }
  let(:role) { create(:admin_role, organisation: organisation) }
  let(:ada) { create(:user) }
  let(:ben) { create(:user) }
  let(:conversation) do
    result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                            params: { title: 'Angebot', body: 'Der Anfang', recipient_ids: [ben.id] })
    result.success? ? result.resource : raise(result.errors.to_s)
  end
  let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' } }
  let(:page) { { 'Accept' => 'text/html' } }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause
    [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role) }
    conversation
    sign_in ada
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def upload
    fixture_file_upload('test_file.txt', 'text/plain')
  end

  # Counts every multipart body Rack parses; a refused one must not be among them.
  def watching_the_parser
    parsed = []
    allow(Rack::Multipart).to receive(:parse_multipart).and_wrap_original do |original, env, *rest|
      parsed << env['PATH_INFO']
      original.call(env, *rest)
    end
    yield parsed
  end

  # Each door with the request a form of it sends, and a file part beside its fields.
  def doors
    {
      'reply' => [organisation_conversation_posts_path(organisation, conversation),
                  { post: { body: 'Eine Antwort', files: [upload] } }],
      'first message' => [organisation_conversations_path(organisation),
                          { conversation: { title: 'Neu', body: 'Ein Anfang', recipient_ids: [ben.id], files: [upload] } }]
    }
  end

  it 'finds both doors in the routes, by the names the limit lists' do
    expect(Lalabase::UploadBodyLimit::DOORS).to include('organisations/conversation_posts' => %w[create],
                                                        'organisations/conversations' => %w[create])
    doors.each do |door, (path, _params)|
      expect(path).to match(Lalabase::UploadBodyLimit.door_pattern), door
    end
    expect(organisation_conversation_path(organisation, conversation)).not_to match(Lalabase::UploadBodyLimit.door_pattern)
  end

  it 'refuses a body one byte over the limit at both doors before parsing it, and writes nothing' do
    watching_the_parser do |parsed|
      doors.each do |door, (path, params)|
        before = conversation_rows
        allow(Actors::PostToConversation).to receive(:call).and_call_original
        allow(Actors::StartConversation).to receive(:call).and_call_original

        post path, params: params, headers: page.merge('CONTENT_LENGTH' => (limit + 1).to_s)

        expect(response).to have_http_status(:content_too_large), door
        expect(response.body).to eq(File.read(Lalabase::ErrorPages.path('413'))), door
        expect(conversation_rows).to eq(before), door
        expect(Actors::PostToConversation).not_to have_received(:call)
        expect(Actors::StartConversation).not_to have_received(:call)
      end

      expect(parsed).to be_empty
    end
  end

  it 'takes a body exactly at the limit for a body it may read' do
    doors.each do |door, (path, params)|
      post path, params: params, headers: page.merge('CONTENT_LENGTH' => limit.to_s)

      expect(response).not_to have_http_status(:content_too_large), door
    end
  end

  it 'refuses a body without a length at both doors' do
    watching_the_parser do |parsed|
      doors.each do |door, (path, params)|
        before = conversation_rows

        post path, params: params, headers: page.merge('CONTENT_LENGTH' => '', 'Transfer-Encoding' => 'chunked')

        expect(response).to have_http_status(:length_required), door
        expect(conversation_rows).to eq(before), door
      end

      expect(parsed).to be_empty
    end
  end

  it 'answers a Turbo form with a flash that stays and names both limits in German and English' do
    doors.each do |door, (path, params)|
      post path, params: params, headers: turbo.merge('CONTENT_LENGTH' => (limit + 1).to_s)

      expect(response).to have_http_status(:content_too_large), door
      expect(response.media_type).to eq('text/vnd.turbo-stream.html'), door
      stream = Nokogiri::HTML.fragment(response.body).at_css('turbo-stream')
      expect([stream['action'], stream['target']]).to eq(%w[prepend flash]), door
      flash = Nokogiri::HTML.fragment(stream.at_css('template').inner_html).at_css('[data-controller="neo-flash"]')
      expect(flash['data-neo-flash-auto-hide-value']).to eq('false'), door
      %i[de en].each do |locale|
        expect(flash.text).to include(I18n.t('services.file_uploads.refusals.body_too_large', locale: locale,
                                                                                              file_mb: 50, request_mb: 116))
      end
    end
  end

  it 'announces the refusal with its numbers and no more' do
    path = organisation_conversation_posts_path(organisation, conversation)

    events = upload_refusals do
      post path, params: { post: { body: 'Eine Antwort' } }, headers: page.merge('CONTENT_LENGTH' => (limit + 1).to_s)
    end

    expect(events).to eq([{ layer: :body, reason: :body_too_large, limit: limit, declared: (limit + 1).to_s,
                            method: 'POST', path: path }])
  end

  # The control. The file part is read by Rack and handed on by the door: each door writes
  # its message with the file, whole, and the text beside it.
  it 'lets a body under the limit through: each door writes its message with the file it carried' do
    sent = File.binread(file_fixture('test_file.txt'))
    watching_the_parser do |parsed|
      expect do
        doors.each do |door, (path, params)|
          post path, params: params, headers: turbo

          expect(response).not_to have_http_status(:content_too_large), door
          expect(response.status).to be < 400, door
        end
      end.to change(ConversationPost.where(kind: 'message'), :count).by(2).and change(Conversation, :count).by(1)

      expect(parsed.size).to eq(2)
    end
    reply = conversation.conversation_posts.where(kind: 'message').order(:position).last
    first = (Conversation.order(:created_at).to_a - [conversation]).sole.conversation_posts.find_by!(kind: 'message')
    { 'reply' => [reply, 'Eine Antwort'], 'first message' => [first, 'Ein Anfang'] }.each do |door, (message, text)|
      expect(message.user).to eq(ada), door
      expect(message.content.to_plain_text).to eq(text), door
      expect([message.files_count, message.withdrawn_files_count]).to eq([1, 0]), door
      row = message.conversation_post_files.sole
      expect([row.position, row.file.filename.to_s, row.file.download]).to eq([1, 'test_file.txt', sent]), door
    end
  end
end
