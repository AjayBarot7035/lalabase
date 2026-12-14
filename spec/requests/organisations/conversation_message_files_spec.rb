# frozen_string_literal: true

require 'rails_helper'

# What:  the two web forms of a conversation send files with a message: a reply
#        (`post[files][]`) and the first message of a new conversation
#        (`conversation[files][]`), in the same multipart request as the text. A
#        message is a text, files or both.
# Why:   pinned for each door:
#        * what arrives is what is stored: one message, its author and organisation,
#          every file in the order it was sent, its name and its bytes, the counters;
#        * a message with files and no text has no rich text record;
#        * a value that is no uploaded file (a string, a signed id, a hash, a single
#          file outside a list, a list that mixes files with other values) refuses the
#          whole message, and nothing of it is written: never a text alone with the
#          files filtered away;
#        * the number of files is the owner's (Lalabase::UploadLimits), at the limit
#          and one over it, and a file over the size of one refuses the message;
#        * a refused form is drawn with the key of the file field it sent, so the page
#          keeps its files, and says that they have to be chosen again where the page
#          is drawn anew; a sent one draws a new key.
# How:   requests of signed-in participants with small synthetic files.
RSpec.describe 'Files of a message sent from the web forms', :ci_guard, type: :request do
  RSpec::Matchers.define_negated_matcher :not_change, :change

  include ConversationFiles

  let(:organisation) { create(:organisation) }
  let(:role) { create(:admin_role, organisation: organisation) }
  let(:ada) { create(:user, first_name: 'Ada') }
  let(:ben) { create(:user, first_name: 'Ben') }
  let(:outsider) { create(:user, first_name: 'Olga') }
  let(:conversation) do
    result = Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                            params: { title: 'Angebot', body: 'Der Anfang', recipient_ids: [ben.id] })
    result.success? ? result.resource : raise(result.errors.to_s)
  end
  let(:turbo) { { 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' } }
  let(:max_files) { Lalabase::UploadLimits::MAX_FILES_PER_REQUEST.fetch(:conversation_post) }
  let(:key) { SecureRandom.hex(16) }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause
    [ada, ben, outsider].each { |user| create(:membership, user: user, organisation: organisation, role: role) }
    conversation
    sign_in ada
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def upload(bytes, name, type = 'text/plain')
    Rack::Test::UploadedFile.new(StringIO.new(bytes), type, original_filename: name)
  end

  # The fields of the form, as a hash or as keywords.
  def reply(params = {}, headers: turbo, **fields)
    post organisation_conversation_posts_path(organisation, conversation), params: params.merge(fields), headers: headers
  end

  def start(params = {}, headers: turbo, **fields)
    post organisation_conversations_path(organisation), params: params.merge(fields), headers: headers
  end

  def newest_message
    ConversationPost.where(kind: 'message').order(:created_at, :position).last
  end

  def stored(message)
    message.conversation_post_files.order(:position).map { |row| [row.position, row.file.filename.to_s, row.file.download] }
  end

  def html
    Nokogiri::HTML(response.body)
  end

  # What a refused request of either door may not leave behind.
  def nothing_written
    before = [conversation_rows, ActionText::RichText.count, Invitation.unscoped.count]
    yield
    expect([conversation_rows, ActionText::RichText.count, Invitation.unscoped.count]).to eq(before)
  end

  describe 'a reply' do
    it 'with a text alone is written as before' do
      reply(post: { body: 'Nur Text' })

      expect(response).to have_http_status(:ok)
      message = newest_message
      expect(message.content.to_plain_text).to eq('Nur Text')
      expect([message.files_count, message.conversation_post_files.count]).to eq([0, 0])
    end

    it 'with a text and several files stores one message with every file in its order, its name and its bytes' do
      expect do
        reply(post: { body: 'Hier die Unterlagen', files: [upload('erste', 'b.txt'), upload('zweite', 'a.txt'),
                                                           upload('dritte', 'c.csv', 'text/csv')] })
      end.to change(ConversationPost, :count).by(1)

      expect(response).to have_http_status(:ok)
      message = newest_message
      expect([message.user, message.organisation, message.conversation]).to eq([ada, organisation, conversation])
      expect(message.content.to_plain_text).to eq('Hier die Unterlagen')
      expect(stored(message)).to eq([[1, 'b.txt', 'erste'], [2, 'a.txt', 'zweite'], [3, 'c.csv', 'dritte']])
      expect([message.files_count, message.withdrawn_files_count]).to eq([3, 0])
      expect(message.conversation_post_files.map(&:organisation_id).uniq).to eq([organisation.id])
    end

    it 'with files and no text (or only whitespace) stores the files and no rich text' do
      [nil, "  \n\t "].each do |body|
        expect do
          reply(post: { body: body, files: [upload('Inhalt', 'notiz.txt')] }.compact)
        end.to change(ConversationPost, :count).by(1).and(not_change(ActionText::RichText, :count))

        expect(response).to have_http_status(:ok)
        message = newest_message
        expect(message.content).to be_blank
        expect(stored(message)).to eq([[1, 'notiz.txt', 'Inhalt']])
      end
    end

    it 'keeps an empty file and two different files of the same name apart' do
      reply(post: { files: [upload('', 'leer.txt'), upload('eins', 'gleich.txt'), upload('zwei', 'gleich.txt')] })

      expect(response).to have_http_status(:ok)
      expect(stored(newest_message)).to eq([[1, 'leer.txt', ''], [2, 'gleich.txt', 'eins'], [3, 'gleich.txt', 'zwei']])
      expect(newest_message.conversation_post_files.order(:position).first.file.byte_size).to eq(0)
    end

    it 'answers the sent message with a new key for the file field and the header of the reply' do
      reply(post: { body: 'Mit Datei', files: [upload('x', 'x.txt')] }, message_files_key: key)

      expect(response.headers[Organisations::ConversationPostsController::SENT_HEADER]).to eq(newest_message.id)
      labels = html.css('template label[data-turbo-permanent][id^="message_files_"]')
      expect(labels.size).to eq(1)
      expect(labels.first['id']).not_to eq("message_files_#{key}")
      expect(labels.first['id']).to match(/\Amessage_files_\h{32}\z/)
    end

    it 'refuses a message with neither text nor file, and writes nothing' do
      nothing_written { reply(post: { body: '   ' }) }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t('services.actors.conversations.blank_body'))
    end

    {
      'a string where the list stands' => 'abc',
      'a single file outside a list' => :single_file,
      'a list of strings (a signed id)' => ['eyJfcmFpbHMiOnsiZGF0YSI6MX19--abc'],
      'a hash in the list' => [{ io: 'x', filename: 'a.txt' }],
      'a list that mixes a file with a string' => :mixed,
      'a hash where the list stands' => { 'a' => 'b' }
    }.each do |label, files|
      it "refuses #{label} as a whole, also with a text beside it, and writes nothing" do
        files = upload('x', 'x.txt') if files == :single_file
        files = [upload('x', 'x.txt'), 'signed-id'] if files == :mixed

        nothing_written { reply(post: { body: 'Text, der allein nicht gesendet werden darf', files: files }) }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(I18n.t('services.actors.conversations.invalid_file'))
      end
    end

    it 'takes as many files as the owner allows and refuses one more, writing nothing' do
      reply(post: { files: Array.new(max_files) { |index| upload("Inhalt #{index}", "datei-#{index}.txt") } })
      expect(response).to have_http_status(:ok)
      expect(newest_message.files_count).to eq(max_files)
      expect(stored(newest_message).map(&:first)).to eq((1..max_files).to_a)

      nothing_written do
        reply(post: { body: 'Zu viele', files: Array.new(max_files + 1) { |index| upload('x', "zu-viel-#{index}.txt") } })
      end
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(CGI.escapeHTML(I18n.t('services.file_uploads.refusals.too_many_files',
                                                             count: max_files, chosen: max_files + 1)))
    end

    it 'refuses the whole message when one file is over the size of one, at the size it is taken' do
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)

      reply(post: { files: [upload('x' * 10, 'genau.txt')] })
      expect(response).to have_http_status(:ok)

      nothing_written { reply(post: { body: 'Mit zu großer Datei', files: [upload('klein', 'ok.txt'), upload('x' * 11, 'gross.txt')] }) }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'keeps the key of a refused form, its text and what the page had shown, and says nothing of choosing again' do
      reply(post: { body: 'Mein Text', files: [upload('x', 'x.txt'), 'kaputt'] },
            message_files_key: key, seen_up_to: 'p1', after: '7', viewport: 'phone', conversation_view: 'v' * 32)

      expect(response).to have_http_status(:unprocessable_content)
      template = Nokogiri::HTML(html.at_css('turbo-stream template').inner_html)
      expect(template.at_css("label#message_files_#{key}[data-turbo-permanent]")).to be_present
      expect(template.at_css('textarea#conversation_reply').text).to include('Mein Text')
      expect(template.at_css('input[name="after"]')['value']).to eq('7')
      expect(template.at_css('input[name="seen_up_to"]')['value']).to eq('p1')
      # The page keeps the "+" button it holds; the line for a page drawn anew stands in the answer
      # and the script hides it where it kept the files.
      expect(template.at_css('[data-message-files-reselect]')).to be_present
    end

    it 'draws a new key for a key that is no key of a form' do
      reply(post: { body: '' }, message_files_key: '<script>')

      expect(response).to have_http_status(:unprocessable_content)
      template = Nokogiri::HTML(html.at_css('turbo-stream template').inner_html)
      expect(template.at_css('label[data-turbo-permanent]')['id']).to match(/\Amessage_files_\h{32}\z/)
      expect(template.at_css('[data-message-files-reselect]')).to be_nil
    end

    # A key is exactly 32 hex digits, a string: one digit short or over, or a list, is
    # another value, answered with a new key instead of an id built from what was sent.
    {
      'one digit short' => ->(key) { key[0, 31] },
      'one digit over' => ->(key) { "#{key}a" },
      'a key behind a line break' => ->(key) { "x\n#{key}" },
      'a list' => ->(key) { [key] }
    }.each do |label, sent|
      it "draws a new key for #{label}" do
        reply(post: { body: '' }, message_files_key: sent.call(key))

        expect(response).to have_http_status(:unprocessable_content)
        id = Nokogiri::HTML(html.at_css('turbo-stream template').inner_html).at_css('label[data-turbo-permanent]')['id']
        expect(id).to match(/\Amessage_files_\h{32}\z/)
        expect(id).not_to eq("message_files_#{key}")
      end
    end

    it 'says in the alert of a page without a script that refused files have to be chosen again' do
      reply({ post: { body: 'Ohne Skript', files: ['kaputt'] } }, headers: { 'Accept' => 'text/html' })

      expect(response).to have_http_status(:see_other)
      expect(flash[:alert]).to include(I18n.t('services.actors.conversations.invalid_file'))
      expect(flash[:alert]).to include(I18n.t('views.organisations.conversations.files.reselect'))

      reply({ post: { body: '' } }, headers: { 'Accept' => 'text/html' })
      expect(flash[:alert]).not_to include(I18n.t('views.organisations.conversations.files.reselect'))
    end

    it 'keeps the names of the files out of the parameter log' do
      filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
      logged = filter.filter('post' => { 'body' => 'Text', 'files' => [upload('x', 'vertrauliche-notiz.txt')] },
                             'profiles' => 'bleibt')

      expect(logged.inspect).not_to include('vertrauliche-notiz')
      expect(logged['post']['body']).to eq('Text')
      expect(logged['profiles']).to eq('bleibt')
    end

    # The flash travels in the session cookie: a refusal of the files names a file, so the
    # alert of a page without a script says "not sent" and leaves the writer's sentence out.
    it 'names no file in the alert of a page without a script' do
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)

      reply({ post: { body: 'Ohne Skript', files: [upload('x' * 11, 'vertrauliche-notiz.txt')] } },
            headers: { 'Accept' => 'text/html' })

      expect(response).to have_http_status(:see_other)
      expect(flash[:alert]).not_to include('vertrauliche-notiz')
      expect(flash[:alert]).to eq([I18n.t('views.organisations.conversations.composer.not_sent'),
                                   I18n.t('views.organisations.conversations.files.reselect')].join(' '))
    end

    it 'stores no file for somebody who does not read the conversation (the 404 of a conversation that does not exist)' do
      sign_in outsider
      nothing_written { reply(post: { body: 'Fremd', files: [upload('x', 'x.txt')] }) }

      expect(response).to have_http_status(:not_found)
    end

    it 'stores no file for a participant who is alone' do
      conversation.conversation_participants.find_by!(user: ben).destroy!
      nothing_written { reply(post: { body: 'Allein', files: [upload('x', 'x.txt')] }) }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t('services.actors.conversations.alone'))
    end
  end

  describe 'the first message of a new conversation' do
    def started
      (Conversation.order(:created_at).to_a - [conversation]).sole
    end

    it 'with a text and files writes one conversation with one first message carrying them' do
      expect do
        start(conversation: { title: 'Neu', body: 'Bitte ansehen', recipient_ids: [ben.id],
                              files: [upload('eins', 'a.pdf', 'application/pdf'), upload('zwei', 'b.txt')] })
      end.to change(Conversation, :count).by(1)

      expect(response).to have_http_status(:see_other)
      messages = started.conversation_posts.where(kind: 'message')
      expect(messages.count).to eq(1)
      expect([messages.sole.user, messages.sole.organisation]).to eq([ada, organisation])
      expect(messages.sole.content.to_plain_text).to eq('Bitte ansehen')
      expect(stored(messages.sole)).to eq([[1, 'a.pdf', 'eins'], [2, 'b.txt', 'zwei']])
      expect(messages.sole.files_count).to eq(2)
    end

    it 'with files alone writes the conversation and a first message without rich text' do
      expect do
        start(conversation: { recipient_ids: [ben.id], files: [upload('Inhalt', 'nur-datei.txt')] })
      end.to change(Conversation, :count).by(1).and(not_change(ActionText::RichText, :count))

      message = started.conversation_posts.find_by!(kind: 'message')
      expect(message.content).to be_blank
      expect(stored(message)).to eq([[1, 'nur-datei.txt', 'Inhalt']])
    end

    it 'refuses a form without recipients and writes nothing, keeping the key and saying to choose again' do
      nothing_written do
        start({ conversation: { title: 'Ohne Empfänger', body: 'Text', recipient_ids: [], files: [upload('x', 'x.txt')] },
                message_files_key: key }, headers: { 'Accept' => 'text/html' })
      end

      expect(response).to have_http_status(:unprocessable_content)
      form = html.at_css('#new_conversation_form')
      expect(form['enctype']).to eq('multipart/form-data')
      expect(form.at_css("label#message_files_#{key}[data-turbo-permanent] input[type=file][multiple][name='conversation[files][]']")).to be_present
      expect(form.at_css('textarea#conversation_body').text).to include('Text')
      expect(form.at_css('input#conversation_title')['value']).to eq('Ohne Empfänger')
      expect(form.at_css('[data-message-files-reselect]')).to be_present
    end

    it 'invites nobody when the files of the message are refused' do
      nothing_written do
        start(conversation: { body: 'Mit Einladung', invite_emails: ['neu@example.com'], files: ['signed-id'] })
      end

      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'refuses invalid values as a whole, and a message with neither text nor file' do
      nothing_written { start(conversation: { body: 'Text', recipient_ids: [ben.id], files: 'abc' }) }
      expect(response).to have_http_status(:unprocessable_content)

      nothing_written { start(conversation: { body: ' ', recipient_ids: [ben.id] }) }
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'takes as many files as the owner allows and refuses one more' do
      start(conversation: { recipient_ids: [ben.id], files: Array.new(max_files) { |index| upload('x', "d-#{index}.txt") } })
      expect(response).to have_http_status(:see_other)
      expect(started.conversation_posts.find_by!(kind: 'message').files_count).to eq(max_files)

      nothing_written do
        start(conversation: { recipient_ids: [ben.id], files: Array.new(max_files + 1) { |index| upload('x', "e-#{index}.txt") } })
      end
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'keeps the file field out of the values the form is drawn with again' do
      start(conversation: { body: 'Text', recipient_ids: [], files: [upload('x', 'x.txt')] })

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include('x.txt')
      expect(html.at_css('input[type=file][name="conversation[files][]"]')['value']).to be_nil
    end
  end

  describe 'the preview of a chosen picture' do
    def directive(policy, name)
      policy.to_s.split(';').map(&:split).find { |words| words.first == name }.to_a.drop(1)
    end

    # The tile shows the picture from the page's own memory (URL.createObjectURL), so the
    # policy lets an image come from blob:, and only an image: a script or a frame from
    # such an address would run what the person dropped on the page.
    it 'lets an image come from blob: on the page of a conversation, and nothing else' do
      get organisation_conversation_path(organisation, conversation)

      expect(response).to have_http_status(:ok)
      policy = response.headers['Content-Security-Policy-Report-Only'] || response.headers['Content-Security-Policy']
      expect(directive(policy, 'img-src')).to include('blob:')
      %w[default-src script-src style-src connect-src frame-src object-src].each do |name|
        expect(directive(policy, name)).not_to include('blob:'), name
      end
    end
  end
end
