# frozen_string_literal: true

require 'rails_helper'

# What: a message of a conversation written with files, as a reply
#   (Actors::PostToConversation) and as the first message of a new conversation
#   (Actors::StartConversation). The entries are checked before anything is looked up,
#   the bytes are on the storage before the first lock, the message is created with its
#   file rows in one step, and a write that does not commit leaves nothing: no message,
#   no file row, no attachment, no blob and no bytes.
# Why: Active Storage copies a file after the commit of its record. A storage that takes
#   nothing then would answer a written message as "not sent"; and a conversation row
#   held while bytes travel would make every other write of it wait for a slow upload.
# How the examples are built: the real disk storage of the test environment. It is one
#   directory for every process of a run, so "no bytes are left" is asked of the keys an
#   example uploaded, never of a count of the files there. Every refusal stands beside
#   the same write getting through.
RSpec.describe 'Files at a message of a conversation', :ci_guard, type: :service do
  include UploadFiles
  include ConversationFiles

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member_of(organisation, admin: true) }
  let(:reader) { member_of(organisation) }
  let(:outsider) { member_of(organisation) }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord GmbH') }
  let(:png) { Rails.root.join('spec/fixtures/files/test_avatar.png').binread }
  let(:lock_of_a_conversation) { /FROM "conversations".*FOR NO KEY UPDATE/m }
  let(:any_lock) { /FOR (NO KEY )?UPDATE|FOR SHARE|pg_advisory/ }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    outsider
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def member_of(org, admin: false)
    user = create(:user)
    role = admin ? create(:admin_role, organisation: org) : create(:role, organisation: org)
    create(:membership, user: user, organisation: org, role: role)
    User.find(user.id)
  end

  def reply(files:, as: author, body: 'Hier ist der Plan.', record: nil)
    Actors::PostToConversation.call(conversation: record || Conversation.find(conversation.id),
                                    params: { body: body }, current_user: as, files: files)
  end

  def start(files:, as: author, body: 'Hier ist der Plan.', recipient_ids: [reader.id], **params)
    Actors::StartConversation.call(organisation: organisation, current_user: as, files: files,
                                   params: { title: 'Neu', body: body, recipient_ids: recipient_ids, **params })
  end

  def names_of(post)
    ConversationPost.with_files.find(post.id).conversation_post_files.map { |file| file.file.filename.to_s }
  end

  # The steps of a write in the order they happened: every upload to the storage, and
  # every statement that takes a lock.
  def steps(&)
    seen = []
    upload = ->(*) { seen << :upload }
    statement = lambda do |*args|
      sql = args.last[:sql]
      seen << :conversation_lock if sql.match?(lock_of_a_conversation)
      seen << :lock if sql.match?(any_lock)
    end
    ActiveSupport::Notifications.subscribed(upload, 'service_upload.active_storage') do
      ActiveSupport::Notifications.subscribed(statement, 'sql.active_record', &)
    end
    seen
  end

  # Runs the write and holds what it must leave when it does not commit: the rows as
  # they were, and none of the bytes it uploaded. => [result, the keys it uploaded]
  def leaving_nothing
    before = conversation_rows
    notifications = Notification.count
    result = nil
    keys = uploaded_keys { result = yield }

    expect(conversation_rows).to eq(before)
    expect(Notification.count).to eq(notifications)
    expect(keys.select { |key| on_storage?(key) }).to be_empty
    [result, keys]
  end

  # A step behind the message that refuses the first write and lets the next through.
  def refusing_the_first_write
    calls = 0
    allow(Notifications::ConversationNotifier).to receive(:call).and_wrap_original do |original, **arguments, &block|
      raise Actors::ActorError.new('nein', code: :later) if (calls += 1) == 1

      original.call(**arguments, &block)
    end
  end

  shared_examples 'a writer that checks its files first' do
    # write.call(files) runs the writer.
    it 'refuses whatever is no uploaded file and no entry, before anything is looked up or stored' do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('fremd'), filename: 'fremd.txt')
      upload = text_upload(3, 'echt.txt')
      refused = [
        [blob.signed_id], [blob], [nil], [''], [upload, blob.signed_id], [io_file, 42],
        [io_file.merge(blob: blob)], [{ io: 'kein io', filename: 'a.txt' }], [{ io: StringIO.new('x') }],
        [ActionController::Parameters.new(io: StringIO.new('x'), filename: 'a.txt')],
        nil, upload, io_file, blob.signed_id, 'datei.txt', { '0' => upload }
      ]

      refused.each do |files|
        statements = []
        listener = ->(*args) { statements << args.last[:sql] unless args.last[:sql].match?(/SAVEPOINT|\ABEGIN|\AROLLBACK/) }
        result, keys = leaving_nothing do
          ActiveSupport::Notifications.subscribed(listener, 'sql.active_record') { write.call(files) }
        end

        expect(result).not_to be_success, files.inspect
        expect(result.code).to eq(:invalid_file), files.inspect
        expect(keys).to be_empty, files.inspect
        expect(statements).to be_empty, files.inspect
      end
    end

    it 'says so in German and in English' do
      sentences = %i[de en].map { |locale| I18n.with_locale(locale) { write.call(['datei.txt']).errors } }

      expect(sentences).to eq([['Eine Datei wurde in einer Form übergeben, die hier nicht angenommen wird.'],
                               ['A file was handed over in a form that is not accepted here.']])
    end

    it 'takes 20 files and refuses 21, all of them, before a byte is stored' do
      result, keys = leaving_nothing { write.call(Array.new(21) { |n| io_file("Datei #{n}", "datei-#{n}.txt") }) }

      expect(result.code).to eq(:too_many_files)
      expect(keys).to be_empty

      result = write.call(Array.new(20) { |n| io_file("Datei #{n}", "datei-#{n}.txt") })

      expect(result).to be_success
      expect(written_post(result).files_count).to eq(20)
    end

    it 'refuses a file over the limit, with the others, before a byte is stored' do
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)

      result, keys = leaving_nothing { write.call([io_file('klein'), io_file('x' * 11, 'gross.txt')]) }

      expect(result.code).to eq(:file_too_large)
      expect(result.errors.to_sentence).to include('gross.txt')
      expect(keys).to be_empty
      expect(write.call([io_file('x' * 10, 'passt.txt')])).to be_success
    end

    # The size an io names is not the size it holds: the bytes are read once, bounded,
    # and weighed again before one of them reaches the storage.
    it 'weighs an entry by the bytes it holds, not by the size it names' do
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)
      liar = StringIO.new('x' * 500)
      liar.define_singleton_method(:size) { 3 }

      result, keys = leaving_nothing do
        write.call([io_file('klein'), { io: liar, filename: 'luege.bin', content_type: 'application/octet-stream' }])
      end

      expect(result.code).to eq(:file_too_large)
      expect(keys).to be_empty
      expect(liar.pos).to eq(11)
    end

    # Under the check of the request: the rule of the model, for a writer that got past it.
    it 'is held by the rule of the model where the check of the request was passed, and leaves nothing' do
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)
      allow(FileUploads::Batch).to receive(:call) { |files:, **| files }

      result, keys = leaving_nothing { write.call([io_file('klein'), io_file('x' * 11, 'gross.txt')]) }

      expect(result.code).to eq(:validation_failed)
      expect(keys.size).to eq(2)
    end

    it 'refuses the whole message when the storage takes no bytes, and tells nobody' do
      allow(Notifications::AnnounceRows).to receive(:call)
      allow(Notifications::PushAnnounce).to receive(:call)
      reported = []
      allow(Rails.error).to receive(:report) { |error, **| reported << error.class }
      uploads = 0
      allow(ActiveStorage::Blob.service).to receive(:upload).and_wrap_original do |original, *args, **options|
        raise Errno::ENOSPC, 'disk full' if (uploads += 1) == 2

        original.call(*args, **options)
      end

      result, keys = leaving_nothing do
        write.call([io_file('eins', 'eins.txt'), io_file('zwei', 'zwei.txt'), io_file('drei', 'drei.txt')])
      end

      expect(result).not_to be_success
      expect(result.code).to eq(:files_not_stored)
      expect(I18n.with_locale(:de) { I18n.t('services.actors.conversations.files_not_stored') })
        .to eq('Die Dateien konnten nicht gespeichert werden. Die Nachricht wurde nicht gesendet.')
      expect(result.errors).to eq([I18n.t('services.actors.conversations.files_not_stored')])
      expect(keys.size).to eq(1)
      expect(uploads).to eq(2)
      expect(reported).to eq([Errno::ENOSPC])
      expect(Conversations::LiveSignal).not_to have_received(:call)
      expect(Notifications::AnnounceRows).not_to have_received(:call)
      expect(Notifications::PushAnnounce).not_to have_received(:call)
    end

    it 'leaves a bug in the copy to the writer as an unexpected error, and no bytes' do
      uploads = 0
      allow(ActiveStorage::Blob.service).to receive(:upload).and_wrap_original do |original, *args, **options|
        raise NoMethodError, 'a bug' if (uploads += 1) == 2

        original.call(*args, **options)
      end

      leaving_nothing do
        expect { write.call([io_file('eins'), io_file('zwei')]) }.to raise_error(NoMethodError, 'a bug')
      end
    end

    it 'stores a file once, with the type read from its bytes, and analyses it before the commit' do
      result = nil
      keys = uploaded_keys do
        result = write.call([{ io: StringIO.new(png), filename: 'bild.txt', content_type: 'text/plain' },
                             { io: StringIO.new('<html><body>Hallo</body></html>'), filename: 'seite.png',
                               content_type: 'image/png' }])
      end

      expect(result).to be_success
      files = ConversationPost.with_files.find(written_post(result).id).conversation_post_files
      picture, page = files.map { |file| file.file.blob }
      expect(keys).to eq([picture.key, page.key])
      expect(keys).to all(satisfy { |key| on_storage?(key) })
      expect(picture.content_type).to eq('image/png')
      expect(page.content_type).to eq('text/html')
      expect(picture.metadata).to include('identified' => true, 'analyzed' => true)
      expect(picture.metadata.slice('width', 'height').values).to all(be_positive)
      expect(page.metadata).to include('analyzed' => true)
      expect(picture.download).to eq(png)
    end

    it 'counts a file that cannot be analysed as analysed, and still writes the message' do
      allow_any_instance_of(ActiveStorage::Blob).to receive(:extract_metadata_via_analyzer).and_raise('no decoder')
      reported = []
      allow(Rails.error).to receive(:report) { |error, **| reported << error.message }

      result = write.call([{ io: StringIO.new(png), filename: 'bild.png', content_type: 'image/png' }])

      expect(result).to be_success
      blob = ConversationPost.with_files.find(written_post(result).id).conversation_post_files.first.file.blob
      expect(blob.metadata).to include('analyzed' => true)
      expect(blob.metadata).not_to include('width')
      expect(reported).to eq(['no decoder'])
    end

    it 'leaves an error of the database in the analysis to the writer: nothing counts as analysed' do
      allow_any_instance_of(ActiveStorage::Blob).to receive(:extract_metadata_via_analyzer)
        .and_raise(ActiveRecord::StatementInvalid, 'no connection')
      reported = []
      allow(Rails.error).to receive(:report) { |error, **| reported << error.message }

      _, keys = leaving_nothing do
        expect { write.call([{ io: StringIO.new(png), filename: 'bild.png', content_type: 'image/png' }]) }
          .to raise_error(ActiveRecord::StatementInvalid)
      end

      expect(keys.size).to eq(1)
      expect(reported).to be_empty
    end

    # Active Storage enqueues its jobs in a hook after the commit of the attachment. A
    # queue that takes nothing there would raise out of the commit of a written message.
    # (The unread signal of an inbox row enqueues in a hook of its own, with files or
    # without; it is not what this example asks about.)
    describe 'beside a queue that takes no job' do
      let(:picture) { { io: StringIO.new(png), filename: 'bild.png', content_type: 'image/png' } }

      before do
        @previous_adapter = ActiveJob::Base.queue_adapter
        ActiveJob::Base.queue_adapter = ConversationFiles::RefusingQueueAdapter.new
        allow(Notifications::UnreadSignals).to receive(:refresh_later)
        allow(Rails.error).to receive(:report)
      end

      after { ActiveJob::Base.queue_adapter = @previous_adapter }

      it 'answers with success after the commit: the message stands, with its files' do
        result = write.call([picture, io_file('Zeile', 'notiz.txt')])

        expect(result).to be_success
        expect(names_of(written_post(result))).to eq(%w[bild.png notiz.txt])
      end

      # The control: a picture that reaches the commit without its analysis makes Active
      # Storage enqueue there, and the same queue fails the write that is already stored.
      it 'would fail a written message for a picture that was not analysed before the commit' do
        allow_any_instance_of(Conversations::MessageFiles).to receive(:analyse)

        expect { write.call([picture]) }.to raise_error(ActiveRecord::ConnectionNotEstablished, 'queue database away')
      end
    end

    it 'gives Active Storage no job to enqueue for a file it wrote' do
      previous = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test

      result = write.call([{ io: StringIO.new(png), filename: 'bild.png', content_type: 'image/png' },
                           io_file('Zeile', 'notiz.txt')])

      expect(result).to be_success
      jobs = ActiveJob::Base.queue_adapter.enqueued_jobs.map { |job| job['job_class'] || job[:job].to_s }
      expect(jobs.grep(/ActiveStorage/)).to be_empty
    ensure
      ActiveJob::Base.queue_adapter = previous
    end
  end

  describe 'a reply' do
    # Loaded before an example counts statements: the writer itself looks nothing up.
    let(:loaded) { Conversation.find(conversation.id) }
    let(:write) { ->(files) { reply(files: files, record: loaded) } }

    before { loaded }

    def written_post(result) = result.resource

    it_behaves_like 'a writer that checks its files first'

    it 'writes the message with its files in the order of the list, in one step' do
      files = [text_upload(3, 'eins.txt'), io_file('Zeile zwei', 'zwei.csv', 'text/csv'), io_file('', 'leer.txt'),
               text_upload(5, 'eins.txt')]

      result = nil
      keys = uploaded_keys { result = reply(files: files) }

      expect(result).to be_success
      post = ConversationPost.with_files.find(result.resource.id)
      rows = post.conversation_post_files
      expect(rows.map(&:position)).to eq([1, 2, 3, 4])
      expect(rows.map { |row| row.file.filename.to_s }).to eq(%w[eins.txt zwei.csv leer.txt eins.txt])
      expect(rows.map { |row| row.file.blob.byte_size }).to eq([3, 10, 0, 5])
      expect(rows.map(&:organisation_id).uniq).to eq([organisation.id])
      expect(rows.map { |row| row.file.blob.key }).to eq(keys)
      expect(rows[1].file.download).to eq('Zeile zwei')
      expect(post).to have_attributes(files_count: 4, withdrawn_files_count: 0, kind: 'message', position: 1)
      expect(post.plain_text_version).to eq('Hier ist der Plan.')
      expect(conversation.reload.last_post_at).to eq(post.created_at)
    end

    it 'takes an uploaded file as a request hands it over' do
      tempfile = Tempfile.new(['upload', '.txt']).tap do |file|
        file.write('aus dem Formular')
        file.rewind
      end
      upload = ActionDispatch::Http::UploadedFile.new(tempfile: tempfile, filename: 'formular.txt', type: 'text/plain')

      result = reply(files: [upload])

      expect(result).to be_success
      file = ConversationPost.with_files.find(result.resource.id).conversation_post_files.first.file
      expect([file.filename.to_s, file.download]).to eq(['formular.txt', 'aus dem Formular'])
    end

    it 'writes a message of files alone, without a rich text record, and tells the others as for any message' do
      result = nil
      [nil, '', "  \n "].each do |body|
        result = reply(files: [io_file], body: body)

        expect(result).to be_success, body.inspect
        expect(ActionText::RichText.where(record_type: 'ConversationPost', record_id: result.resource.id)).not_to exist
        expect(result.resource.reload).to have_attributes(plain_text_version: nil, files_count: 1)
      end

      row = Notification.find_by!(notifiable: conversation, recipient: reader)
      expect(row).to have_attributes(event_type: 'conversation_posted', group_count: 3)
      expect(Conversations::LiveSignal).to have_received(:call).with(conversation_id: conversation.id,
                                                                     position: result.resource.position)
      expect(conversation.conversation_participants.find_by!(user: reader).mail_open_since).to be_present
    end

    it 'refuses a message with neither a text nor a file, as before' do
      result, keys = leaving_nothing { reply(files: [], body: "  \n ") }

      expect(result.code).to eq(:blank_body)
      expect(keys).to be_empty
    end

    it 'writes as before for a caller that names no files' do
      result = Actors::PostToConversation.call(conversation: conversation, params: { body: 'Ohne Datei' },
                                               current_user: author)

      expect(result).to be_success
      expect(result.resource.reload).to have_attributes(files_count: 0, plain_text_version: 'Ohne Datei')
      expect(ConversationPostFile.count).to eq(0)
    end

    it 'copies the bytes before it locks the conversation' do
      seen = steps { expect(reply(files: [io_file('eins'), io_file('zwei')])).to be_success }

      expect(seen.first(2)).to eq(%i[upload upload])
      expect(seen.index(:conversation_lock)).to be > seen.rindex(:upload)
      expect(seen.index(:lock)).to be > seen.rindex(:upload)
    end

    it 'leaves nothing when the person does not take part: the bytes it stored are gone again' do
      result, keys = leaving_nothing { reply(files: [io_file('eins'), io_file('zwei')], as: outsider) }

      expect(result.code).to eq(:forbidden)
      expect(keys.size).to eq(2)
      expect(reply(files: [io_file], as: reader)).to be_success
    end

    it 'leaves nothing when nobody else reads the conversation' do
      conversation.conversation_participants.find_by!(user: reader).destroy!

      result, keys = leaving_nothing { reply(files: [io_file]) }

      expect(result.code).to eq(:alone)
      expect(keys.size).to eq(1)
    end

    it 'leaves nothing when the text cannot be read' do
      result, keys = leaving_nothing { reply(files: [io_file], body: "kaputt \xFF".dup.force_encoding('UTF-8')) }

      expect(result.code).to eq(:invalid_body)
      expect(keys).to be_empty
    end

    it 'leaves nothing when a step behind the message refuses or breaks' do
      allow(Notifications::ConversationNotifier).to receive(:call).and_raise(Actors::ActorError.new('nein', code: :later))
      result, keys = leaving_nothing { reply(files: [io_file('eins'), io_file('zwei')]) }
      expect(result.code).to eq(:later)
      expect(keys.size).to eq(2)

      allow(Notifications::ConversationNotifier).to receive(:call).and_raise('a bug behind the message')
      _, keys = leaving_nothing do
        expect { reply(files: [io_file]) }.to raise_error('a bug behind the message')
      end
      expect(keys.size).to eq(1)
    end

    it 'leaves nothing when the conversation was deleted in the meantime' do
      stale = Conversation.find(conversation.id)
      Conversation.where(id: conversation.id).delete_all
      before = conversation_rows

      keys = uploaded_keys do
        expect do
          Actors::PostToConversation.call(conversation: stale, params: { body: 'Noch da?' }, current_user: author,
                                          files: [io_file])
        end.to raise_error(ActiveRecord::RecordNotFound)
      end

      expect(conversation_rows).to eq(before)
      expect(keys.size).to eq(1)
      expect(keys.select { |key| on_storage?(key) }).to be_empty
    end

    it 'keeps the bytes of a message that is written when a later write in the same transaction is not' do
      first = nil
      keys = uploaded_keys do
        first = reply(files: [io_file('bleibt', 'bleibt.txt')])
        reply(files: [io_file('geht', 'geht.txt')], as: outsider)
      end

      expect(first).to be_success
      expect(keys.map { |key| on_storage?(key) }).to eq([true, false])
    end
  end

  describe 'the first message of a new conversation' do
    let(:write) { ->(files) { start(files: files) } }

    def written_post(result) = result.resource.conversation_posts.find_by!(kind: 'message')

    it_behaves_like 'a writer that checks its files first'

    it 'writes the conversation and its first message with the files, each copied once' do
      result = nil
      keys = uploaded_keys { result = start(files: [text_upload(3, 'eins.txt'), io_file('Zeile zwei', 'zwei.csv')]) }

      expect(result).to be_success
      post = ConversationPost.with_files.find(written_post(result).id)
      expect(post.conversation_post_files.map { |row| [row.position, row.file.filename.to_s, row.file.blob.key] })
        .to eq([[1, 'eins.txt', keys.first], [2, 'zwei.csv', keys.last]])
      expect(keys.size).to eq(2)
      expect(post).to have_attributes(files_count: 2, position: 1, plain_text_version: 'Hier ist der Plan.')
      expect(ActiveStorage::Blob.where(key: keys).count).to eq(2)
    end

    it 'starts a conversation with a first message of files alone' do
      result = start(files: [io_file], body: '')

      expect(result).to be_success
      expect(written_post(result)).to have_attributes(files_count: 1, plain_text_version: nil)
      expect(ActionText::RichText.where(record_type: 'ConversationPost')).not_to exist
    end

    it 'starts none with neither a text nor a file, as before' do
      result, keys = leaving_nothing { start(files: [], body: '') }

      expect(result.code).to eq(:blank_body)
      expect(keys).to be_empty
    end

    it 'starts as before for a caller that names no files' do
      result = Actors::StartConversation.call(organisation: organisation, current_user: author,
                                              params: { body: 'Ohne Datei', recipient_ids: [reader.id] })

      expect(result).to be_success
      expect(written_post(result)).to have_attributes(files_count: 0, plain_text_version: 'Ohne Datei')
    end

    it 'takes no blob through its public input' do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('fremd'), filename: 'fremd.txt')

      result, = leaving_nothing { start(files: [blob]) }
      expect(result.code).to eq(:invalid_file)

      result, = leaving_nothing { reply(files: [blob]) }
      expect(result.code).to eq(:invalid_file)
    end

    # The files of a message hang on that message: what one write stored and wrote is no
    # entry of a second write, in this conversation or another.
    it 'takes the stored files of a written message for no second message' do
      files = Conversations::MessageFiles.call(files: [io_file('einmal', 'einmal.txt')])
      expect(reply(files: files)).to be_success
      attachments = ActiveStorage::Attachment.count

      result, keys = leaving_nothing { reply(files: files) }
      expect(result.code).to eq(:invalid_file)
      expect(keys).to be_empty

      result, = leaving_nothing { start(files: files) }
      expect(result.code).to eq(:invalid_file)
      expect(ActiveStorage::Attachment.count).to eq(attachments)
    end

    # "Written" is said inside the transaction of the write and goes with it: a write that
    # rolled back wrote no message, so the same step writes the next one, with a file or
    # without. (Without a file no removal of bytes is registered that could take it back.)
    it 'writes with the same files after a write of them rolled back behind the message' do
      [[io_file('noch einmal', 'einmal.txt')], []].each do |entries|
        refusing_the_first_write
        files = Conversations::MessageFiles.call(files: entries)

        first, = leaving_nothing { reply(files: files) }
        second = reply(files: files)

        expect(first.code).to eq(:later)
        expect(second).to be_success
        expect(names_of(second.resource)).to eq(entries.map { |entry| entry[:filename] })
      end
    end

    it 'starts a conversation with the writer that was refused behind the message, called again' do
      refusing_the_first_write
      writer = Actors::StartConversation.new(organisation: organisation, current_user: author, files: [],
                                             params: { title: 'Neu', body: 'Nur Text', recipient_ids: [reader.id] })

      first, = leaving_nothing { writer.call }
      second = writer.call

      expect(first.code).to eq(:later)
      expect(second).to be_success
    end

    # A message that says nothing is refused before anything is stored, so before the lock
    # and the questions under it. Every door finds the conversation through the read rule
    # first, so the answer tells nobody whether they take part.
    it 'refuses an empty reply as blank before it asks who writes: alone or no participant' do
      result, = leaving_nothing { reply(files: [], body: ' ', as: outsider) }
      expect(result.code).to eq(:blank_body)

      ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id).delete_all
      result, = leaving_nothing { reply(files: [], body: '') }
      expect(result.code).to eq(:blank_body)

      result, = leaving_nothing { reply(files: [], body: 'Text') }
      expect(result.code).to eq(:alone)
    end

    it 'copies the bytes before its first lock, and after everything it only looks up' do
      seen = steps { expect(start(files: [io_file('eins'), io_file('zwei')], invite_emails: ['gast@example.com'])).to be_success }

      expect(seen.first(2)).to eq(%i[upload upload])
      expect(seen.count(:upload)).to eq(2)
      expect(seen).to include(:lock, :conversation_lock)
    end

    it 'stores nothing for a person who may not start one, or who names nobody to write to' do
      stranger = create(:user)

      result, keys = leaving_nothing { start(files: [io_file], as: stranger) }
      expect(result.code).to eq(:forbidden)
      expect(keys).to be_empty

      result, keys = leaving_nothing { start(files: [io_file], recipient_ids: []) }
      expect(result.code).to eq(:no_recipients)
      expect(keys).to be_empty

      result, keys = leaving_nothing { start(files: [io_file], recipient_ids: [SecureRandom.uuid]) }
      expect(result.code).to eq(:invalid_recipient)
      expect(keys).to be_empty
    end

    it 'leaves no conversation and no bytes when the first message is refused after the copy' do
      result, keys = leaving_nothing { start(files: [io_file], body: "kaputt \xFF".dup.force_encoding('UTF-8')) }

      expect(result.code).to eq(:invalid_body)
      expect(keys.size).to eq(1)
    end
  end
end
