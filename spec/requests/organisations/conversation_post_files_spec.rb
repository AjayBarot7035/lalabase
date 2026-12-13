# frozen_string_literal: true

require 'rails_helper'
require 'socket'

# What:  the two addresses of a file of a message,
#        GET /org/:organisation_id/conversations/:conversation_id/posts/:post_id/files/:id and
#        the same with /preview (Organisations::ConversationPostFilesController).
# Why:   a conversation is correspondence, and so are its files. Pinned here:
#        * who gets the bytes is the read rule of the conversation, at every request: also
#          with an old address, an old validator or a byte range;
#        * everybody else gets the answer of a file that does not exist, byte for byte;
#        * a browser may keep a file and has to ask before it shows it again;
#        * what can run a script is downloaded, never shown;
#        * a missing or ended login leads to the login, also in the thread the action runs
#          in outside the tests.
# How:   messages written by the actors of the web, requests of signed-in people. Each
#        refusal stands beside the answer the reader gets for the same file.
RSpec.describe 'The files of a conversation', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers
  include ConversationFiles
  include_context 'with conversations over a token'

  let(:png) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }
  let(:conversation) { start_conversation(north) }
  let(:post_with_files) { send_files(conversation, io_file('Zeile eins', 'notiz.txt'), io_file(png, 'bild.png', 'image/png')) }
  let(:note) { files_of(post_with_files).first }
  let(:picture) { files_of(post_with_files).second }
  let(:not_found) { [404, '', nil] }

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

  # The ids of an address, each of which an example may replace.
  def ids_of(file)
    post = in_org(file.organisation) { ConversationPost.find(file.conversation_post_id) }
    { organisation_id: file.organisation_id, conversation_id: post.conversation_id, post_id: post.id, id: file.id }
  end

  def original(file, **ids) = organisation_conversation_post_file_path(**ids_of(file), **ids)
  def preview(file, **ids) = preview_organisation_conversation_post_file_path(**ids_of(file), **ids)

  def answer(path, **)
    get(path, **)
    [response.status, response.body, response.headers['Content-Disposition']]
  end

  # The headers of an answer without what differs from request to request.
  def told_headers
    response.headers.to_h.transform_keys(&:downcase)
            .except('x-request-id', 'x-runtime', 'set-cookie', 'content-security-policy-report-only', 'server-timing')
  end

  # With a page first, as in a browser: a picture writes no session (a login included).
  def enter(person)
    sign_in person
    get organisation_conversations_path(north)
  end

  def answers(file, **ids) = [answer(original(file, **ids)), answer(preview(file, **ids))]

  describe 'the routes' do
    let(:file_routes) do
      Rails.application.routes.routes.select { |route| route.defaults[:controller] == 'organisations/conversation_post_files' }
    end

    it 'are two addresses that read and one that takes a file back, and no other door to the files exists' do
      expect(file_routes.map { |route| [route.verb, route.path.spec.to_s.delete_suffix('(.:format)'), route.defaults[:action]] })
        .to contain_exactly(
          ['GET', '/org/:organisation_id/conversations/:conversation_id/posts/:post_id/files/:id', 'show'],
          ['GET', '/org/:organisation_id/conversations/:conversation_id/posts/:post_id/files/:id/preview', 'preview'],
          ['DELETE', '/org/:organisation_id/conversations/:conversation_id/posts/:post_id/files/:id', 'destroy']
        )
    end

    it 'leave the general file proxy without a word of them' do
      sign_in reader

      expect(answer(organisation_file_download_path(organisation_id: north.id, kind: 'conversation_post_file', id: note.id)))
        .to eq(not_found)
      expect(Organisations::FileDownloadsController::DOWNLOADABLES.keys)
        .to contain_exactly('document_version', 'post_document', 'ticket_document', 'documentation_asset')
    end
  end

  describe 'who reads a file' do
    before { post_with_files }

    it 'is everybody who reads the conversation: the sender, another participant, a guest' do
      guest = create(:user)
      in_org(north) do
        create(:membership, user: guest, organisation: north, role: Role.guest_for(north), active: true)
        create(:conversation_participant, conversation: conversation, user: guest)
      end

      [author, reader, guest].each do |person|
        sign_in person
        expect(answer(original(note))).to match([200, 'Zeile eins', include('notiz.txt')])
        expect(answer(original(picture)).first).to eq(200)
        expect(answer(preview(picture)).first).to eq(200)
      end
    end

    # One answer for everything that is not the reader's, in status, body and headers:
    # `third` is an account admin, `labelled` a member with every right on the project of
    # the label, the others once read it or never could.
    it 'is nobody else, and they get the answer of a file that does not exist' do
      project = in_org(north) { create(:project, organisation: north) }
      in_org(north) { conversation.update!(project: project) }
      labelled = create(:user)
      stranger = create(:user)
      in_org(north) do
        create(:membership, user: labelled, organisation: north, role: create(:role, organisation: north), active: true)
        create(:project_permission, user: labelled, project: project, documents_access: 'read_write')
      end
      in_org(south) { create(:membership, user: stranger, organisation: south, role: create(:role, organisation: south), active: true) }

      sign_in reader
      get original(note, id: SecureRandom.uuid)
      missing = [response.status, response.body, told_headers]
      expect(missing.first).to eq(404)

      { 'an account admin' => third, 'a right on the label' => labelled, 'another organisation' => stranger }.each do |who, person|
        sign_in person
        [original(note), original(picture), preview(picture)].each do |path|
          get path
          refused = [response.status, response.body, told_headers]
          expect(refused).to eq(missing), "#{who} at #{path}: #{refused}"
        end
      end
    end

    it 'is whoever the policy of a file lets read it, asked at both addresses' do
      sign_in reader
      allow_any_instance_of(ConversationPostFilePolicy).to receive(:show?).and_return(false)

      expect(answers(picture)).to eq([not_found, not_found])
    end

    it 'names no file and no validator in a refusal' do
      sign_in third
      get original(note)

      expect(response.headers.keys.map(&:downcase)).not_to include('etag', 'content-disposition', 'accept-ranges', 'last-modified')
      expect(response.headers['Cache-Control']).to eq('no-store')
    end

    it 'is nobody at an address put together from other ids' do
      second = start_conversation(north, title: 'Zweite')
      elsewhere = send_files(second, io_file('anderswo'))
      sibling = write(conversation, body: 'ohne Datei')
      system_entry = in_org(north) { create(:conversation_post, :system, conversation: conversation, user: author) }
      sign_in reader
      expect(answers(picture).map(&:first)).to eq([200, 200])

      { organisation_id: [south.id, SecureRandom.uuid], conversation_id: [second.id, SecureRandom.uuid, 'abc'],
        post_id: [sibling.id, elsewhere.id, system_entry.id, SecureRandom.uuid],
        id: [files_of(elsewhere).first.id, SecureRandom.uuid, 'abc'] }.each do |key, values|
        values.each { |value| expect(answers(picture, key => value)).to eq([not_found, not_found]), "#{key}=#{value}" }
      end
    end
  end

  describe 'a right that ended' do
    let(:etags) do
      [original(picture), preview(picture)].index_with { |path| get(path) && response.headers['ETag'] }
    end

    before do
      sign_in reader
      expect(etags.values).to all(be_present)
    end

    def expect_closed
      etags.each do |path, etag|
        [{}, { 'If-None-Match' => etag }, { 'Range' => 'bytes=0-3' }, { 'If-None-Match' => etag, 'Range' => 'bytes=0-3' }].each do |headers|
          expect(answer(path, headers: headers)).to eq(not_found), "#{path} with #{headers}"
        end
      end
    end

    it 'closes the old addresses once the participation ended, whatever the browser kept' do
      leave!(conversation)
      expect_closed
    end

    it 'closes them once the conversation was deleted' do
      in_org(north) do
        result = Actors::DestroyConversation.call(conversation: Conversation.find(conversation.id), current_user: author)
        expect(result).to be_success
      end
      expect_closed
    end

    it 'closes them for a deactivated member, with and without another organisation in the session' do
      deactivate!(north)
      expect_closed

      get organisation_conversations_path(south)
      expect(session[:current_organisation_id]).to eq(south.id)
      expect_closed
      expect(session[:current_organisation_id]).to eq(south.id)
    end

    it 'closes them for a deactivated member of no other organisation' do
      [north, south, quiet].each { |organisation| deactivate!(organisation) }
      expect_closed
    end
  end

  describe 'a file that is gone' do
    before { enter reader }

    it 'is not found without its attachment' do
      in_org(north) { ActiveStorage::Attachment.where(record: picture).delete_all }

      expect(answers(picture)).to eq([not_found, not_found])
    end

    it 'is not found without its bytes, also where the browser holds them and the preview was made' do
      get original(picture)
      etag = response.headers['ETag']
      get preview(picture)
      preview_etag = response.headers['ETag']
      ActiveStorage::Blob.service.delete(picture.file.blob.key)

      expect(answers(picture)).to eq([not_found, not_found])
      expect(answer(original(picture), headers: { 'If-None-Match' => etag })).to eq(not_found)
      expect(answer(preview(picture), headers: { 'If-None-Match' => preview_etag })).to eq(not_found)
      expect(answer(original(picture), headers: { 'Range' => 'bytes=0-3' })).to eq(not_found)
    end

    it 'is not found without the bytes of its preview alone, also where the browser holds them' do
      get preview(picture)
      etag = response.headers['ETag']
      made = ActiveStorage::VariantRecord.find_by!(blob_id: picture.file.blob.id)
      ActiveStorage::Blob.service.delete(made.image.blob.key)

      expect(answer(preview(picture))).to eq(not_found)
      expect(answer(preview(picture), headers: { 'If-None-Match' => etag })).to eq(not_found)
      expect(answer(original(picture)).first).to eq(200)

      ActiveStorage::Attachment.where(record: made).delete_all
      expect(answer(preview(picture), headers: { 'If-None-Match' => etag })).to eq(not_found)
    end

    it 'is not found when the bytes go between the question and the read' do
      path = original(note)
      allow(ActiveStorage::Blob.service).to receive(:exist?).and_return(true)
      ActiveStorage::Blob.service.delete(note.file.blob.key)

      get path
      expect([response.status, response.headers['ETag'], response.headers['Content-Disposition']]).to eq([404, nil, nil])
      get path, headers: { 'Range' => 'bytes=0-3' }
      expect([response.status, response.headers['ETag'], response.headers['Content-Disposition']]).to eq([404, nil, nil])
    end
  end

  describe 'the original' do
    before { sign_in reader }

    it 'is the bytes as they were sent, with the name, the type and no address of the storage' do
      get original(picture)

      expect(response.body.b).to eq(png.b)
      expect(response.media_type).to eq('image/png')
      expect(response.headers['Content-Disposition']).to start_with('inline').and include('bild.png')
      expect(response.headers['Accept-Ranges']).to eq('bytes')
      expect(response.headers['X-Content-Type-Options']).to eq('nosniff')
      expect(response.headers).not_to have_key('Location')
    end

    it 'answers a byte range with those bytes, and one beyond the end with 416 nobody keeps' do
      get original(note), headers: { 'Range' => 'bytes=6-9' }
      expect([response.status, response.body, response.headers['Content-Range']]).to eq([206, 'eins', 'bytes 6-9/10'])
      expect(response.headers['ETag']).to be_present

      get original(note), headers: { 'Range' => 'bytes=50-60' }
      expect([response.status, response.body]).to eq([416, ''])
      expect(response.headers['Cache-Control']).to eq('no-store')
      expect(response.headers.keys.map(&:downcase)).not_to include('etag', 'content-disposition')
    end

    it 'answers a range only for the file the browser holds a part of' do
      get original(note)
      etag = response.headers['ETag']

      get original(note), headers: { 'Range' => 'bytes=6-9', 'If-Range' => etag }
      expect([response.status, response.body]).to eq([206, 'eins'])
      get original(note), headers: { 'Range' => 'bytes=6-9', 'If-Range' => '"older"' }
      expect([response.status, response.body, response.headers['Content-Range']]).to eq([200, 'Zeile eins', nil])
    end

    it 'downloads what can run a script, whole and in parts, and shows a PDF' do
      svg = Rails.root.join('spec/fixtures/files/avatar_bomb.svg').binread
      post = send_files(conversation, io_file('<script>alert(1)</script>', 'seite.html', 'text/html'),
                        io_file(svg, 'bild.svg', 'image/svg+xml'),
                        io_file(Rails.root.join('spec/fixtures/files/test_document.pdf').binread, 'blatt.pdf', 'application/pdf'))
      html, drawing, pdf = files_of(post)

      [html, drawing].product([{}, { 'Range' => 'bytes=0-3' }]).each do |file, headers|
        get original(file), headers: headers
        expect(response.headers['Content-Disposition']).to start_with('attachment'), file.file.filename.to_s
        expect(response.media_type).to eq('application/octet-stream')
      end
      get original(pdf)
      expect([response.media_type, response.headers['Content-Disposition']]).to match(['application/pdf', start_with('inline')])
    end

    it 'answers HEAD with the headers of the GET and no body' do
      [original(picture), preview(picture)].each do |path|
        get path
        read = [response.status, *response.headers.to_h.values_at('ETag', 'Content-Type', 'Content-Disposition', 'Cache-Control')]
        head path
        expect([response.status, *response.headers.to_h.values_at('ETag', 'Content-Type', 'Content-Disposition', 'Cache-Control')])
          .to eq(read)
        expect(response.body).to be_empty
      end
    end
  end

  describe 'what a browser keeps' do
    before { sign_in reader }

    it 'is asked about every time: private, revalidated, a validator of its own for each address' do
      etags = [original(picture), preview(picture), original(note)].map do |path|
        get path
        expect(response.headers['Cache-Control'].split(', ')).to contain_exactly('max-age=0', 'private', 'must-revalidate')
        response.headers['ETag']
      end

      expect(etags).to all(match(/\A"\h+"\z/))
      expect(etags.uniq.size).to eq(3)
    end

    it 'is confirmed with a 304 and no bytes while the file is the same' do
      [original(picture), preview(picture)].each do |path|
        get path
        etag = response.headers['ETag']

        reads = []
        ActiveSupport::Notifications.subscribed(->(*args) { reads << args.first }, /service_(streaming_)?download/) do
          expect(answer(path, headers: { 'If-None-Match' => etag })).to eq([304, '', nil])
        end
        expect(reads).to be_empty
        expect(response.headers['ETag']).to eq(etag)
      end
    end

    it 'is never confirmed at the preview of a file that has none' do
      get original(note)

      expect(answer(preview(note), headers: { 'If-None-Match' => response.headers['ETag'] })).to eq(not_found)
      expect(answer(preview(note), headers: { 'If-None-Match' => '*' })).to eq(not_found)
    end
  end

  describe 'the session' do
    it 'leads to the login without one, and sends nothing' do
      [original(note), preview(picture)].each do |path|
        get path
        expect(response).to redirect_to(new_user_session_path)
        expect(response.body).not_to include('Zeile eins')
      end
    end

    it 'stays in the organisation of the page, whichever organisation the file is in' do
      file = files_of(send_files(start_conversation(south), io_file(png, 'bild.png', 'image/png'))).first
      sign_in reader
      get organisation_conversations_path(north)

      [{ 'Accept' => 'text/html,application/xhtml+xml' }, { 'Accept' => 'image/avif,image/webp,*/*' }].each do |headers|
        [original(file), preview(file)].each do |path|
          get path, headers: headers
          expect(response).to have_http_status(:ok)
          expect(session[:current_organisation_id]).to eq(north.id)
        end
      end
    end

    it 'books no message as read' do
      post_with_files
      sign_in reader

      expect do
        [original(note), original(picture), preview(picture)].each do |path|
          get path
          head path
        end
      end.not_to(change { read_mark(conversation) })
      expect(in_org(north) { Notification.inbox_unread(reader, north).where(notifiable_type: 'Conversation').count }).to eq(1)
    end

    # A page that says something once, and the pictures beside it: whichever answer comes
    # first, the line is the page's.
    it 'keeps the line the next page shows once' do
      post_with_files
      gone = start_conversation(north, title: 'Zweite')
      sign_in author
      delete organisation_conversation_path(north, gone)

      get original(picture)
      etag = response.headers['ETag']
      get original(picture), headers: { 'If-None-Match' => etag }
      get preview(picture)
      get organisation_conversations_path(north)

      expect(response.body).to include('Unterhaltung gelöscht.')
    end

    # The session is the cookie, and making a picture takes a moment: an answer that arrives
    # late would put back the session it was asked with.
    it 'is not written back by a picture' do
      post_with_files
      sign_in reader
      get organisation_conversations_path(north)

      get preview(picture)
      expect([response.status, response.headers['Set-Cookie']]).to eq([200, nil])
      get preview(picture), headers: { 'If-None-Match' => response.headers['ETag'] }
      expect([response.status, response.headers['Set-Cookie']]).to eq([304, nil])
    end

    # A preview is a request of the page: pictures that arrive in a page nobody looks at
    # would keep its session open for good. The file itself is opened by a person.
    it 'is kept alive by a file that is opened, never by a picture the page loads' do
      post_with_files
      sign_in reader
      get organisation_conversations_path(north)
      start = Time.current

      travel_to(start + (reader.timeout_in * 0.7)) { get preview(picture) }
      expect(response).to have_http_status(:ok)
      travel_to(start + (reader.timeout_in * 1.1)) { get original(note) }
      expect(response).to redirect_to(new_user_session_path)

      sign_in reader
      get organisation_conversations_path(north)
      start = Time.current
      travel_to(start + (reader.timeout_in * 0.7)) { get original(note) }
      travel_to(start + (reader.timeout_in * 1.1)) { get original(note) }
      expect(response).to have_http_status(:ok)
    end

    it 'says nothing about the presence of a person when a page loads a picture' do
      post_with_files
      enter reader
      reader.update_columns(last_seen_at: 2.days.ago)

      expect { get preview(picture) }.not_to(change { reader.reload.last_seen_at })
      expect { get original(note) }.to(change { reader.reload.last_seen_at })
    end
  end

  # The controller streams, so outside the tests its action runs in a thread of its own,
  # where a thrown :warden arrives nowhere (FileStreaming). Rails runs it inline in tests;
  # these examples take the thread back, on committed rows, which that thread can see.
  describe 'in a thread of its own, as outside the tests', :real_transactions do
    before do
      allow_any_instance_of(Organisations::ConversationPostFilesController)
        .to receive(:new_controller_thread) { |controller, &action| controller.send(:original_new_controller_thread, &action) }
    end

    it 'serves the bytes, the part and the 404' do
      sign_in reader

      expect(answer(original(note)).first(2)).to eq([200, 'Zeile eins'])
      expect(answer(original(note), headers: { 'Range' => 'bytes=0-4' }).first(2)).to eq([206, 'Zeile'])
      expect(answer(preview(picture)).first).to eq(200)
      expect(answer(original(note, id: SecureRandom.uuid))).to eq(not_found)
    end

    # Through the web server, in both versions of the protocol: a proxy in front may speak the
    # older one. The specs above ask like HTTP/1.0 and never see what a browser is sent.
    def fetch(path, version: '1.1')
      @server ||= Capybara::Server.new(Rails.application, host: '127.0.0.1').boot
      @session_cookie ||= Array(response.headers['Set-Cookie']).flat_map(&:lines).map { |line| line.split(';').first }.join('; ')
      socket = TCPSocket.new(@server.host, @server.port)
      socket.write("GET #{path} HTTP/#{version}\r\nHost: www.example.com\r\nCookie: #{@session_cookie}\r\nConnection: close\r\n\r\n")
      head, body = socket.read.b.split("\r\n\r\n".b, 2)
      [head.lines.first[/\d{3}/].to_i, head.lines.drop(1).to_h { |line| line.chomp.downcase.split(': ', 2) }, body]
    ensure
      socket&.close
    end

    it 'hands over a file of several pieces whole, with its length and the headers every answer has' do
      pieces = ['a' * 70_000, 'b' * 70_000, 'c' * 10]
      file = files_of(send_files(conversation, io_file(pieces.join, 'lang.txt'))).first
      path = original(file)
      enter reader
      allow(ActiveStorage::Blob.service).to receive(:download) do |_key, &block|
        pieces.each do |piece|
          block.call(piece)
          sleep 0.05
        end
      end

      %w[1.1 1.0].each do |version|
        status, headers, body = fetch(path, version: version)
        expect([status, body.bytesize, headers['content-length']]).to eq([200, 140_010, '140010']), "HTTP/#{version}"
        expect(headers).to include('x-content-type-options' => 'nosniff', 'x-frame-options' => 'sameorigin')
      end
    end

    # What a browser is told about the length of an answer is its word. An answer that ended
    # well would be kept, and its validator confirmed from then on.
    it 'never ends an answer well whose file cannot be read to its end' do
      path = original(note)
      enter reader
      expect(fetch(path)).to match([200, include('content-length' => '10'), 'Zeile eins'])

      broken = { 'an error' => ->(_key, &block) { block.call('Zeile') && raise(Errno::EIO) }, 'a short file' => ->(_key, &block) { block.call('Zeile') } }
      broken.values.product(%w[1.1 1.0]).each do |download, version|
        allow(ActiveStorage::Blob.service).to receive(:download, &download)
        _status, headers, body = fetch(path, version: version)
        expect([headers['content-length'], body.bytesize]).to eq(['10', 5])
      end
    end

    # A browser that keeps the connection waits for the bytes the length promised. The
    # connection is ended instead, so the wait ends at once.
    it 'ends a kept connection whose answer stopped short' do
      path = original(note)
      enter reader
      fetch(path)
      allow(ActiveStorage::Blob.service).to receive(:download) { |_key, &block| block.call('Zeile') }
      socket = TCPSocket.new(@server.host, @server.port)
      socket.write("GET #{path} HTTP/1.1\r\nHost: www.example.com\r\nCookie: #{@session_cookie}\r\nConnection: keep-alive\r\n\r\n")
      received = +''.b
      received << socket.readpartial(100_000) while socket.wait_readable(10)
    rescue EOFError
      expect(received).to end_with("\r\n\r\nZeile")
    else
      raise "the connection still waits after #{received.bytesize} bytes"
    ensure
      socket&.close
    end

    it 'leads a request without a login, a session that timed out and one signed out elsewhere to the login' do
      [original(note), preview(picture)].each do |path|
        get path
        expect(response).to redirect_to(new_user_session_path)

        sign_in reader
        get organisation_conversations_path(north)
        travel_to(30.days.from_now) { get path }
        expect(response).to redirect_to(new_user_session_path)

        sign_in reader
        get organisation_conversations_path(north)
        reader.increment!(:session_version)
        get path
        expect(response).to redirect_to(new_user_session_path)
      end
    end
  end
end
