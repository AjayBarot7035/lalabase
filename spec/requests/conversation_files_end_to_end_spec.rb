# frozen_string_literal: true

require 'rails_helper'

# What:  the files of a message from the web forms to every place a reader meets them: the
#        mail about new messages, the page of the conversation and the token API, and back out
#        again through "Zurückziehen" on the page.
# Why:   each place is pinned on its own elsewhere; here they are pinned against each other,
#        through the real doors and the real jobs:
#        * a conversation started with files alone and a reply with a text and files reach the
#          other participant with the same names in the same order in the mail, on the page
#          and in the API, and both token reads answer at the ids the API hands out;
#        * a file taken back by its sender after the mail was queued and before it left, then
#          the last file of that message before a second attempt, stands in no mail that is
#          drawn afterwards and in no list; the message stays, the counters and the neutral
#          sentence say how many went, the other files keep their bytes;
#        * the old addresses of a file taken back answer the 404, also with the validator the
#          client kept and before its bytes are purged, and nobody keeps that answer;
#        * a reader who did not send the file takes nothing back, on the page or over a token.
# How:   signed-in requests to the forms and the withdrawal, the mail jobs from their queue,
#        a token of the reader.
RSpec.describe 'Files of a message from the web forms to the mail, the page and the token', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers
  include ConversationFiles
  include_context 'with conversations over a token'

  let(:png) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }
  let(:start_time) { Time.zone.local(2026, 12, 8, 9, 0, 0) }
  let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' } }
  let(:token) { token_for(reader) }
  let(:not_found_body) { { 'error' => 'not_found', 'code' => 'not_found' } }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    Prosopite.pause
    travel_to(start_time)
    ActionMailer::Base.deliveries.clear
  end

  after do
    travel_back
    Prosopite.resume
  end

  def upload(bytes, name, type = 'text/plain')
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, original_filename: name)
  end

  def start_on_page(**fields)
    sign_in author
    post organisation_conversations_path(north),
         params: { conversation: { title: 'Unterlagen', recipient_ids: [reader.id] }.merge(fields) }, headers: turbo
    expect(response).to have_http_status(:see_other)
    in_org(north) { Conversation.order(:created_at).last }
  end

  def reply_on_page(conversation, **fields)
    sign_in author
    post organisation_conversation_posts_path(north, conversation), params: { post: fields }, headers: turbo
    expect(response).to have_http_status(:ok)
    posts_of(conversation).last
  end

  def withdraw_on_page(file, as: author)
    sign_in as
    post = in_org(north) { ConversationPost.find(file.conversation_post_id) }
    delete organisation_conversation_post_file_path(organisation_id: north.id, conversation_id: post.conversation_id,
                                                    post_id: post.id, id: file.id),
           params: { conversation_view: 'a' * 32 }, headers: { 'Accept' => 'text/vnd.turbo-stream.html' }
    response.status
  end

  def files_of(post) = in_org(north) { ConversationPostFile.where(conversation_post_id: post.id).order(:position).to_a }
  def reloaded(post) = in_org(north) { ConversationPost.find(post.id) }
  def counters(post) = reloaded(post).then { |row| [row.files_count, row.withdrawn_files_count] }

  # The mail row is written and its delivery queued, as five minutes after the first post.
  def queue_the_mail(conversation)
    travel_to(start_time + 6.minutes)
    perform_enqueued_jobs(only: Conversations::MailJob, at: Time.current.to_f)
    in_org(north) { Notification.where(notifiable: conversation, channel: Notifications::Constants::CHANNEL_EMAIL, recipient_id: reader.id).sole }
  end

  def deliver = perform_enqueued_jobs(only: EmailDeliveryJob, at: Time.current.to_f)

  # The names of the files per message as each place shows them, in the order of the messages.
  def mail_names(mail)
    Nokogiri::HTML(mail.html_part.decoded).css('[data-conversation-mail-files]').map { |block| block.css('li').map(&:text) }
  end

  def page_names(conversation, posts)
    sign_in reader
    get organisation_conversation_path(north, conversation)
    expect(response).to have_http_status(:ok)
    html = Nokogiri::HTML(response.body)
    posts.map { |post| html.css("##{ActionView::RecordIdentifier.dom_id(post, :files)} [data-conversation-file] bdi").map(&:text) }
  end

  def api_posts(conversation)
    get api_v1_conversation_posts_path(conversation), headers: bearer(token)
    expect(response).to have_http_status(:ok)
    data
  end

  def api_files(conversation, posts)
    listed = api_posts(conversation).index_by { |post| post['id'] }
    posts.map { |post| listed.fetch(post.id)['files'] }
  end

  def token_path(file, preview: false)
    post = in_org(north) { ConversationPost.find(file.conversation_post_id) }
    ids = { conversation_id: post.conversation_id, post_id: post.id, id: file.id }
    preview ? preview_api_v1_conversation_post_file_path(**ids) : api_v1_conversation_post_file_path(**ids)
  end

  def web_path(file, preview: false)
    post = in_org(north) { ConversationPost.find(file.conversation_post_id) }
    ids = { organisation_id: north.id, conversation_id: post.conversation_id, post_id: post.id, id: file.id }
    preview ? preview_organisation_conversation_post_file_path(**ids) : organisation_conversation_post_file_path(**ids)
  end

  describe 'sending' do
    it 'reaches the other participant with the same names in the same order in the mail, on the page and in the API' do
      conversation = start_on_page(files: [upload(png, 'grundriss.png', 'image/png'), upload('%PDF-1.4', 'angebot.pdf', 'application/pdf')])
      travel_to(start_time + 1.minute)
      reply = reply_on_page(conversation, body: 'Hier der Rest.', files: [upload('zwei', 'b-liste.txt'), upload('eins', 'a-liste.txt')])
      first = posts_of(conversation).find { |post| post.kind == 'message' }
      expected = [%w[grundriss.png angebot.pdf], %w[b-liste.txt a-liste.txt]]

      expect([first.content.persisted?, counters(first), counters(reply)]).to eq([false, [2, 0], [2, 0]])

      queue_the_mail(conversation)
      deliver
      mail = ActionMailer::Base.deliveries.sole
      expect(mail.to).to eq([reader.email])
      expect(mail_names(mail)).to eq(expected)
      text = mail.text_part.decoded
      expect(expected.flatten.map { |name| text.index(name) }).to eq(expected.flatten.map { |name| text.index(name) }.sort)
      expect([mail.attachments, mail.html_part.decoded.scan(%r{/files/}).size]).to eq([[], 0])

      expect(page_names(conversation, [first, reply])).to eq(expected)

      listed = api_files(conversation, [first, reply])
      expect(listed.map { |files| files.pluck('filename') }).to eq(expected)
      expect(listed.flatten.map { |entry| [entry['filename'], entry['preview']] })
        .to eq([['grundriss.png', true], ['angebot.pdf', false], ['b-liste.txt', false], ['a-liste.txt', false]])

      bytes = { 'grundriss.png' => png, 'angebot.pdf' => '%PDF-1.4', 'b-liste.txt' => 'zwei', 'a-liste.txt' => 'eins' }
      listed.flatten.each do |entry|
        file = in_org(north) { ConversationPostFile.find(entry['id']) }
        get token_path(file), headers: bearer(token)
        expect([response.status, response.body.b]).to eq([200, bytes.fetch(entry['filename']).b]), entry['filename']

        get token_path(file, preview: true), headers: bearer(token)
        if entry['preview']
          expect([response.status, response.media_type]).to eq([200, 'image/png'])
        else
          expect([response.status, response.parsed_body]).to eq([404, not_found_body])
        end
      end
    end
  end

  describe 'taking back' do
    let(:conversation) { start_conversation(north, from: author, to: [reader]) }

    it 'leaves the names out of every mail drawn afterwards and of every list, and closes the old addresses at once' do
      travel_to(start_time + 1.minute)
      gone_first = 'geheim-skizze.png'
      message = reply_on_page(conversation, body: 'Anbei.', files: [upload('Plan', 'plan.txt'), upload(png, gone_first, 'image/png')])
      kept = reply_on_page(conversation, files: [upload(png, 'bleibt.png', 'image/png')])
      plan, sketch = files_of(message)
      notification = queue_the_mail(conversation)

      get token_path(sketch), headers: bearer(token)
      etag = response.headers['ETag']
      expect([response.status, etag]).to match([200, be_present])
      sketch_key = sketch.file.blob.key

      expect(withdraw_on_page(sketch, as: reader)).to eq(404) # somebody who did not send it
      delete token_path(sketch), headers: bearer(token)
      expect(response).to have_http_status(:not_found)
      expect([files_of(message).size, counters(message)]).to eq([2, [2, 0]])

      clear_enqueued_jobs
      expect(withdraw_on_page(sketch)).to eq(200)
      expect([files_of(message).map(&:id), counters(message)]).to eq([[plan.id], [1, 1]])
      expect(on_storage?(sketch_key)).to be(true) # the purge is queued, not done

      [web_path(sketch), web_path(sketch, preview: true)].each do |path|
        sign_in reader
        get path, headers: { 'If-None-Match' => etag }
        expect([response.status, response.headers['Cache-Control']]).to eq([404, 'no-store']), path
      end
      [token_path(sketch), token_path(sketch, preview: true)].each do |path|
        get path, headers: bearer(token).merge('If-None-Match' => etag)
        expect([response.status, response.parsed_body, response.headers['Cache-Control']]).to eq([404, not_found_body, 'no-store']), path
      end

      get token_path(plan), headers: bearer(token)
      expect([response.status, response.body]).to eq([200, 'Plan'])

      attempts = []
      error = Net::SMTPFatalError.new(Net::SMTP::Response.parse('554 rejected'))
      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!) do |_mailer, mail|
        attempts << [mail_names(mail), mail.text_part.decoded]
        raise error
      end
      EmailDeliveryJob.perform_now(notification.id) # the first attempt fails, retry_on queues the next

      expect(attempts.map(&:first)).to eq([[%w[plan.txt], %w[bleibt.png]]])
      expect(attempts.last.last).to include(I18n.t('notification_mailer.conversation_posts.withdrawn_files', count: 1, locale: :de))
      expect(attempts.last.last).not_to include(gone_first)

      expect(withdraw_on_page(plan)).to eq(200) # the last file of the message
      expect([reloaded(message).content.to_plain_text, files_of(message), counters(message)]).to eq(['Anbei.', [], [0, 2]])

      allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original
      travel(1.minute) # past the wait of retry_on and its jitter
      deliver
      mail = ActionMailer::Base.deliveries.sole
      text = mail.text_part.decoded
      expect(mail_names(mail)).to eq([%w[bleibt.png]])
      expect(text).to include('Anbei.', I18n.t('notification_mailer.conversation_posts.withdrawn_files', count: 2, locale: :de))
      expect(text).not_to include(gone_first, 'plan.txt')

      expect(page_names(conversation, [message, kept])).to eq([[], %w[bleibt.png]])
      expect(response.body).not_to include(gone_first, 'plan.txt')
      expect(Nokogiri::HTML(response.body).at_css("##{ActionView::RecordIdentifier.dom_id(message, :files)} [data-conversation-files-withdrawn]")&.text)
        .to eq(I18n.t('views.organisations.conversations.show.files.withdrawn', count: 2, locale: :de))

      listed = api_posts(conversation).index_by { |post| post['id'] }
      expect(listed.fetch(message.id).slice('files', 'withdrawn_files')).to eq('files' => [], 'withdrawn_files' => 2)
      expect(listed.fetch(kept.id).slice('withdrawn_files')).to eq('withdrawn_files' => 0)
      expect(listed.fetch(kept.id)['files'].pluck('filename')).to eq(%w[bleibt.png])
      expect(response.body).not_to include(gone_first, 'plan.txt')
      get api_v1_conversation_path(conversation), headers: bearer(token)
      expect(data.dig('last_message', 'files_count')).to eq(1)

      left = files_of(kept).sole
      get token_path(left), headers: bearer(token)
      expect([response.status, response.body.b]).to eq([200, png.b])
      get token_path(left, preview: true), headers: bearer(token)
      expect(response).to have_http_status(:ok)
    end
  end
end
