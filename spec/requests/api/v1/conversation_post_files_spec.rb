# frozen_string_literal: true

require 'rails_helper'
require 'socket'

# What:  the two reads of a file of a message over a token (API 1.29),
#        GET /api/v1/conversations/:conversation_id/posts/:post_id/files/:id and the same
#        with /preview (Api::V1::ConversationPostFilesController).
# Why:   a file of a conversation is correspondence. Pinned here:
#        * a token reads a file only while its owner reads the message, at every request:
#          the reach of the token, the organisation, the participation, the read rule and the
#          policy, also with an old validator, a HEAD or a byte range;
#        * everything else is the one 404 of the conversations as JSON, byte for byte, with
#          no name, no validator, no length of the file and no redirect;
#        * the bytes leave as on the web: whole with their length or broken off, a range, a
#          client that keeps a file asks again before every use, a script is a download;
#        * the preview is the web's picture and nothing else, never the original.
# How:   messages written by the actors of the web, requests with a bearer token. Each
#        refusal stands beside the answer the reader gets for the same file.
RSpec.describe 'The files of a conversation over a token', :ci_guard, type: :request do
  include ConversationFiles
  include_context 'with conversations over a token'

  let(:png) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }
  let(:wide) { Vips::Image.black(900, 600).write_to_buffer('.png') }
  let(:conversation) { start_conversation(north) }
  let(:post_with_files) { send_files(conversation, io_file('Zeile eins', 'notiz.txt'), io_file(png, 'bild.png', 'image/png')) }
  let(:note) { files_of(post_with_files).first }
  let(:picture) { files_of(post_with_files).second }
  let(:not_found_body) { { 'error' => 'not_found', 'code' => 'not_found' } }

  before { Prosopite.pause } # every example sends the same request several times

  after { Prosopite.resume }

  def send_files(conversation, *files, from: author, body: '')
    in_org(conversation.organisation) do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                      current_user: from, files: files)
                                .then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
    end
  end

  def files_of(post) = in_org(post.organisation) { ConversationPostFile.where(conversation_post_id: post.id).order(:position).to_a }

  def ids_of(file)
    post = in_org(file.organisation) { ConversationPost.find(file.conversation_post_id) }
    { conversation_id: post.conversation_id, post_id: post.id, id: file.id }
  end

  def original(file, **ids) = api_v1_conversation_post_file_path(**ids_of(file), **ids)
  def preview(file, **ids) = preview_api_v1_conversation_post_file_path(**ids_of(file), **ids)

  # status, body, and what an answer must not say about a file it does not hand out
  def answer(path, token: token_for, headers: {}, verb: :get)
    public_send(verb, path, headers: bearer(token).merge(headers))
    [response.status, response.body.b, response.headers.slice('ETag', 'Content-Disposition', 'Location').compact]
  end

  def refused = [404, not_found_body.to_json.b, {}]

  describe 'the routes' do
    it 'are two reads, and no token writes, takes back or lists a file elsewhere' do
      routes = Rails.application.routes.routes.select { |route| route.defaults[:controller] == 'api/v1/conversation_post_files' }
      expect(routes.map { |route| [route.verb, route.path.spec.to_s.delete_suffix('(.:format)'), route.defaults[:action]] })
        .to contain_exactly(
          ['GET', '/api/v1/conversations/:conversation_id/posts/:post_id/files/:id', 'show'],
          ['GET', '/api/v1/conversations/:conversation_id/posts/:post_id/files/:id/preview', 'preview']
        )
      writes = Rails.application.routes.routes.select { |route| route.path.spec.to_s.include?('/files') && route.path.spec.to_s.start_with?('/api') }
      expect(writes.map(&:verb).uniq).to eq(['GET'])
    end
  end

  describe 'who reads a file' do
    before { post_with_files }

    it 'is the token of a reader of the message: the sender, another participant, read only, a device' do
      [token_for(author), token_for, token_for(read_only: true), device_token].each do |token|
        status, body, told = answer(original(note), token: token)
        expect([status, body, told['Content-Disposition']]).to match([200, 'Zeile eins'.b, include('notiz.txt')])
        expect(answer(original(picture), token: token).first(2)).to eq([200, png.b])
        expect(answer(preview(picture), token: token).first).to eq(200)
      end
    end

    it 'answers a missing, unknown, revoked or expired token and a browser session alone with the 401 of the API' do
      revoked = token_for.tap(&:revoke!)
      expired = token_for.tap { |pat| pat.update_columns(expires_at: 1.day.ago) }
      [original(note), preview(picture)].each do |path|
        get path
        expect([response.status, response.parsed_body['code']]).to eq([401, 'unauthorized'])
        get path, headers: { 'Authorization' => 'Bearer lalabase_nonsense' }
        expect(response).to have_http_status(:unauthorized)
        [revoked, expired].each do |token|
          get path, headers: bearer(token)
          expect(response).to have_http_status(:unauthorized)
        end
        sign_in reader
        get path
        expect(response).to have_http_status(:unauthorized)
        sign_out reader
      end
    end

    it 'is nobody else: the same 404 for every one of them, for the file and its picture' do
      outsider = create(:user)
      make_token_owner_a_member(outsider, north)
      project = in_org(north) { create(:project, organisation: north) }
      cases = {
        'a member who takes no part' => token_for(outsider, organisations: [north]),
        'an account admin who takes no part' => token_for(third),
        'a token limited to projects' => token_for(project_scopes: { north => [project] }),
        'a token without the organisation' => token_for(organisations: [south, quiet])
      }
      cases.each do |name, token|
        expect([answer(original(note), token: token), answer(preview(picture), token: token)]).to eq([refused, refused]), name
      end

      mark = read_mark(conversation)
      deactivate!(north)
      expect([answer(original(note)), answer(preview(picture))]).to eq([refused, refused])
      Membership.where(organisation_id: north.id, user_id: reader.id).update_all(active: true)
      leave!(conversation)
      expect([answer(original(note)), answer(preview(picture))]).to eq([refused, refused])
      expect(ConversationParticipant.unscoped.where(conversation_id: conversation.id, user_id: reader.id)).to be_empty
      expect(in_org(north) { ConversationParticipant.where(conversation_id: conversation.id, user_id: author.id).pick(:last_read_position) })
        .to be_present
      expect(mark).to be_a(Integer)
    end

    it 'is not a member with every right on the project the conversation is labelled with' do
      project = in_org(north) { create(:project, organisation: north) }
      manager = create(:user)
      make_token_owner_a_member(manager, north)
      rights = %w[tickets notes chats documents members documentation meetings].to_h { |area| [:"#{area}_access", 'read_write'] }
      in_org(north) { create(:project_permission, user: manager, project: project, **rights) }
      labelled = files_of(send_files(start_conversation(north, project: project), io_file(png, 'bild.png', 'image/png'))).first
      token = token_for(manager, organisations: [north])

      expect([answer(original(labelled), token: token), answer(preview(labelled), token: token)]).to eq([refused, refused])
      expect(answer(original(labelled)).first).to eq(200)
    end

    it 'moves no read mark' do
      expect { answer(original(note)) && answer(preview(picture)) }.not_to(change { read_mark(conversation) })
    end
  end

  describe 'which file an address names' do
    before { post_with_files }

    it 'is the one of that message in that conversation, and every other combination is the 404' do
      other_post = send_files(conversation, io_file('Anderes', 'andere.txt'))
      elsewhere = start_conversation(north, title: 'Zweite')
      system_post = in_org(north) { ConversationPost.where(conversation_id: conversation.id, kind: 'system').first }
      foreign = send_files(start_conversation(south), io_file('Sued', 'sued.txt'))

      paths = [
        original(note, post_id: other_post.id), original(note, conversation_id: elsewhere.id),
        original(note, id: SecureRandom.uuid), original(note, id: 'kein-id'), original(note, post_id: 'kein-id'),
        original(note, conversation_id: 'kein-id'), original(files_of(foreign).first, conversation_id: conversation.id),
        preview(picture, post_id: other_post.id), preview(picture, id: SecureRandom.uuid)
      ]
      paths << original(note, post_id: system_post.id) if system_post
      paths.each { |path| expect(answer(path)).to eq(refused), path }
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end

    it 'is the 404 once the bytes are gone, and makes no picture of them' do
      ActiveStorage::Blob.service.delete(picture.file.blob.key)
      ActiveStorage::Blob.service.delete(note.file.blob.key)

      expect([answer(original(note)), answer(original(picture)), answer(preview(picture))]).to eq([refused] * 3)
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end

    it 'is the 404 where the policy says no after the lookup said yes' do
      allow_any_instance_of(ConversationPostFilePolicy).to receive(:show?).and_return(false)

      expect([answer(original(note)), answer(preview(picture))]).to eq([refused, refused])
    end
  end

  describe 'the original' do
    it 'is the bytes as sent, with their length, name and type, also an empty file; a script is a download' do
      svg = '<svg xmlns="http://www.w3.org/2000/svg"><script>alert(1)</script></svg>'
      html = '<html><body><script>alert(1)</script></body></html>'
      pdf = "%PDF-1.4\n%\xE2\xE3\xCF\xD3\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n".b
      files = files_of(send_files(conversation, io_file(png, 'bild.png', 'image/png'), io_file(pdf, 'plan.pdf', 'application/pdf'),
                                  io_file(html, 'seite.html', 'text/html'), io_file(svg, 'bild.svg', 'image/svg+xml'),
                                  io_file('', 'leer.txt', 'text/plain')))

      told = files.map do |file|
        get original(file), headers: bearer(token_for)
        [response.status, response.body.b == file.file.blob.download.b, response.headers['Content-Length'],
         response.headers['Content-Disposition'].split(';').first, response.headers['X-Content-Type-Options']]
      end
      expect(told).to eq([
                           [200, true, png.bytesize.to_s, 'inline', 'nosniff'],
                           [200, true, pdf.bytesize.to_s, 'inline', 'nosniff'],
                           [200, true, html.bytesize.to_s, 'attachment', 'nosniff'],
                           [200, true, svg.bytesize.to_s, 'attachment', 'nosniff'],
                           # nothing is written, so no length is promised; the server ends the answer empty
                           [200, true, nil, 'attachment', 'nosniff']
                         ])
    end

    it 'answers a HEAD without a body, and a HEAD of a reader who left with the 404' do
      post_with_files
      head original(note), headers: bearer(token_for)
      expect([response.status, response.body]).to eq([200, ''])

      leave!(conversation)
      head original(note), headers: bearer(token_for)
      expect([response.status, response.body, response.headers['ETag']]).to eq([404, '', nil])
    end
  end

  describe 'the preview' do
    def made_of(file) = ActiveStorage::VariantRecord.where(blob_id: file.file.blob.id)

    it 'is the small picture of the web, made once and kept, never the original' do
      file = files_of(send_files(conversation, io_file(wide, 'plan.png', 'image/png'))).first

      get preview(file), headers: bearer(token_for)
      picture_bytes = response.body.b
      expect([response.status, response.media_type, made_of(file).count]).to eq([200, 'image/png', 1])
      expect(Vips::Image.new_from_buffer(picture_bytes, '').then { |image| [image.width, image.height] }).to eq([400, 267])
      expect(picture_bytes).not_to eq(wide.b)

      get preview(file), headers: bearer(token_for)
      expect([response.body.b == picture_bytes, made_of(file).count]).to eq([true, 1])
    end

    it 'is the 404 for a file that has none, and for an image the instance does not decode, never a placeholder' do
      svg = '<svg xmlns="http://www.w3.org/2000/svg"/>'
      files = files_of(send_files(conversation, io_file('Zeile', 'notiz.txt'), io_file(svg, 'bild.svg', 'image/svg+xml'),
                                  io_file(png.byteslice(0, 20), 'kaputt.png', 'image/png'), io_file(png, 'gross.png', 'image/png')))
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)

      files.each { |file| expect(answer(preview(file))).to eq(refused), file.file.filename.to_s }
      expect(answer(original(files.last)).first(2)).to eq([200, png.b])
      expect(response.headers['Cache-Control']).to include('private')
    end
  end

  describe 'HTTP' do
    before { post_with_files }

    it 'keeps a file private and asks again before every use, for the file and its picture' do
      [original(note), preview(picture)].each do |path|
        get path, headers: bearer(token_for)
        etag = response.headers['ETag']
        expect(response.headers['Cache-Control']).to eq('max-age=0, private, must-revalidate')
        expect(etag).to start_with('"')

        get path, headers: bearer(token_for).merge('If-None-Match' => etag)
        expect([response.status, response.body]).to eq([304, ''])

        get path, headers: bearer(token_for).merge('If-None-Match' => '"anderes"')
        expect(response).to have_http_status(:ok)
      end
    end

    it 'hands out a byte range, the whole file for a part of another file, and a JSON 416' do
      get original(note), headers: bearer(token_for).merge('Range' => 'bytes=0-4')
      expect([response.status, response.body, response.headers['Content-Range']]).to eq([206, 'Zeile', 'bytes 0-4/10'])

      get original(note), headers: bearer(token_for).merge('Range' => 'bytes=0-4', 'If-Range' => '"anderes"')
      expect([response.status, response.body]).to eq([200, 'Zeile eins'])

      get original(note), headers: bearer(token_for).merge('Range' => 'bytes=50-60')
      expect([response.status, response.parsed_body]).to eq([416, { 'error' => 'range_not_satisfiable', 'code' => 'invalid_input' }])
      expect(response.headers.slice('ETag', 'Content-Disposition', 'Accept-Ranges')).to be_empty
      expect(response.headers['Cache-Control']).to eq('no-store')
    end

    it 'says nothing to a reader who left: an old validator, a HEAD and a range are the 404' do
      get original(note), headers: bearer(token_for)
      etag = response.headers['ETag']
      get preview(picture), headers: bearer(token_for)
      picture_etag = response.headers['ETag']
      leave!(conversation)

      expect(answer(original(note), headers: { 'If-None-Match' => etag })).to eq(refused)
      expect(answer(preview(picture), headers: { 'If-None-Match' => picture_etag })).to eq(refused)
      expect(answer(original(note), headers: { 'Range' => 'bytes=0-4' })).to eq(refused)
      expect(response.headers['Cache-Control']).to eq('no-store')
    end
  end

  # The action streams, so outside the tests it runs in a thread of its own. Rails runs it
  # inline in tests; these examples take the thread back, on committed rows.
  describe 'in a thread of its own, as outside the tests', :real_transactions do
    before do
      allow_any_instance_of(Api::V1::ConversationPostFilesController)
        .to receive(:new_controller_thread) { |controller, &action| controller.send(:original_new_controller_thread, &action) }
    end

    def fetch(path, token, version: '1.1')
      @server ||= Capybara::Server.new(Rails.application, host: '127.0.0.1').boot
      socket = TCPSocket.new(@server.host, @server.port)
      socket.write("GET #{path} HTTP/#{version}\r\nHost: www.example.com\r\nAuthorization: Bearer #{token.token}\r\nConnection: close\r\n\r\n")
      head, body = socket.read.b.split("\r\n\r\n".b, 2)
      [head.lines.first[/\d{3}/].to_i, head.lines.drop(1).to_h { |line| line.chomp.downcase.split(': ', 2) }, body]
    ensure
      socket&.close
    end

    it 'serves the bytes, the part, the picture and the JSON 404' do
      expect(answer(original(note)).first(2)).to eq([200, 'Zeile eins'.b])
      expect(answer(original(note), headers: { 'Range' => 'bytes=0-4' }).first(2)).to eq([206, 'Zeile'.b])
      expect(answer(preview(picture)).first).to eq(200)
      expect(answer(original(note, id: SecureRandom.uuid))).to eq(refused)
    end

    it 'hands over a file of several pieces whole, with its length and the headers every answer has' do
      pieces = ['a' * 70_000, 'b' * 70_000, 'c' * 10]
      file = files_of(send_files(conversation, io_file(pieces.join, 'lang.txt'))).first
      token = token_for
      allow(ActiveStorage::Blob.service).to receive(:download) do |_key, &block|
        pieces.each do |piece|
          block.call(piece)
          sleep 0.05
        end
      end

      %w[1.1 1.0].each do |version|
        status, headers, body = fetch(original(file), token, version: version)
        expect([status, body.bytesize, headers['content-length']]).to eq([200, 140_010, '140010']), "HTTP/#{version}"
        expect(headers).to include('x-content-type-options' => 'nosniff')
      end
    end

    it 'never ends an answer well whose file cannot be read to its end' do
      path = original(note)
      token = token_for
      expect(fetch(path, token)).to match([200, include('content-length' => '10'), 'Zeile eins'])

      broken = { 'an error' => ->(_key, &block) { block.call('Zeile') && raise(Errno::EIO) }, 'a short file' => ->(_key, &block) { block.call('Zeile') } }
      broken.values.product(%w[1.1 1.0]).each do |download, version|
        allow(ActiveStorage::Blob.service).to receive(:download, &download)
        _status, headers, body = fetch(path, token, version: version)
        expect([headers['content-length'], body.bytesize]).to eq(['10', 5])
      end
    end

    it 'answers a failure before the first byte with JSON and no file' do
      path = original(note)
      token = token_for
      allow(ActiveStorage::Blob.service).to receive(:download) { raise ActiveStorage::FileNotFoundError }

      status, headers, body = fetch(path, token)
      body = body.split("\r\n")[1] if headers['transfer-encoding'] == 'chunked'
      expect([status, body, headers['content-type']&.split(';')&.first]).to eq([404, not_found_body.to_json, 'application/json'])
      expect(headers.keys).not_to include('etag', 'content-disposition')
    end
  end
end
