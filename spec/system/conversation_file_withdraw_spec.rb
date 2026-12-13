# frozen_string_literal: true

require 'rails_helper'

# What: taking a file of one's own message back in the browser, with a second person who
#   has the conversation open (AttachmentsHelper#conversation_file_withdraw_link,
#   conversation_file_withdraw_controller.js, Organisations::ConversationPostFilesController#destroy).
# Why: the link asks first; "no" changes nothing, "yes" takes this one file and nothing else.
#   The answer redraws the files of that message in the page that asked, and only there: the
#   message, its text, its other files and a draft in the reply field stay. The other open
#   page is not told (no live signal) and keeps its tile until it is drawn again, but the
#   address of the file answers no bytes any more. With a mouse the link shows on the file;
#   on a touch screen it always shows.
# How: two browsers. The message is sent through the reply field, so the second page sees it
#   arrive by the live path first. Files are written into a directory of the example's own.
RSpec.describe 'Taking a file of a message back', type: :system do
  let(:north) { create(:organisation, name: 'Nord GmbH') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:folder) { Pathname(Dir.mktmpdir('withdraw-files')) }
  let(:conversation) do
    ActsAsTenant.with_tenant(north) do
      Actors::StartConversation.call(organisation: north, current_user: ben,
                                     params: { title: 'Budget Nord', body: 'Guten Morgen', recipient_ids: [ada.id] }).resource
    end
  end
  let(:question) { I18n.t('views.confirm.withdraw_conversation_file', name: 'notiz.txt') }

  before do
    Prosopite.pause
    ActsAsTenant.with_tenant(north) do
      role = create(:role, organisation: north, title: Role::ACCOUNT_ADMIN_TITLE)
      [ada, ben].each { |user| create(:membership, user: user, organisation: north, role: role, active: true) }
    end
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    FileUtils.remove_entry(folder)
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def file(name, content = "Inhalt von #{name}")
    folder.join(name).tap { |path| path.write(content) }.to_s
  end

  def open_conversation(person, **query)
    sign_in person
    visit organisation_conversation_path(north, conversation, **query)
    expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
    wait_for_stimulus('#conversation_composer form', 'message-files')
  end

  def send_files(*names, text: nil, shown: names.size)
    find_by_id('conversation_reply').set(text) if text
    find("input[name='post[files][]']", visible: :all).set(names.map { |name| file(name) })
    find('#conversation_composer button[type="submit"]').click
    expect(page).to have_css('[data-conversation-file]', count: shown, wait: 10)
  end

  def send_two_files = send_files('notiz.txt', 'zweite.txt')

  # Ada's message that carries notiz.txt.
  def message
    ActsAsTenant.with_tenant(north) do
      ConversationPost.where(conversation_id: conversation.id, user_id: ada.id).order(:position).last
    end
  end

  def stored_names
    ActsAsTenant.with_tenant(north) { message.conversation_post_files.order(:position).map { |row| row.file.filename.to_s } }
  end

  def counters = ActsAsTenant.with_tenant(north) { ConversationPost.where(id: message.id).pick(:files_count, :withdrawn_files_count) }

  def counters_of_first
    ActsAsTenant.with_tenant(north) do
      ConversationPost.where(conversation_id: conversation.id, user_id: ada.id).order(:position).first
                      .then { |post| [post.files_count, post.withdrawn_files_count] }
    end
  end

  # Found also at rest: a link hidden by its opacity counts as invisible to the driver.
  def withdraw_link(name) = find("a[data-conversation-file-withdraw][aria-label*='#{name}']", visible: :all)
  def opacity(element) = element.evaluate_script('getComputedStyle(this).opacity')

  # The status a fetch of this page gets for the address, without following a redirect.
  def status_of(address)
    page.evaluate_async_script(<<~JS, address)
      const [address, done] = arguments
      fetch(address, { redirect: "manual", cache: "no-store" }).then((answer) => done(answer.status), () => done(-1))
    JS
  end

  it 'asks, keeps the file on "no", takes it on "yes" in this page only, and closes its address for the other page' do
    Capybara.using_session(:ben) { open_conversation(ben) }
    open_conversation(ada)
    # A message of a file alone, then one with a text: both reach the other page by the live path.
    send_files('nur-datei.txt')
    send_files('notiz.txt', 'zweite.txt', text: 'Anbei die Unterlagen', shown: 3)
    address = find('[data-conversation-file]', text: 'notiz.txt').find('a[href*="/files/"]', match: :first)[:href]

    Capybara.using_session(:ben) do
      expect(page).to have_css('[data-conversation-file]', text: 'nur-datei.txt', wait: 10)
      expect(page).to have_css('[data-conversation-file]', text: 'notiz.txt', wait: 10)
      expect(page).to have_text('Anbei die Unterlagen')
      expect(page).to have_no_css('a[data-conversation-file-withdraw]')
    end

    # With a mouse the link shows on the file it belongs to.
    link = withdraw_link('notiz.txt')
    expect(opacity(link)).to eq('0')
    find('[data-conversation-file]', text: 'notiz.txt').hover
    expect(opacity(link)).to eq('1')

    field = find_by_id('conversation_reply')
    field.set('Ein Entwurf')
    page.execute_script("document.getElementById('conversation_post_#{message.id}').dataset.probe = 'kept'")

    dismiss_confirm(question) { withdraw_link('notiz.txt').click }
    expect(page).to have_css('[data-conversation-file]', count: 3)
    expect(counters).to eq([2, 0])

    accept_confirm(question) { withdraw_link('notiz.txt').click }
    expect(page).to have_css('[data-conversation-files-withdrawn]',
                             text: I18n.t('views.organisations.conversations.show.files.withdrawn', count: 1))
    expect(page).to have_css('[data-conversation-file]', count: 2)
    expect(page).to have_css('[data-conversation-file]', text: 'zweite.txt')
    expect(page).to have_no_text('notiz.txt')
    expect(page).to have_text('Anbei die Unterlagen')
    expect(stored_names).to eq(['zweite.txt'])
    expect(counters).to eq([1, 1])
    # Only the files of the message were drawn again: the message stands, the draft stays.
    expect(page).to have_css("#conversation_post_#{message.id}[data-probe='kept']")
    expect(find_by_id('conversation_reply').value).to eq('Ein Entwurf')
    expect(status_of(address)).to eq(404)

    Capybara.using_session(:ben) do
      # Not told: the tile stands until the page is drawn again, and the address is closed.
      expect(page).to have_css('[data-conversation-file]', text: 'notiz.txt')
      expect(status_of(address)).to eq(404)

      visit current_path
      expect(page).to have_css('[data-conversation-files-withdrawn]')
      expect(page).to have_css('[data-conversation-file]', count: 2)
      expect(page).to have_css('[data-conversation-file]', text: 'nur-datei.txt')
      expect(page).to have_no_text('notiz.txt')
    end
  end

  it 'reaches the link from the keyboard' do
    open_conversation(ada)
    send_two_files

    link = withdraw_link('notiz.txt')
    expect(opacity(link)).to eq('0')
    link.evaluate_script('this.focus()')
    expect(opacity(link)).to eq('1')
  end

  # The guard against a second DELETE runs in this environment (the controller is pinned
  # outside development): once a submission of its address starts, the link is busy and a
  # click asks nothing and sends nothing.
  it 'swallows a click while its own DELETE is on its way' do
    open_conversation(ada)
    send_two_files
    selector = "a[data-conversation-file-withdraw][aria-label*='notiz.txt']"
    wait_for_stimulus(selector, 'conversation-file-withdraw')

    page.execute_script(<<~JS, selector)
      const link = document.querySelector(arguments[0])
      const address = new URL(link.href)
      address.search = ""
      const form = document.createElement("form")
      form.action = address.href
      document.body.append(form)
      form.dispatchEvent(new CustomEvent("turbo:submit-start", { bubbles: true, detail: {} }))
    JS

    expect(page).to have_css("#{selector}[aria-disabled='true']", visible: :all)
    find(selector, visible: :all).click # no question opens: an unexpected one fails the next step
    expect(counters).to eq([2, 0])
    expect(page).to have_css('[data-conversation-file]', count: 2)
  end

  # Turbo stops a submission in flight before it asks the question of the next one: without
  # the guard, a click on the bin while a reply uploaded cancelled the reply, also on "no".
  it 'takes no click while a reply is on its way, and the reply arrives once and empties the field' do
    open_conversation(ada)
    send_two_files
    held = Queue.new
    allow_any_instance_of(Organisations::ConversationPostsController).to receive(:create).and_wrap_original do |original, *args|
      held.pop(timeout: 10)
      original.call(*args)
    end

    find_by_id('conversation_reply').set('Noch eine Datei')
    find("input[name='post[files][]']", visible: :all).set([file('dritte.txt')])
    find('#conversation_composer button[type="submit"]').click
    expect(page).to have_css('#conversation_composer form[aria-busy="true"]')

    withdraw_link('notiz.txt').click # no question opens: an unexpected one fails the next step
    expect(page).to have_css('#conversation_composer form[aria-busy="true"]')
    held << true

    expect(page).to have_no_css('#conversation_composer [data-message-file]', wait: 10)
    expect(find_by_id('conversation_reply').value).to eq('')
    replies = ActsAsTenant.with_tenant(north) { ConversationPost.where(conversation_id: conversation.id, user_id: ada.id).count }
    expect(replies).to eq(2)
    expect(page).to have_text('Noch eine Datei', count: 1)
    expect(counters_of_first).to eq([2, 0])
  end

  it 'leaves the page and its draft alone when the file was taken back elsewhere' do
    open_conversation(ada)
    send_two_files
    ActsAsTenant.with_tenant(north) do
      Actors::WithdrawConversationPostFile.call(file: message.conversation_post_files.order(:position).first, current_user: ada)
    end
    find_by_id('conversation_reply').set('Mein Entwurf')

    accept_confirm(question) { withdraw_link('notiz.txt').click }

    expect(page).to have_no_css("a[data-conversation-file-withdraw][aria-label*='notiz.txt']", visible: :all)
    expect(find_by_id('conversation_reply').value).to eq('Mein Entwurf')
    expect(page).to have_css("#conversation_post_#{message.id}")
    expect(counters).to eq([1, 1])
  end

  it 'shows the link on a phone without hovering and takes the file there too' do
    page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                          deviceScaleFactor: 1, mobile: true)
    page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: true, maxTouchPoints: 1)
    open_conversation(ada, viewport: 'mobile')
    send_two_files

    link = withdraw_link('notiz.txt')
    expect(opacity(link)).to eq('1')
    accept_confirm(question) { link.click }

    expect(page).to have_css('[data-conversation-files-withdrawn]')
    expect(page).to have_css('[data-conversation-file]', count: 1, text: 'zweite.txt')
    expect(stored_names).to eq(['zweite.txt'])
  ensure
    # The browser outlives the example: without this every later spec runs on a phone.
    page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
    page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: false)
  end
end
