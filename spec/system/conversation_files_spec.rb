# frozen_string_literal: true

require 'rails_helper'
require 'tmpdir'

# The files of a message in a real browser, through the server as it runs outside the
# tests (the file is streamed from a thread of its own).
#
# What the browser adds to the request specs of the page and of the two addresses:
# * a message with files that arrives in an open page brings them without a click, and
#   the pictures that were there are not fetched again;
# * a picture is decoded and fills its tile; a tile keeps its size before that;
# * a click on the picture opens the original in a tab of its own, the download hands
#   over the bytes that were sent;
# * the translation of a message takes the place of its text and leaves its files;
# * on a phone nothing is wider than the page, also with a name without a break;
# * every link is reached with the keyboard, in the order of the files.
# Every text, name and picture here is invented.
RSpec.describe 'The files of a message in the browser', :ci_guard, type: :system do
  include ConversationFiles

  let(:organisation) { create(:organisation, name: 'Nord GmbH', ai_enabled: true) }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser', language_preference: 'de') }
  let(:picture) { Vips::Image.black(900, 600).draw_rect([255], 100, 100, 300, 300, fill: true).write_to_buffer('.png') }
  let(:conversation) do
    Actors::StartConversation.call(organisation: organisation, current_user: ada,
                                   params: { title: 'Budget Nord', body: 'Guten Morgen Ben', recipient_ids: [ben.id] }).resource
  end

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    role = create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE)
    [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
    conversation
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def send_files(*files, body: '')
    result = Actors::PostToConversation.call(conversation: conversation, params: { body: body }, current_user: ada, files: files)
    result.success? ? result.resource : raise(result.errors.to_s)
  end

  def open_conversation(**query)
    sign_in ben
    visit organisation_conversation_path(organisation, conversation, **query)
    expect(page).to have_css('#conversation_posts [data-conversation-post]')
  end

  def files_of(post) = find("#files_conversation_post_#{post.id}")

  # The picture of a tile was fetched and decoded.
  def expect_drawn(post, count: 1)
    page.document.synchronize do
      widths = page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll('#files_conversation_post_#{post.id} img')).map((image) => image.naturalWidth)
      JS
      raise Capybara::ExpectationNotMet, "pictures are #{widths}" unless widths.size == count && widths.all?(&:positive?)
    end
  end

  # The pictures of files this page asked the server for, by address.
  def fetched
    page.evaluate_script(<<~JS).tally
      performance.getEntriesByType('resource').map((entry) => new URL(entry.name).pathname).filter((path) => path.endsWith('/preview'))
    JS
  end

  def preview_path(post)
    file = ConversationPostFile.find_by!(conversation_post_id: post.id, position: 1)
    preview_organisation_conversation_post_file_path(organisation, conversation, post, file)
  end

  it 'arrive in an open page without a click, and leave the pictures that were there alone' do
    first = send_files(io_file(picture, 'grundriss.png', 'image/png'))
    open_conversation
    wait_for_stimulus('[data-controller~="conversation-live"]', 'conversation-live')
    expect_drawn(first)
    expect(fetched).to eq(preview_path(first) => 1)

    second = send_files(io_file(picture, 'ansicht.png', 'image/png'), io_file('Zeile', 'notiz.txt'), body: 'Nachtrag')
    expect(page).to have_css("#files_conversation_post_#{second.id}", wait: 10)
    page.execute_script("document.querySelector('#files_conversation_post_#{second.id}').scrollIntoView()")
    expect_drawn(second)
    write = Actors::PostToConversation.call(conversation: conversation, params: { body: 'Ende' }, current_user: ada)
    expect(page).to have_css("#conversation_post_#{write.resource.id}", wait: 10)

    expect(fetched).to eq(preview_path(first) => 1, preview_path(second) => 1)
    expect(files_of(second).all('[data-conversation-file] bdi').map(&:text)).to eq(%w[ansicht.png notiz.txt])
  end

  it 'open in a tab of their own and are downloaded as they were sent' do
    post = send_files(io_file(picture, 'grundriss.png', 'image/png'), io_file('<b>Seite</b>', 'seite.html', 'text/html'))
    open_conversation
    expect_drawn(post)
    tile = files_of(post).find('[data-conversation-file="picture"]')
    box = tile.find('img').native.rect
    expect([box.width, box.height]).to eq([160, 128])

    original = window_opened_by { tile.find('a[target="_blank"]').click }
    within_window(original) do
      expect(page).to have_current_path(%r{/files/[\h-]+\z})
      expect(page.evaluate_script('document.images[0].naturalWidth')).to eq(900)
    end
    original.close

    Dir.mktmpdir do |directory|
      page.driver.browser.execute_cdp('Browser.setDownloadBehavior', behavior: 'allow', downloadPath: directory)
      tile.find('a[download]').click
      files_of(post).find('[data-conversation-file="row"] a[download]').click
      page.document.synchronize(10) do
        raise Capybara::ExpectationNotMet, 'not downloaded yet' unless Dir.children(directory).sort == %w[grundriss.png seite.html]
      end
      expect(File.binread(File.join(directory, 'grundriss.png'))).to eq(picture.b)
      expect(File.binread(File.join(directory, 'seite.html'))).to eq('<b>Seite</b>')
    ensure
      page.driver.browser.execute_cdp('Browser.setDownloadBehavior', behavior: 'default')
    end
    expect(page).to have_current_path(organisation_conversation_path(organisation, conversation), ignore_query: true)
  end

  it 'stay, once, while the text of their message is translated and back' do
    provider = instance_double(Lalabase::Llm::OpenAiProvider, billing_credential: nil, provider_name: 'openai', api_base: nil,
                                                              chat: { content: 'Hallo zusammen.', stop_reason: 'stop', model_used: 'small',
                                                                      token_usage: {} })
    allow_any_instance_of(Organisation).to receive(:has_valid_ai_configuration?).and_return(true)
    allow(Lalabase::Llm::Factory).to receive(:for_feature).with(:draft_translation, anything).and_return(provider)
    allow(Lalabase::Llm::UsageTracking).to receive(:record)
    post = send_files(io_file('a', 'plan.txt'), body: 'Hello everybody, the delivery arrives on Tuesday and we will need some help with it.')
    open_conversation
    wait_for_stimulus('[data-controller~="conversation-translate"]', 'conversation-translate')
    entry = find("#conversation_post_#{post.id}")
    entry.hover

    entry.find('[data-conversation-translate-target="link"]').click
    expect(entry).to have_text('Hallo zusammen.')
    expect(entry).to have_no_text('Hello everybody')
    expect(entry).to have_css('[data-conversation-file]', count: 1, text: 'plan.txt')

    entry.find('[data-conversation-translate-target="link"]').click
    expect(entry).to have_text('Hello everybody')
    expect(entry).to have_css('[data-conversation-file]', count: 1, text: 'plan.txt')
  end

  it 'are reached with the keyboard, each link in the order of the files' do
    post = send_files(io_file(picture, 'grundriss.png', 'image/png'), io_file('Zeile', 'notiz.txt'))
    open_conversation
    expect_drawn(post)
    links = files_of(post).all('a')
    page.execute_script('arguments[0].focus({ focusVisible: true })', links.first.native)

    reached = [page.evaluate_script('document.activeElement.ariaLabel')]
    (links.size - 1).times do
      page.driver.browser.action.send_keys(:tab).perform
      reached << page.evaluate_script('document.activeElement.ariaLabel')
    end
    expect(reached).to eq(['grundriss.png in einem neuen Tab öffnen', 'grundriss.png herunterladen', 'notiz.txt herunterladen'])
    expect(page.evaluate_script('getComputedStyle(document.activeElement).boxShadow')).not_to eq('none')
  end

  describe 'on a phone' do
    before do
      page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 360, height: 780, deviceScaleFactor: 1, mobile: true)
    end

    after { page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride') }

    it 'fit the page, whatever their names are' do
      post = send_files(io_file(picture, "#{'grundriss' * 12}.png", 'image/png'), io_file(picture, 'ansicht.png', 'image/png'),
                        io_file('Zeile', "#{'protokoll' * 15}.txt"), io_file('Zeile', 'notiz.txt'))
      open_conversation(viewport: 'mobile')
      expect(page).to have_css('.mobile-bottom-bar')
      page.execute_script("document.querySelector('#files_conversation_post_#{post.id}').scrollIntoView()")
      expect_drawn(post, count: 2)

      expect(page.evaluate_script('document.documentElement.scrollWidth')).to be <= 360
      rights = page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll('#files_conversation_post_#{post.id} *')).map((node) => node.getBoundingClientRect().right)
      JS
      expect(rights.max).to be <= 360
    end
  end
end
