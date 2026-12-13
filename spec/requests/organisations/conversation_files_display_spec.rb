# frozen_string_literal: true

require 'rails_helper'

# What:  the files of a message where a reader meets them: below its text in the open
#        conversation, in every answer that brings posts (the page, older ones, what came
#        since, a reply), and as a number in the two lists of conversations.
# Why:   * each answer draws the posts itself, so each has to bring their files, once and
#          in their order;
#        * a page names the two addresses of a file that ask who reads the conversation, and
#          no address and no key of the storage;
#        * a list says how many files a message without a text has, never what one is
#          called; a file that was taken back is a number everywhere;
#        * files are no text: a message of files alone offers no translation, and no
#          provider hears a name.
# How:   messages written by the actors of the web, requests of signed-in people, in German
#        and English.
RSpec.describe 'The files of a message on the page', :ci_guard, type: :request do
  include ConversationFiles
  include_context 'with conversations over a token'

  let(:png) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }
  let(:conversation) { start_conversation(north, title: 'Budget-Giraffe') }

  before { Prosopite.pause } # the layout's render path repeats reads that are not this page's

  after { Prosopite.resume }

  def send_files(*files, to: conversation, from: author, body: '')
    in_org(to.organisation) do
      Actors::PostToConversation.call(conversation: Conversation.find(to.id), params: { body: body }, current_user: from, files: files)
                                .then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
    end
  end

  # The sender takes the last `count` files of a message back, as the bin beside a file
  # does (Actors::WithdrawConversationPostFile): no row is left, and both counters moved.
  def take_back(post, count)
    in_org(post.organisation) do
      sender = User.find(post.user_id)
      ConversationPostFile.where(conversation_post_id: post.id).order(:position).last(count).each do |file|
        result = Actors::WithdrawConversationPostFile.call(file: file, current_user: sender)
        raise result.errors.to_s unless result.success?
      end
    end
  end

  def as(person, language: 'de')
    User.where(id: person.id).update_all(language_preference: language)
    sign_in User.find(person.id)
    self
  end

  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html' }

  # The page, or the posts inside the templates of a stream answer.
  def page
    html = Nokogiri::HTML(response.body)
    templates = html.css('turbo-stream template')
    templates.any? ? Nokogiri::HTML.fragment(templates.map(&:inner_html).join) : html
  end

  def entry(post) = page.css("#conversation_post_#{post.id}")
  def drawn(post) = entry(post).css('[data-conversation-file]')
  def names(post) = drawn(post).css('bdi').map(&:text)
  def words(node) = node.text.squish
  def open_page(**query) = get(organisation_conversation_path(north, conversation, **query))
  def files_of(post) = in_org(north) { ConversationPostFile.where(conversation_post_id: post.id).order(:position).to_a }

  describe 'a message' do
    it 'shows its files below the text, in their order, an image as a picture and the rest as a line' do
      post = send_files(io_file('a', 'zuletzt.txt'), io_file(png, 'bild.png', 'image/png'), io_file('b', 'anfang.txt'),
                        io_file(Rails.root.join('spec/fixtures/files/test_document.pdf').binread, 'blatt.pdf', 'application/pdf'),
                        body: 'Hier die Unterlagen.')
      as(reader).open_page

      expect(names(post)).to eq(%w[zuletzt.txt bild.png anfang.txt blatt.pdf])
      expect(drawn(post).pluck('data-conversation-file')).to eq(%w[row picture row row])
      expect(drawn(post).css('i.bi').pluck('class').join(' ')).to include('bi-file-earmark-text', 'bi-file-earmark-pdf')
      wrapper = entry(post).at_css("#files_conversation_post_#{post.id}")
      expect(wrapper.ancestors('[data-conversation-post-body], [data-conversation-translation]')).to be_empty
      expect(entry(post).at_css('[data-conversation-post-body]').text).to include('Hier die Unterlagen.')
    end

    it 'opens an original in a tab of its own and offers the download, both through the door of the conversation' do
      post = send_files(io_file(png, 'bild.png', 'image/png'), io_file('a', 'notiz.txt'))
      picture, note = files_of(post)
      as(reader).open_page
      address = ->(file, **) { organisation_conversation_post_file_path(north, conversation, post, file) }

      tile, line = drawn(post).to_a
      image = tile.at_css('img')
      expect(image['src']).to eq(preview_organisation_conversation_post_file_path(north, conversation, post, picture))
      expect(image.to_h).to include('loading' => 'lazy', 'width' => '160', 'height' => '128', 'alt' => '')
      expect(tile.css('a').map { |link| link.to_h.slice('href', 'target', 'rel', 'download', 'aria-label') }).to eq(
        [{ 'href' => address.call(picture), 'target' => '_blank', 'rel' => 'noopener', 'aria-label' => 'bild.png in einem neuen Tab öffnen' },
         { 'href' => address.call(picture), 'download' => 'bild.png', 'aria-label' => 'bild.png herunterladen' }]
      )
      # A browser downloads a text file whatever the link says: one link, and it says so.
      expect(line.css('a').map { |link| link.to_h.slice('href', 'target', 'download', 'aria-label') })
        .to eq([{ 'href' => address.call(note), 'download' => 'notiz.txt', 'aria-label' => 'notiz.txt herunterladen' }])
    end

    # A photo of a phone: the instance makes a picture of it, a browser downloads it. A
    # Photoshop file is no picture here, and its line is a download as well.
    it 'offers the picture of a file no browser opens as a download' do
      heic = "\x00\x00\x00\x18ftypheic\x00\x00\x00\x00mif1heic".b + ("\0" * 100)
      tiff = Vips::Image.black(8, 8).write_to_buffer('.tif')
      psd = "8BPS\x00\x01".b + ("\0" * 100)
      post = send_files(io_file(heic, 'foto.heic', 'image/heic'), io_file(tiff, 'scan.tiff', 'image/tiff'),
                        io_file(psd, 'entwurf.psd', 'image/vnd.adobe.photoshop'))
      as(reader).open_page

      expect(drawn(post).pluck('data-conversation-file')).to eq(%w[picture picture row])
      expect(drawn(post).css('a').map { |link| link.to_h.slice('target', 'download', 'aria-label') })
        .to eq([*%w[foto.heic scan.tiff].flat_map { |name| [{ 'download' => name, 'aria-label' => "#{name} herunterladen" }] * 2 },
                { 'download' => 'entwurf.psd', 'aria-label' => 'entwurf.psd herunterladen' }])
    end

    it 'names no address and no key of the storage, and makes no picture' do
      post = send_files(io_file(png, 'bild.png', 'image/png'), io_file('a', 'notiz.txt'))
      as(reader).open_page

      html = entry(post).to_html
      blobs = files_of(post).map { |file| file.file.blob }
      expect(html).not_to include('active_storage', '/rails/')
      blobs.each { |blob| expect(html).not_to include(blob.key, blob.signed_id, blob.id) }
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end

    it 'has the same addresses on every page, whenever it is drawn' do
      post = send_files(io_file(png, 'bild.png', 'image/png'))
      as(reader).open_page
      first = entry(post).css('a, img').flat_map { |node| node.to_h.values_at('href', 'src') }.compact
      sleep 0.01
      open_page

      expect(entry(post).css('a, img').flat_map { |node| node.to_h.values_at('href', 'src') }.compact).to eq(first)
      expect(first.size).to eq(3)
    end

    it 'shows a message of files alone without an empty text, and a text without a list of files' do
      post = send_files(io_file('a', 'notiz.txt'))
      text = write(conversation, body: 'Nur Text.')
      as(reader).open_page

      expect(entry(post).at_css('[data-conversation-post-body]')).to be_nil
      expect(names(post)).to eq(['notiz.txt'])
      expect(entry(text).at_css("#files_conversation_post_#{text.id}")).to be_nil
      expect(in_org(north) { ActionText::RichText.where(record: post).count }).to eq(0)
    end

    it 'keeps names apart: the same one twice, a long one, markup and a change of the writing direction' do
      odd = %(<img src=x onerror=alert(1)>.txt)
      long = "#{'sehr-langer-name-' * 12}.txt"
      turned = "rechnung\u{202E}fdp.txt"
      post = send_files(io_file('a', 'plan.txt'), io_file('b', odd), io_file('c', 'plan.txt'), io_file('d', long), io_file('e', turned))
      as(reader).open_page

      expect(words(drawn(post)[0])).to include('plan.txt', '1 von 2')
      expect(words(drawn(post)[2])).to include('plan.txt', '2 von 2')
      expect(drawn(post).map { |file| file.at_css('a')['aria-label'] }.uniq.size).to eq(5)
      expect(entry(post).css('img')).to be_empty
      expect(names(post)[3]).to eq(long)
      expect(entry(post).text).not_to include("\u{202E}")
    end

    it 'says the size in the language of the reader' do
      post = send_files(io_file('a', 'eins.txt'), io_file('b' * 1536, 'zwei.txt'), io_file('c' * 900, 'drei.txt'))

      as(reader).open_page
      expect(drawn(post).map { |file| words(file.at_css('.text-muted')) }).to eq(['1 Byte', '1,5 KB', '900 Bytes'])
      as(reader, language: 'en').open_page
      expect(drawn(post).map { |file| words(file.at_css('.text-muted')) }).to eq(['1 Byte', '1.5 KB', '900 Bytes'])
      expect(drawn(post).first.at_css('a')['aria-label']).to eq('Download eins.txt')
    end

    it 'leaves a row without its file out' do
      post = send_files(io_file('a', 'da.txt'), io_file('b', 'weg.txt'))
      in_org(north) { ActiveStorage::Attachment.where(record: files_of(post).second).delete_all }
      as(reader).open_page

      expect(response).to have_http_status(:ok)
      expect(names(post)).to eq(['da.txt'])
    end
  end

  describe 'files that were taken back' do
    def withdrawn(post) = entry(post).css('[data-conversation-files-withdrawn]').map { |node| words(node) }

    it 'are a number below the files that are left, never a name' do
      mixed = send_files(io_file('a', 'bleibt.txt'), io_file('b', 'geheim-okapi.txt'))
      empty = send_files(io_file('c', 'geheim-zebra.txt'), io_file('d', 'geheim-tapir.txt'))
      take_back(mixed, 1)
      take_back(empty, 2)

      as(reader).open_page
      expect([names(mixed), withdrawn(mixed)]).to eq([['bleibt.txt'], ['Eine Datei wurde entfernt.']])
      expect([names(empty), withdrawn(empty)]).to eq([[], ['2 Dateien wurden entfernt.']])
      expect(response.body).not_to match(/geheim|okapi|zebra|tapir/i)

      as(reader, language: 'en').open_page
      expect(withdrawn(mixed) + withdrawn(empty)).to eq(['One file was removed.', '2 files were removed.'])
    end
  end

  describe 'every answer that brings posts' do
    it 'brings their files once: older posts, what came since, a reply' do
      old = send_files(io_file('a', 'alt.txt'))
      between = Array.new(30) { |n| write(conversation, body: "Stand #{n}") }
      late = send_files(io_file('b', 'neu.txt'), body: 'Nachtrag')
      timeline = ->(**query) { get timeline_organisation_conversation_path(north, conversation, **query), headers: stream_headers }
      as(reader)

      open_page
      expect([names(old), names(late)]).to eq([[], ['neu.txt']])

      timeline.call(before: between.second.position)
      expect([entry(old).size, names(old)]).to eq([1, ['alt.txt']])

      timeline.call(after: between.last.position)
      expect([entry(late).size, names(late)]).to eq([1, ['neu.txt']])

      timeline.call(after: between.last.position, live: 1)
      expect([entry(late).size, names(late)]).to eq([1, ['neu.txt']])

      as(reader).post organisation_conversation_posts_path(north, conversation),
                      params: { post: { body: 'Danke.' }, after: between.last.position }, headers: stream_headers
      expect(response).to have_http_status(:ok)
      expect([entry(late).size, names(late)]).to eq([1, ['neu.txt']])
    end

    it 'shows none of another conversation' do
      other = start_conversation(north, title: 'Zweite', to: [third])
      send_files(io_file('a', 'fremd.txt'), to: other)
      as(reader).open_page

      expect(response.body).not_to include('fremd.txt')
    end

    it 'reads the files of a page in a fixed number of statements, whichever answer brings them' do
      first = write(conversation, body: 'Anfang')
      last = -> { in_org(north) { conversation.conversation_posts.maximum(:position) } }
      answers = {
        page: -> { open_page },
        older: -> { get timeline_organisation_conversation_path(north, conversation, before: last.call + 1), headers: stream_headers },
        newer: -> { get timeline_organisation_conversation_path(north, conversation, after: first.position), headers: stream_headers },
        live: -> { get timeline_organisation_conversation_path(north, conversation, after: first.position, live: 1), headers: stream_headers },
        reply: lambda do
          post organisation_conversation_posts_path(north, conversation), params: { post: { body: 'Danke.' }, after: first.position },
                                                                          headers: stream_headers
        end
      }
      counted = lambda do
        answers.transform_values do |ask|
          ask.call
          statements = capture_sql { ask.call }.grep(/active_storage|conversation_post_files/).size
          expect(page.css('[data-conversation-file]')).to be_present
          statements
        end
      end
      as(reader)
      2.times { |n| send_files(io_file(png, "bild-#{n}.png", 'image/png')) }
      few = counted.call
      8.times { |n| send_files(io_file(png, "mehr-#{n}.png", 'image/png'), io_file('x', "mehr-#{n}.txt")) }

      expect(counted.call).to eq(few)
      expect(few.values).to all(be_between(3, 6))
    end
  end

  describe 'the translation' do
    let(:provider) { instance_double(Lalabase::Llm::OpenAiProvider, billing_credential: nil, provider_name: 'openai', api_base: nil) }
    let(:sent) { [] }

    before do
      north.update!(ai_enabled: true)
      allow_any_instance_of(Organisation).to receive(:has_valid_ai_configuration?).and_return(true)
      allow(Lalabase::Llm::Factory).to receive(:for_feature).with(:draft_translation, anything).and_return(provider)
      allow(Lalabase::Llm::UsageTracking).to receive(:record)
      allow(provider).to receive(:chat) do |**arguments|
        sent << arguments
        { content: 'Guten Tag', stop_reason: 'stop', model_used: 'small-model', token_usage: {} }
      end
    end

    it 'is offered for a text with files, not for files alone, and hands a provider no name' do
      foreign = 'Hello everybody, the delivery arrives on Tuesday and we will need some help with it.'
      mixed = send_files(io_file('a', 'secret-okapi.txt'), body: foreign)
      alone = send_files(io_file('b', 'the-delivery-arrives-on-tuesday.txt'))
      as(reader).open_page

      button = entry(mixed).at_css('[data-conversation-translate-target="link"]')
      expect(button).to be_present
      expect(entry(alone).at_css('[data-conversation-translate-target="link"]')).to be_nil

      post button['data-url'], params: { recipient: button['data-recipient'] }
      expect(response).to have_http_status(:ok)
      expect(sent.size).to eq(1)
      expect(sent.to_s).to include('delivery').and(satisfy { |text| !text.include?('okapi') })
    end
  end

  describe 'the lists' do
    # The last line of the conversation in the list of its organisation and in the one above.
    def last_lines(of = conversation)
      [organisation_conversations_path(of.organisation), all_conversations_path].map do |path|
        get path
        page.at_css("#conversation_row_#{of.id} [data-conversation-last]")&.text&.squish
      end
    end

    it 'say how many files a message without a text has, with who sent it' do
      send_files(io_file('a', 'geheim.txt'))
      as(reader)
      expect(last_lines).to eq(['Ada Autorin: 1 Datei'] * 2)

      send_files(io_file('a', 'geheim.txt'), io_file(png, 'geheim.png', 'image/png'))
      expect(last_lines).to eq(['Ada Autorin: 2 Dateien'] * 2)
      expect(response.body).not_to include('geheim')

      as(author, language: 'en')
      expect(last_lines).to eq(['You: 2 files'] * 2)
    end

    it 'show the text where there is one' do
      send_files(io_file('a', 'geheim.txt'), body: 'Hier die Liste.')
      as(reader)

      expect(last_lines).to eq(['Ada Autorin: Hier die Liste.'] * 2)
    end

    it 'say that files were taken back once none is left, and count those that are' do
      one = send_files(io_file('a', 'geheim.txt'))
      take_back(one, 1)
      as(reader)
      expect(last_lines).to eq(['Ada Autorin: Datei entfernt'] * 2)
      as(reader, language: 'en')
      expect(last_lines).to eq(['Ada Autorin: File removed'] * 2)

      three = send_files(io_file('a', 'x.txt'), io_file('b', 'y.txt'), io_file('c', 'z.txt'))
      take_back(three, 2)
      as(reader)
      expect(last_lines).to eq(['Ada Autorin: 1 Datei'] * 2)
      take_back(three, 1)
      expect(last_lines).to eq(['Ada Autorin: 3 Dateien entfernt'] * 2)
      as(reader, language: 'en')
      expect(last_lines).to eq(['Ada Autorin: 3 files removed'] * 2)
    end

    it 'have no line for a conversation without a message' do
      silent = in_org(north) do
        create(:conversation, creator: author, title: 'Leer').tap do |empty|
          [author, reader].each { |person| create(:conversation_participant, conversation: empty, user: person) }
        end
      end
      as(reader)

      expect(last_lines(silent)).to eq([nil, nil])
    end
  end
end
