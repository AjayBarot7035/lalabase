# frozen_string_literal: true

require 'rails_helper'

# What: the files of the messages in the mail about new messages
#   (NotificationMailer#conversation_posts), in the HTML and the text part, German and English:
#   below each message the names of its files in their order, how many, that they open in
#   Lalabase; how many were taken back, as a number.
# Why: the mail tells the recipient what was sent, and nothing more leaves Lalabase: no file,
#   no picture, no address of a file or of the storage, no name of a file taken back before
#   the mail was made, no name in the subject. A name is text somebody typed and stands as
#   text, escaped.
# How: the posts through the actor the page uses, the row as Conversations::MailJob writes
#   it, the mail read in its decoded parts.
RSpec.describe NotificationMailer, '#conversation_posts with files', :ci_guard, type: :mailer do
  include ActiveSupport::Testing::TimeHelpers
  include ConversationFiles

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member(first: 'Anna', last: 'Autorin', email: 'anna.login@example.com') }
  let(:other_author) { member(first: 'Cleo', last: 'Dritt', email: 'cleo.login@example.com') }
  let(:reader) { member(first: 'Ben', last: 'Leser', email: 'ben.login@example.com') }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord') }
  let(:png) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }

  before do
    ActsAsTenant.current_tenant = organisation
    Prosopite.pause
    [author, other_author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    reader.update!(language_preference: 'de', timezone: 'Europe/Berlin')
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def member(first:, last:, email:)
    user = create(:user, first_name: first, last_name: last, email: email)
    create(:membership, user: user, organisation: organisation, role: create(:role, organisation: organisation))
    user
  end

  def write(body = '', files: [], as: author, at: Time.zone.local(2026, 12, 8, 9, 15))
    travel_to(at) do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                      current_user: as, files: files)
                                .then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
    end
  end

  def row_for(posts, group_count: posts.size)
    create(:notification, recipient: reader, organisation: organisation, project: nil, notifiable: conversation,
                          event_type: Notifications::Constants::EVENT_TYPE_CONVERSATION_POSTED,
                          channel: Notifications::Constants::CHANNEL_EMAIL, actor: author, group_count: group_count,
                          payload: { 'post_ids' => posts.map(&:id) })
  end

  def take_back(post, position)
    file = ConversationPostFile.find_by!(conversation_post_id: post.id, position: position)
    file.destroy!
    post.reload.update_columns(files_count: post.files_count - 1, withdrawn_files_count: post.withdrawn_files_count + 1)
  end

  def html_of(mail) = Nokogiri::HTML(mail.html_part.decoded)
  def blocks_of(mail) = html_of(mail).css('div[style*="border-left"]')
  def names_in(block) = block.css('[data-conversation-mail-files] li').map { |item| item.text.strip }

  {
    de: { one: '1 Datei, in Lalabase zu öffnen:', many: '3 Dateien, in Lalabase zu öffnen:', gone: 'Eine Datei wurde entfernt.' },
    en: { one: '1 file, to open in Lalabase:', many: '3 files, to open in Lalabase:', gone: 'One file was removed.' }
  }.each do |locale, words|
    it "names the files below their message in both parts, in #{locale}" do
      reader.update!(language_preference: locale.to_s)
      one = write('Hier ist der Plan.', files: [io_file('a', 'plan.pdf', 'application/pdf')])
      many = write('Drei Stück.', files: [io_file('1', 'eins.txt'), io_file(png, 'zwei.png', 'image/png'), io_file('3', 'drei.txt')],
                                  at: Time.zone.local(2026, 12, 8, 9, 20))
      text_only = write('Nur Text.', at: Time.zone.local(2026, 12, 8, 9, 25))
      take_back(many, 3)
      many.reload

      mail = described_class.conversation_posts(row_for([one, many, text_only]))

      first, second, third = blocks_of(mail).to_a
      expect(names_in(first)).to eq(['plan.pdf'])
      expect(first.text).to include('Hier ist der Plan.', words[:one])
      expect(names_in(second)).to eq(%w[eins.txt zwei.png])
      expect(second.text).to include('Drei Stück.', words[:many].sub('3', '2'), words[:gone])
      expect(third.css('[data-conversation-mail-files]')).to be_empty
      expect(third.text).not_to include(words[:gone])

      text = mail.text_part.decoded
      expect(text).to include("Hier ist der Plan.\n#{words[:one]}\n- plan.pdf\n")
      expect(text).to include("Drei Stück.\n#{words[:many].sub('3', '2')}\n- eins.txt\n- zwei.png\n#{words[:gone]}\n")
      expect(text).not_to include('drei.txt')
      expect(html_of(mail).text).not_to include('drei.txt')
      expect(mail.body.encoded).not_to include('translation missing')
    end
  end

  it 'leaves a message of files alone without a line of text, also when every file was taken back' do
    only_files = write(files: [io_file('x', 'angebot.pdf', 'application/pdf')])
    all_gone = write(files: [io_file('y', 'weg.txt')], at: Time.zone.local(2026, 12, 8, 9, 20))
    take_back(all_gone, 1)

    mail = described_class.conversation_posts(row_for([only_files, all_gone.reload]))

    first, second = blocks_of(mail).to_a
    expect(first.css('div[style*="font-size: 14px"]')).to be_empty
    expect(names_in(first)).to eq(['angebot.pdf'])
    expect(second.text.squish).to end_with('Eine Datei wurde entfernt.')
    expect(mail.text_part.decoded).to include("--------\n1 Datei, in Lalabase zu öffnen:\n- angebot.pdf\n\n")
    expect(mail.text_part.decoded).to include("--------\nEine Datei wurde entfernt.\n\n")
    expect(mail.text_part.decoded).not_to include('weg.txt')
  end

  it 'gives every message its own files, and names none of the messages that stand only in Lalabase' do
    older = Array.new(2) { |n| write("Alt #{n}", files: [io_file('x', "alt-#{n}.txt")], at: Time.zone.local(2026, 12, 8, 8, n)) }
    shown = Array.new(Conversations::MailJob::MAX_POSTS) do |n|
      write("Neu #{n}", files: [io_file('x', "neu-#{n}.txt")], as: n.even? ? author : other_author, at: Time.zone.local(2026, 12, 8, 9, n))
    end
    conversation.update!(title: nil)

    mail = described_class.conversation_posts(row_for(shown, group_count: shown.size + older.size))

    expect(blocks_of(mail).map { |block| names_in(block) }).to eq(Array.new(shown.size) { |n| ["neu-#{n}.txt"] })
    expect(mail.text_part.decoded.scan(/^- (neu-\d+\.txt)$/).flatten).to eq(Array.new(shown.size) { |n| "neu-#{n}.txt" })
    whole = [mail.encoded, mail.html_part.decoded, mail.text_part.decoded].join
    expect(whole).not_to include('alt-0', 'alt-1')
    expect(mail.subject).to eq('Neue Nachrichten von Anna Autorin und Cleo Dritt')
    expect(html_of(mail).text).to include("#{shown.size + 2} neue Nachrichten für dich:", 'Die 2 ältesten davon stehen nur in Lalabase.', '10:00')
    expect(mail.reply_to).to eq(['noreply@www.example.com'])
    expect(html_of(mail).css('a.action-button').sole['href']).to end_with("/org/#{organisation.id}/conversations?conversation=#{conversation.id}")
  end

  it 'writes a name as text: two of one name, letters of every script, a long name, quotes and markup' do
    long = "#{'sehr-langer-name-' * 12}ende.txt"
    names = ['bericht.txt', 'bericht.txt', 'Übersicht 日本語 עברית.txt', long, %(Ang"ebot' <b>fett</b>.txt), "zeile\neins.txt"]
    post = write('Namen.', files: names.map { |name| io_file('x', name) })

    mail = described_class.conversation_posts(row_for([post]))

    stored = ConversationPostFile.where(conversation_post_id: post.id).order(:position).map { |file| file.file.filename.to_s }
    expect(stored.size).to eq(6)
    expect(names_in(blocks_of(mail).first)).to eq(stored)
    expect(mail.text_part.decoded.scan(/^- (.+)$/).flatten).to eq(stored)
    html = mail.html_part.decoded
    expect(html_of(mail).css('[data-conversation-mail-files] b, [data-conversation-mail-files] script')).to be_empty
    expect(html).not_to include('<b>fett</b>')
    expect(stored).to include(long)
    expect(stored.join).not_to include("\n")
  end

  it 'carries no file, no picture, no address of a file or of the storage, and no name in the subject or a header' do
    post = write('Bild.', files: [io_file(png, 'geheimbild.png', 'image/png'), io_file('%PDF-1.4', 'geheim.pdf', 'application/pdf')])
    blob = ConversationPostFile.find_by!(conversation_post_id: post.id, position: 1).file.blob

    mail = described_class.conversation_posts(row_for([post]))

    expect(mail.attachments).to be_empty
    expect(mail.parts.map(&:mime_type)).to eq(%w[text/plain text/html])
    whole = [mail.encoded, mail.html_part.decoded, mail.text_part.decoded].join
    expect(whole).not_to include(blob.key, '/files/', 'rails/active_storage', 'cid:', png.byteslice(8, 16))
    expect(html_of(mail).css('img')).to be_empty
    expect(mail.subject).not_to include('geheim')
    expect(mail.header.fields.map(&:value).join).not_to include('geheim')
  end

  it 'reads the files of the messages it carries in a fixed number of statements' do
    small = write('Eins.', files: [io_file('x', 'a.txt')])
    few = capture_sql { described_class.conversation_posts(row_for([small])).html_part }.size
    posts = Array.new(4) { |n| write("Mehr #{n}.", files: Array.new(3) { |m| io_file('x', "f#{n}#{m}.txt") }, at: Time.zone.local(2026, 12, 8, 10, n)) }
    many = capture_sql { described_class.conversation_posts(row_for([small, *posts])).html_part }

    expect(many.size).to eq(few)
    expect(many.grep(/conversation_post_files/).size).to eq(1)
  end
end
