# frozen_string_literal: true

require 'rails_helper'

# What:  taking a file of a message back,
#        DELETE /org/:organisation_id/conversations/:conversation_id/posts/:post_id/files/:id
#        (Organisations::ConversationPostFilesController#destroy,
#        Actors::WithdrawConversationPostFile).
# Why:   a file sent by mistake has to be taken back by the person who sent it, and by nobody
#        else. Pinned here:
#        * only the sender who reads the conversation now takes a file back; everybody else gets
#          the 404 of a file that does not exist, never a 403;
#        * one file goes, the message and its other files stay, the counters say so;
#        * the bytes are purged after the commit and the register of deletions names no file;
#        * nobody is told: no system entry, no notification, no live signal, no mail;
#        * the answer draws the files of that message again, in the opening that asked.
# How:   messages written by the actors of the web, requests of signed-in people.
RSpec.describe 'Taking a file of a message back', :ci_guard, type: :request do
  include ConversationFiles
  include_context 'with conversations over a token'

  let(:conversation) { start_conversation(north, to: [reader, third]) }
  let(:message) { send_files(conversation, io_file('Zeile eins', 'notiz.txt'), io_file('Zweite', 'zweite.txt'), body: 'Anbei') }
  let(:note) { files_of(message).first }
  let(:other) { files_of(message).second }
  let(:view) { 'a' * 32 }
  let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html' } }

  before do
    Prosopite.pause
    [note, other] # written before any example changes who reads
  end

  after { Prosopite.resume }

  def send_files(conversation, *files, from: author, body: '')
    in_org(conversation.organisation) do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                      current_user: from, files: files)
                                .then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
    end
  end

  def files_of(post) = in_org(post.organisation) { ConversationPostFile.where(conversation_post_id: post.id).order(:position).to_a }
  def reloaded(post) = in_org(post.organisation) { ConversationPost.find(post.id) }

  def ids_of(file, **ids)
    post = in_org(file.organisation) { ConversationPost.find(file.conversation_post_id) }
    { organisation_id: file.organisation_id, conversation_id: post.conversation_id, post_id: post.id, id: file.id }.merge(ids)
  end

  def withdraw(file, headers: turbo, **ids)
    delete organisation_conversation_post_file_path(**ids_of(file, **ids)), params: { conversation_view: view }, headers: headers
  end

  def file_rows = in_org(north) { ConversationPostFile.where(conversation_post_id: message.id).count }
  def file_rows_of(file) = in_org(file.organisation) { ConversationPostFile.where(conversation_post_id: file.conversation_post_id).count }
  def counters = reloaded(message).then { |post| [post.files_count, post.withdrawn_files_count] }

  describe 'the link that takes a file back' do
    def withdraw_links
      get organisation_conversation_path(north, conversation)
      expect(response).to have_http_status(:ok)
      page = Nokogiri::HTML(response.body)
      expect(page.css('[data-conversation-file]').size).to eq(2) # the files are on the page
      page.css('a[data-conversation-file-withdraw]')
    end

    it 'stands beside each file of the sender, asks first and names the opening of the page' do
      sign_in author
      links = withdraw_links

      expect(links.size).to eq(2)
      link = links.first
      expect(link['data-turbo-method']).to eq('delete')
      expect(link['data-turbo-confirm']).to include('notiz.txt')
      expect(link['aria-label']).to include('notiz.txt')
      address = URI.parse(link['href'])
      expect(address.path).to eq(organisation_conversation_post_file_path(**ids_of(note)))
      token = Rack::Utils.parse_query(address.query)['conversation_view']
      expect(Nokogiri::HTML(response.body).at_css("[data-conversation-id='#{conversation.id}']")['data-conversation-view']).to eq(token)
      expect(link.ancestors('a, form')).to be_empty
    end

    it 'stands nowhere for somebody else who reads the files' do
      sign_in reader

      expect(withdraw_links).to be_empty
    end
  end

  describe 'who takes a file back' do
    it 'is the sender who reads the conversation: one file goes, the message and the other file stay' do
      sign_in author
      expect { withdraw(note) }.to change { file_rows }.from(2).to(1).and change { counters }.from([2, 0]).to([1, 1])

      expect(response).to have_http_status(:ok)
      expect(reloaded(message).content.to_plain_text).to eq('Anbei')
      expect(files_of(message).map { |file| file.file.filename.to_s }).to eq(['zweite.txt'])

      get organisation_conversation_post_file_path(**ids_of(other))
      expect(response).to have_http_status(:ok)
    end

    it 'is nobody else, and each gets the 404 of a file that does not exist' do
      stranger = create(:user)
      ActsAsTenant.with_tenant(south) { make_token_owner_a_member(stranger, south) }
      # `reader` takes part and reads the file; `third` takes part and is an account admin.
      { 'another participant' => reader, 'an account admin who takes part' => third, 'another organisation' => stranger }
        .each do |who, person|
          sign_in person
          withdraw(note)
          expect(response).to have_http_status(:not_found), who
          expect(response.body).not_to include('notiz'), who
        end

      expect(counters).to eq([2, 0])
      expect(file_rows).to eq(2)
    end

    it 'is not an account admin who takes no part, nor a member with every right on the project of the label' do
      project = in_org(north) { create(:project, organisation: north, name: 'Musterprojekt') }
      labelled = start_conversation(north, to: [reader], project: project)
      file = files_of(send_files(labelled, io_file('Plan', 'plan.txt'))).first
      admin = create(:user)
      in_org(north) { create(:membership, user: admin, organisation: north, role: Membership.find_by!(user: author).role, active: true) }
      planner = make_token_owner_a_member(create(:user), north, projects: [project])

      [admin, planner].each do |person|
        sign_in person
        withdraw(file)
        expect(response).to have_http_status(:not_found)
      end
      expect(file_rows_of(file)).to eq(1)
    end

    it 'is a guest who sent the file and reads the conversation' do
      guest = create(:user)
      in_org(north) do
        create(:membership, user: guest, organisation: north, role: Role.guest_for(north), active: true)
        ConversationParticipant.create!(conversation_id: conversation.id, user_id: guest.id, organisation: north)
      end
      file = files_of(send_files(conversation, io_file('Vom Gast', 'gast.txt'), from: guest)).first
      sign_in guest

      withdraw(file)
      expect(response).to have_http_status(:ok)
      expect(file_rows_of(file)).to eq(0)
    end

    it 'is not the person who started the conversation, for the file of another' do
      reply = send_files(conversation, io_file('Antwort', 'antwort.txt'), from: reader)
      sign_in author

      withdraw(files_of(reply).first)
      expect(response).to have_http_status(:not_found)
      expect(reloaded(reply).files_count).to eq(1)
    end

    it 'is not the sender once the participation ended, or while the membership is deactivated' do
      sign_in author
      leave!(conversation, author)
      withdraw(note)
      expect(response).to have_http_status(:not_found)

      in_org(north) { ConversationParticipant.create!(conversation_id: conversation.id, user_id: author.id, organisation: north) }
      deactivate!(north, author)
      sign_in author
      withdraw(note)
      expect(response).to have_http_status(:not_found)
      expect(counters).to eq([2, 0])
    end

    it 'is nobody at an address put together from other ids' do
      elsewhere = send_files(start_conversation(north, title: 'Andere'), io_file('Fremd', 'fremd.txt'))
      sign_in author

      withdraw(note, post_id: elsewhere.id)
      expect(response).to have_http_status(:not_found)
      withdraw(note, conversation_id: elsewhere.conversation_id)
      expect(response).to have_http_status(:not_found)
      withdraw(note, organisation_id: south.id)
      expect(response).to have_http_status(:not_found)
      withdraw(note, id: SecureRandom.uuid)
      expect(response).to have_http_status(:not_found)
      expect(counters).to eq([2, 0])
    end

    it 'takes a file back once: the second request is the 404 and changes nothing' do
      sign_in author
      withdraw(note)
      expect { withdraw(note) }.not_to(change { counters })
      expect(response).to have_http_status(:not_found)
    end

    # In production an unexpected error of the actor is a failure carrying the exception's
    # own text (BaseActor#handle_unexpected_error, code :internal_error). Only a refusal is
    # the 404 of a file that does not exist; anything else is a 500 that names nothing.
    it 'answers a failure that is no refusal with a 500 without its text, never with the 404' do
      sign_in author
      failure = Actors::BaseActor::Result.new(success: false, code: :internal_error,
                                              errors: ['PG::ConnectionBad: notiz.txt'])
      allow(Actors::WithdrawConversationPostFile).to receive(:call).and_return(failure)

      withdraw(note)

      expect(response).to have_http_status(:internal_server_error)
      expect(response.body).not_to include('notiz')
      expect(response.body).not_to include('PG::')
    end

    it 'sends the login to a request without one' do
      withdraw(note, headers: {})
      expect(response).to have_http_status(:found).or have_http_status(:unauthorized)
      expect(file_rows).to eq(2)
    end
  end

  describe 'what a withdrawal leaves' do
    around { |example| with_test_queue_adapter { example.run } }

    # With a page first, as in a browser: a picture writes no session (a login included).
    before do
      sign_in author
      get organisation_conversations_path(north)
    end

    let(:wide) { Vips::Image.black(900, 600).write_to_buffer('.png') }

    it 'takes the middle one of three files: the others keep their order and their bytes' do
      three = send_files(conversation, io_file('Eins', 'eins.txt'), io_file('Zwei', 'zwei.txt'), io_file('Drei', 'drei.txt'))
      middle = files_of(three).second

      withdraw(middle)
      expect(response).to have_http_status(:ok)
      post = reloaded(three)
      expect([post.files_count, post.withdrawn_files_count]).to eq([2, 1])
      expect(files_of(three).map { |file| [file.position, file.file.filename.to_s, file.file.download] })
        .to eq([[1, 'eins.txt', 'Eins'], [3, 'drei.txt', 'Drei']])
    end

    it 'moves nothing else: no activity, no read mark, the conversation keeps its place in the lists' do
      message
      before = in_org(north) do
        [Conversation.where(id: conversation.id).pick(:updated_at, :last_post_at, :last_post_position),
         ConversationParticipant.where(conversation_id: conversation.id).order(:user_id).pluck(:user_id, :last_read_position),
         Activity.count]
      end

      withdraw(note)
      expect(response).to have_http_status(:ok)
      after = in_org(north) do
        [Conversation.where(id: conversation.id).pick(:updated_at, :last_post_at, :last_post_position),
         ConversationParticipant.where(conversation_id: conversation.id).order(:user_id).pluck(:user_id, :last_read_position),
         Activity.count]
      end
      expect(after).to eq(before)
    end

    it 'leaves everything as it was when the write fails inside its transaction, and deletes no bytes' do
      key = note.file.blob.key
      allow_any_instance_of(ConversationPostFile).to receive(:destroy!).and_wrap_original do |original, *args|
        original.call(*args)
        raise ActiveRecord::StatementInvalid, 'broken after the row went'
      end

      expect { withdraw(note) }.to raise_error(ActiveRecord::StatementInvalid) # an unexpected error is raised in tests
      expect(counters).to eq([2, 0])
      expect(file_rows).to eq(2)
      expect(ActiveStorage::Attachment.where(record_type: 'ConversationPostFile', record_id: note.id)).to exist
      expect(AttachmentDeletionRecord.where(record_type: 'ConversationPostFile')).not_to exist
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs.map { |job| job[:job] }).not_to include(ActiveStorage::PurgeJob)
      expect(on_storage?(key)).to be(true)
    end

    it 'takes a picture with the small picture that was made of it: after the purge jobs no byte of either is left' do
      picture = files_of(send_files(conversation, io_file(wide, 'urlaub-zebra.png', 'image/png'))).first
      get preview_organisation_conversation_post_file_path(**ids_of(picture))
      expect(response).to have_http_status(:ok)
      original_key = picture.file.blob.key
      preview_key = ActiveStorage::VariantRecord.find_by!(blob_id: picture.file.blob.id).image.blob.key
      expect([on_storage?(original_key), on_storage?(preview_key)]).to eq([true, true])

      withdraw(picture)
      expect(response).to have_http_status(:ok)
      expect(on_storage?(original_key)).to be(true) # nothing before the purge job
      # The purge of the original takes its made picture, whose blob is purged by a job of its own.
      2.times { perform_enqueued_jobs(only: ActiveStorage::PurgeJob) }
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs.map { |job| job[:job] }).not_to include(ActiveStorage::PurgeJob)

      expect([on_storage?(original_key), on_storage?(preview_key)]).to eq([false, false])
      expect(ActiveStorage::Blob.where(key: [original_key, preview_key])).not_to exist
      entries = AttachmentDeletionRecord.where(record_type: 'ConversationPostFile')
      expect(entries.pluck(:storage_key, :filename)).to eq([[original_key, '']])
      values = AttachmentDeletionRecord.connection.select_rows('SELECT * FROM attachment_deletion_records').flatten
      expect(values.map(&:to_s).grep(/zebra|urlaub/)).to be_empty
      get organisation_conversation_post_file_path(**ids_of(other))
      expect(response).to have_http_status(:ok)
    end

    [SolidQueue::Job::EnqueueError, ActiveRecord::ConnectionNotEstablished].each do |refusal|
      it "answers the withdrawal as done when the queue refuses the purge job with #{refusal}, and reports it" do
        note
        ActiveJob::Base.queue_adapter = ConversationFiles::RefusingQueueAdapter.new(error: refusal)
        reported = []
        allow(Rails.error).to receive(:report) { |error, **options| reported << [error.class, options[:handled]] }

        withdraw(note)

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t('views.organisations.conversations.show.files.withdrawn', count: 1))
        expect(reported).to eq([[refusal, true]])
        expect(counters).to eq([1, 1])
        expect(ActiveStorage::Blob.unattached.count).to eq(1)
      end
    end

    it 'closes both addresses of the file, also for a browser that kept it or asks for a part' do
      picture = files_of(send_files(conversation, io_file(wide, 'bild.png', 'image/png'))).first
      original = organisation_conversation_post_file_path(**ids_of(picture))
      get original
      tag = response.headers['ETag']
      get "#{original}/preview"
      preview_tag = response.headers['ETag']
      expect([tag, preview_tag]).to all(be_present)

      withdraw(picture)

      [[original, {}], [original, { 'If-None-Match' => tag }], [original, { 'Range' => 'bytes=0-9' }],
       ["#{original}/preview", {}], ["#{original}/preview", { 'If-None-Match' => preview_tag }]].each do |address, headers|
        get address, headers: headers
        expect(response).to have_http_status(:not_found), "#{address} #{headers}"
      end
    end

    it 'purges the bytes after the commit and notes the deletion without the name of the file' do
      blob_id = note.file.blob.id

      expect { withdraw(note) }.to have_enqueued_job(ActiveStorage::PurgeJob)
        .and change { AttachmentDeletionRecord.where(record_type: 'ConversationPostFile').count }.by(1)
      expect(ActiveStorage::Attachment.where(blob_id: blob_id)).to be_empty
      expect(AttachmentDeletionRecord.where(record_type: 'ConversationPostFile').last.filename).to eq('')
    end

    it 'tells nobody: no entry, no notification, no live signal, no mail' do
      message
      allow(Conversations::LiveSignal).to receive(:call)
      queue = ActiveJob::Base.queue_adapter.enqueued_jobs
      queue.clear

      expect { withdraw(note) }.not_to(change { [ConversationPost.unscoped.count, Notification.unscoped.count] })
      expect(Conversations::LiveSignal).not_to have_received(:call)
      expect(queue.map { |job| job[:job] }).to eq([ActiveStorage::PurgeJob])
    end

    it 'takes the last file of a message without text and keeps the message' do
      only = send_files(conversation, io_file('Allein', 'allein.txt'))

      withdraw(files_of(only).first)
      expect(response).to have_http_status(:ok)
      post = reloaded(only)
      expect([post.files_count, post.withdrawn_files_count]).to eq([0, 1])
    end

    it 'draws the files of that message again in the opening that asked, with the line and without the name' do
      withdraw(note)

      stream = Nokogiri::HTML.fragment(response.body).at_css('turbo-stream')
      expect(stream['action']).to eq('replace')
      expect(stream['targets'])
        .to eq("[data-conversation-id='#{conversation.id}'][data-conversation-view='#{view}'] #files_conversation_post_#{message.id}")
      drawn = stream.at_css('template').inner_html
      expect(drawn).to include(I18n.t('views.organisations.conversations.show.files.withdrawn', count: 1))
      expect(drawn).to include('zweite.txt')
      expect(drawn).not_to include('notiz')
    end

    it 'leads a request without a script back to the conversation' do
      withdraw(note, headers: { 'Accept' => 'text/html' })
      expect(response).to redirect_to(organisation_conversation_path(north, conversation))
      expect(response).to have_http_status(:see_other)
      expect(flash.to_hash.values.join).not_to include('notiz')
    end
  end
end
