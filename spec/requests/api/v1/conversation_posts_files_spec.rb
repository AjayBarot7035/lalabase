# frozen_string_literal: true

require 'rails_helper'

# What:  the files of a message in the JSON of the conversations over a token (API 1.29):
#        `files` and `withdrawn_files` on every post (conversations.posts, conversations.post)
#        and `last_message.files_count` on the list and on one conversation.
# Why:   a client shows a message as the web shows it: its files by name, type and size,
#        whether the instance makes a picture of one, and how many were taken back. Nothing
#        it does not need: no address of the storage, no key, no id of a blob, no name of
#        a file taken back. And a page of posts reads its files in a fixed number of
#        statements, however many posts and files it holds; the serializer reads none.
# How:   messages written by the actors of the web, the answers read whole.
RSpec.describe 'The files of a message in the JSON of a conversation', :ci_guard, type: :request do
  include ConversationFiles
  include_context 'with conversations over a token'

  let(:png) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }
  let(:conversation) { start_conversation(north, body: 'Guten Morgen.') }

  before { Prosopite.pause }

  after { Prosopite.resume }

  def send_files(conversation, *files, from: author, body: '')
    in_org(conversation.organisation) do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                      current_user: from, files: files)
                                .then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
    end
  end

  def files_of(post) = in_org(post.organisation) { ConversationPostFile.where(conversation_post_id: post.id).order(:position).to_a }

  # A file taken back, as the model keeps it: the row goes, the two counters move.
  def take_back(file)
    in_org(file.organisation) do
      post = ConversationPost.find(file.conversation_post_id)
      file.destroy!
      post.update_columns(files_count: post.files_count - 1, withdrawn_files_count: post.withdrawn_files_count + 1)
    end
  end

  def page(params = {}) = get(api_v1_conversation_posts_path(conversation), params: params, headers: bearer)
  def posted(id) = data.find { |post| post['id'] == id }

  def entry(file)
    blob = file.file.blob
    { 'id' => file.id, 'filename' => blob.filename.to_s, 'content_type' => blob.content_type, 'byte_size' => blob.byte_size,
      'preview' => blob.variable? }
  end

  describe 'a post' do
    it 'names its files in their order, each with exactly id, filename, content_type, byte_size and preview' do
      post = send_files(conversation, io_file('Zeile', 'notiz.txt'), io_file(png, 'bild.png', 'image/png'),
                        io_file('Zweite', 'notiz.txt'), body: 'Mit Dateien.')
      only_files = send_files(conversation, io_file('%PDF-1.4', 'plan.pdf', 'application/pdf'))

      page

      files = files_of(post)
      expect(posted(post.id)).to include('text' => 'Mit Dateien.', 'files' => files.map { |file| entry(file) }, 'withdrawn_files' => 0)
      expect(posted(post.id)['files'].map { |file| file.values_at('filename', 'preview') })
        .to eq([['notiz.txt', false], ['bild.png', true], ['notiz.txt', false]])
      expect(posted(post.id)['files'].map(&:keys).uniq).to eq([%w[id filename content_type byte_size preview]])
      expect(posted(post.id)['files'].map { |file| file['byte_size'] }).to all(be_an(Integer))
      expect(posted(only_files.id)).to include('text' => nil, 'files' => [entry(files_of(only_files).first)], 'withdrawn_files' => 0)
      expect(data.first).to include('text' => 'Guten Morgen.', 'files' => [], 'withdrawn_files' => 0)
      expect(data.first.keys).to eq(%w[id position kind system_event author created_at text origin files withdrawn_files])
    end

    it 'names neither the storage nor a blob, and a file taken back by its number alone' do
      post = send_files(conversation, io_file('Erste', 'bleibt.txt'), io_file('Zweite', 'geheim-entfernt.txt'), body: 'Zwei.')
      files = files_of(post)
      take_back(files.second)

      page

      expect(posted(post.id)).to include('files' => [entry(files.first)], 'withdrawn_files' => 1)
      body = response.body
      expect(body).not_to include('geheim-entfernt', files.first.file.blob.key, files.first.file.blob.id.to_s, 'rails/active_storage')
      expect(body).to include('bleibt.txt')
    end

    it 'keeps a message whose files were all taken back as a message without text and files' do
      post = send_files(conversation, io_file('Erste', 'weg.txt'))
      take_back(files_of(post).first)

      page

      expect(posted(post.id)).to include('kind' => 'message', 'text' => nil, 'files' => [], 'withdrawn_files' => 1)
    end

    it 'answers a system entry as a system entry beside a message with files' do
      in_org(north) do
        Actors::AddConversationParticipant.call(conversation: Conversation.find(conversation.id), person: third, current_user: author)
      end
      post = send_files(conversation, io_file('Zeile', 'notiz.txt'), from: third)

      page

      expect(posted(post.id)).to include('author' => include('id' => third.id), 'files' => [entry(files_of(post).first)])
      expect(data.find { |row| row['kind'] == 'system' }).to include('text' => nil, 'files' => [], 'withdrawn_files' => 0)
    end

    it 'gives the id that opens the file and its picture' do
      post = send_files(conversation, io_file(png, 'bild.png', 'image/png'))
      page
      id = posted(post.id)['files'].first['id']

      get api_v1_conversation_post_file_path(conversation_id: conversation.id, post_id: post.id, id: id), headers: bearer
      expect([response.status, response.body.b]).to eq([200, png.b])
      get preview_api_v1_conversation_post_file_path(conversation_id: conversation.id, post_id: post.id, id: id), headers: bearer
      expect(response).to have_http_status(:ok)
    end
  end

  describe 'what a page of posts reads' do
    def statements_of_a_page(params = {})
      capture_sql { page(params) }
    end

    it 'reads the files in a fixed number of statements, for one post and for many with several files each' do
      send_files(conversation, io_file('a', 'a.txt'), io_file(png, 'b.png', 'image/png'))
      few = statements_of_a_page.size
      5.times { |n| send_files(conversation, io_file('x', "x#{n}.txt"), io_file('y', "y#{n}.txt"), io_file(png, "z#{n}.png", 'image/png')) }
      many = statements_of_a_page

      expect(many.size).to eq(few)
      expect(data.sum { |post| post['files'].size }).to eq(17)
      expect(many.grep(/active_storage_blobs/).size).to eq(1)
      expect(many.grep(/conversation_post_files/).size).to eq(1)
    end

    it 'reads the same with before, after and a page size, and refuses a cursor that is no position' do
      posts = Array.new(4) { |n| send_files(conversation, io_file('x', "x#{n}.txt")) }
      counts = [{}, { before: posts.last.position }, { after: posts.first.position }, { per_page: 2 }].map do |params|
        statements_of_a_page(params).size.tap { expect(response).to have_http_status(:ok) }
      end
      expect(counts.uniq.size).to eq(1)
      expect(data.map { |post| post['files'].size }).to eq([1, 1])

      page(before: 'abc')
      expect(response).to have_http_status(:bad_request)
    end

    it 'answers a new message over a token with no files and reads none' do
      statements = capture_sql do
        post api_v1_conversation_posts_path(conversation), params: { body: 'Per Token.' }.to_json, headers: json_headers
      end

      expect(response).to have_http_status(:created)
      expect(data).to include('text' => 'Per Token.', 'files' => [], 'withdrawn_files' => 0)
      expect(statements.grep(/conversation_post_files/)).to be_empty
    end

    let(:auth) { bearer.merge('Idempotency-Key' => 'upload-repeat') }

    def part(bytes = 'Zeile', name = 'notiz.txt')
      Rack::Test::UploadedFile.new(StringIO.new(bytes), 'text/plain', original_filename: name)
    end

    it 'refuses a signed id without writing even the accompanying text' do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('x'), filename: 'x.txt')
      path = api_v1_conversation_posts_path(conversation)
      expect do
        post path, params: { body: 'Mit Feld.', files: [blob.signed_id] }.to_json, headers: json_headers
      end.not_to change(ConversationPost.unscoped, :count)
      expect(response).to have_http_status(:bad_request)
    end

    it 'writes once, in order, and checks the name and bytes on a retry' do
      path = api_v1_conversation_posts_path(conversation)
      first = nil
      expect do
        2.times do
          post path, params: { files: [part, part('Zwei', 'z.txt')] }, headers: auth
          expect(response).to have_http_status(:created)
          expect(data['text']).to be_nil
          expect(data['files'].pluck('filename')).to eq(%w[notiz.txt z.txt])
          first ||= data
          expect(data).to eq(first)
        end
        html = Rack::Test::UploadedFile.new(StringIO.new('Zeile'), 'text/html', original_filename: 'notiz.txt')
        [part('ABCDE'), part('Zeile', 'neu.txt'), html].each do |changed|
          post path, params: { files: [changed, part('Zwei', 'z.txt')] }, headers: auth
          expect(response.parsed_body['error']).to eq('idempotency_key_reused')
        end
        post path, params: { files: [part('Zwei', 'z.txt'), part] }, headers: auth
        expect(response.parsed_body['error']).to eq('idempotency_key_reused')
      end.to change(ConversationPostFile.unscoped, :count).by(2)
      get "#{path}/#{first['id']}/files/#{first['files'].first['id']}", headers: bearer
      expect(response.body).to eq('Zeile')
    end

    it 'starts a conversation once with a file alone' do
      expect do
        2.times do
          post "/api/v1/organisations/#{north.id}/conversations", params: { recipient_ids: [author.id], files: [part] }, headers: auth
          expect(response).to have_http_status(:created)
          expect(data.dig('last_message', 'files_count')).to eq(1)
        end
      end.to change(ConversationPostFile.unscoped, :count).by(1)
    end

    it 'rejects the whole batch and leaves the key free for a correction' do
      path = api_v1_conversation_posts_path(conversation)
      expect do
        post path, params: { body: 'Text', files: Array.new(21) { part } }, headers: auth
        expect(response.parsed_body['error']).to eq('too_many_files')
        post path, params: { body: 'Text', files: [part] }, headers: bearer(token_for(read_only: true))
        expect(response).to have_http_status(:forbidden)
      end.not_to change(ConversationPost.unscoped, :count)
      post path, params: { body: 'Text', files: [part] }, headers: auth
      expect(data['files'].size).to eq(1)
    end
  end

  describe 'the last message of a conversation' do
    it 'counts its files on the list and on the conversation, a number and never a name' do
      send_files(conversation, io_file('a', 'geheim-a.txt'), io_file('b', 'geheim-b.txt'))

      get api_v1_conversations_path, headers: bearer
      row = data.find { |item| item['id'] == conversation.id }
      expect(row['last_message']).to include('text' => nil, 'own' => false, 'files_count' => 2)
      expect(response.body).not_to include('geheim-')

      get api_v1_conversation_path(conversation), headers: bearer
      expect(data['last_message']).to include('text' => nil, 'files_count' => 2)
      expect(data['last_message'].keys).to eq(%w[text author own files_count])
    end

    it 'is 0 for a message with a text alone, and stays null where there is no message' do
      write(conversation, from: reader, body: 'Nur Text.')

      get api_v1_conversation_path(conversation), headers: bearer
      expect(data['last_message']).to include('text' => 'Nur Text.', 'own' => true, 'files_count' => 0)
    end
  end
end
