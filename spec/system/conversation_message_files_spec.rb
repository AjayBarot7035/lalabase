# frozen_string_literal: true

require 'rails_helper'

# What: files sent with a message, in the reply field of a conversation and in the form that
#   starts one (the "+" button, the list of what was chosen with a tile for a picture,
#   message_files_controller.js).
# Why: the selection lives in the page, not in the file input: it grows with every pick, a
#   drop and a paste, keeps its order, and has to survive an answer that refuses the message
#   (a reply's stream, the form in the lane of an organisation's list, the stream that puts
#   the form into the lane above the organisations) so that nobody picks the files again. It
#   must not survive what drops the draft (the lane closed with "yes") or travel to another
#   organisation when "In" changes. What reached the server is read from the database: the
#   page shows the files of a message only once their view exists.
# How: a real browser. Files are written into a directory of the example's own (processes of
#   one CI job share tmp/). A server refusal is made by lowering the size limit after the page
#   was drawn: the page still holds the old limit and sends, the server refuses.
RSpec.describe 'Files sent with a message', type: :system do
  let(:north) { create(:organisation, name: 'Nord GmbH') }
  let(:south) { create(:organisation, name: 'Suedhang AG') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:folder) { Pathname(Dir.mktmpdir('message-files')) }
  let(:conversation) do
    ActsAsTenant.with_tenant(north) do
      Actors::StartConversation.call(organisation: north, current_user: ben,
                                     params: { title: 'Budget Nord', body: 'Guten Morgen', recipient_ids: [ada.id] }).resource
    end
  end

  before do
    Prosopite.pause
    [north, south].each do |organisation|
      ActsAsTenant.with_tenant(organisation) do
        role = create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE)
        [ada, ben].each { |user| create(:membership, user: user, organisation: organisation, role: role, active: true) }
      end
    end
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    FileUtils.remove_entry(folder)
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def file(name, content = "Inhalt von #{name}")
    path = folder.join(name)
    path.write(content)
    path.to_s
  end

  def pick(*paths, scope: :post)
    find("input[name='#{scope}[files][]']", visible: :all).set(paths)
  end

  def chips(form = '#conversation_composer')
    within(form) { page.all('[data-message-file] span').map(&:text) }
  end

  def input_count(scope: :post)
    find("input[name='#{scope}[files][]']", visible: :all).evaluate_script('this.files.length')
  end

  def messages_of(author)
    ActsAsTenant.with_tenant(north) do
      ConversationPost.where(conversation_id: conversation.id, user_id: author.id).order(:position).to_a
    end
  end

  def stored(message)
    ActsAsTenant.with_tenant(Organisation.find(message.organisation_id)) do
      message.conversation_post_files.order(:position).map { |row| [row.file.filename.to_s, row.file.download] }
    end
  end

  def open_conversation(**query)
    sign_in ada
    visit organisation_conversation_path(north, conversation, **query)
    expect(page).to have_css('turbo-cable-stream-source[connected]', visible: :all)
    wait_for_stimulus('#conversation_composer form', 'message-files')
  end

  describe 'the reply field' do
    it 'grows the selection with every pick, takes one out by its cross, and sends what is left in order' do
      long = "<img src=x onerror=alert(1)> Angebot & ein sehr langer Name für einen Entwurf aus dem Frühjahr #{'x' * 40}.txt"
      open_conversation
      pick(file('eins.txt'), file(long))
      expect(chips).to eq(['eins.txt', long])
      pick(file('drei.txt', 'Drei'))
      expect(chips).to eq(['eins.txt', long, 'drei.txt'])
      # The name is text, not markup.
      expect(page).to have_no_css('#conversation_composer [data-message-file] img')
      # The input holds nothing between picks: a snapshot of the page carries no file.
      expect(input_count).to eq(0)

      find("[data-message-file] button[aria-label*='Angebot &']").click
      expect(chips).to eq(['eins.txt', 'drei.txt'])
      expect(page).to have_css("#conversation_composer [data-message-file] button[aria-label*='drei.txt']:focus")

      field = find_by_id('conversation_reply')
      field.set('Hier die Unterlagen')
      field.send_keys(:enter)

      expect(page).to have_css('[data-conversation-post-body]', text: 'Hier die Unterlagen', wait: 10)
      message = messages_of(ada).sole
      expect(stored(message)).to eq([['eins.txt', 'Inhalt von eins.txt'], %w[drei.txt Drei]])
      expect(chips).to eq([])
      expect(input_count).to eq(0)
    end

    it 'shows a chosen picture as a tile of itself, with the "+" inside the field, and gives its address back when it leaves' do
      open_conversation
      expect(page).to have_css('#conversation_composer .message-files-box > #conversation_reply + label i.bi-plus-lg', visible: :all)
      picture = folder.join('foto.png')
      FileUtils.cp(Rails.root.join('spec/fixtures/files/test_avatar.png'), picture)
      pick(picture.to_s, file('notiz.txt'))

      expect(chips).to eq(['foto.png', 'notiz.txt'])
      tile = find("#conversation_composer [data-message-file][title='foto.png'] img")
      expect(tile[:src]).to start_with('blob:')
      expect(page).to have_css('#conversation_composer [data-message-file] img', count: 1)
      # The picture has drawn: the browser read it from the page's own memory.
      expect(page).to have_css("#conversation_composer [data-message-file][title='foto.png'] img") { |img|
        img.evaluate_script('this.complete && this.naturalWidth > 0')
      }
      address = tile[:src]

      find("[data-message-file] button[aria-label*='foto.png']").click
      expect(chips).to eq(['notiz.txt'])
      gone = page.evaluate_async_script(<<~JS, address)
        const [address, done] = arguments
        fetch(address).then(() => done(false), () => done(true))
      JS
      expect(gone).to be(true)
    end

    it 'keeps the "+" clear of the text, and shows a picture that does not draw as the line with its name' do
      open_conversation
      # The "+" stands inside the field, left of where the text starts, between its top and bottom.
      clear = find_by_id('conversation_reply').evaluate_script(<<~JS)
        (() => {
          const field = this.getBoundingClientRect()
          const button = this.parentElement.querySelector('label').getBoundingClientRect()
          const textStart = field.left + parseFloat(getComputedStyle(this).paddingLeft)
          return button.left >= field.left && button.right <= textStart &&
                 button.top >= field.top && button.bottom <= field.bottom
        })()
      JS
      expect(clear).to be(true)

      pick(file('kaputt.png', 'kein Bild'))
      expect(page).to have_css('#conversation_composer [data-message-file] .bi-file-earmark + span', text: 'kaputt.png')
      expect(page).to have_no_css('#conversation_composer [data-message-file] img')
      expect(chips).to eq(['kaputt.png'])
    end

    it 'moves the "+" below the text once the text needs a second line, and back beside it for one line' do
      open_conversation
      field = find_by_id('conversation_reply')
      # beside: left of where the text starts; below: under the last line of the
      # text, which then starts at the field's own left edge.
      layout = lambda do
        field.evaluate_script(<<~JS)
          (() => {
            const style = getComputedStyle(this)
            const box = this.getBoundingClientRect()
            const plus = this.parentElement.querySelector('label').getBoundingClientRect()
            const textStart = box.left + parseFloat(style.paddingLeft)
            const textEnd = box.bottom - parseFloat(style.paddingBottom)
            const inside = plus.left >= box.left && plus.top >= box.top && plus.bottom <= box.bottom
            if (inside && plus.right <= textStart) return 'beside'
            if (inside && plus.top >= textEnd && textStart < plus.right) return 'below'
            return 'neither'
          })()
        JS
      end

      field.send_keys('Eine Zeile')
      expect(layout.call).to eq('beside')

      field.send_keys(%i[shift enter], 'Zweite Zeile')
      expect(page).to have_css('#conversation_composer .message-files-box--stacked')
      expect(layout.call).to eq('below')

      field.send_keys(:backspace) until field.value == 'Eine Zeile'
      expect(page).to have_no_css('#conversation_composer .message-files-box--stacked')
      expect(layout.call).to eq('beside')

      # A line too long for one row stacks as well, without a line break of its own.
      field.send_keys(' lang' * 60)
      expect(page).to have_css('#conversation_composer .message-files-box--stacked')
      expect(layout.call).to eq('below')
    end

    it 'sends files without text with Enter, and a second Enter while the first is under way sends nothing more' do
      open_conversation
      expect(page).to have_no_css('#conversation_composer button[type="submit"]', visible: true)
      pick(file('nur.txt'))
      expect(page).to have_css('#conversation_composer button[type="submit"]', visible: true)

      find_by_id('conversation_reply').send_keys(:enter, :enter)

      expect(page).to have_no_css('#conversation_composer [data-message-file]', wait: 10)
      expect(page).to have_css('#conversation_posts li[id^="conversation_post_"]', count: 2, wait: 10)
      message = messages_of(ada).sole
      expect(message.content.to_plain_text).to eq('')
      expect(stored(message)).to eq([['nur.txt', 'Inhalt von nur.txt']])
    end

    it 'takes files from a drop and from the clipboard into the same list, and leaves pasted text alone' do
      open_conversation
      pick(file('gewaehlt.txt'))
      page.execute_script(<<~JS)
        const form = document.querySelector('#conversation_composer form')
        const dropped = new DataTransfer()
        dropped.items.add(new File(['Abgelegt'], 'abgelegt.txt', { type: 'text/plain' }))
        form.dispatchEvent(new DragEvent('drop', { dataTransfer: dropped, bubbles: true, cancelable: true }))
        const pasted = new DataTransfer()
        pasted.items.add(new File(['Eingefuegt'], 'eingefuegt.png', { type: 'image/png' }))
        document.querySelector('#conversation_reply')
                .dispatchEvent(new ClipboardEvent('paste', { clipboardData: pasted, bubbles: true, cancelable: true }))
        const text = new DataTransfer()
        text.setData('text/plain', 'nur Text')
        text.items.add(new File(['Bild'], 'aus-text.png', { type: 'image/png' }))
        document.querySelector('#conversation_reply')
                .dispatchEvent(new ClipboardEvent('paste', { clipboardData: text, bubbles: true, cancelable: true }))
      JS
      expect(chips).to eq(['gewaehlt.txt', 'abgelegt.txt', 'eingefuegt.png'])

      find('#conversation_composer button[type="submit"]').click
      expect(page).to have_no_css('#conversation_composer [data-message-file]', wait: 10)
      expect(stored(messages_of(ada).sole)).to eq([['gewaehlt.txt', 'Inhalt von gewaehlt.txt'],
                                                   %w[abgelegt.txt Abgelegt], %w[eingefuegt.png Eingefuegt]])
    end

    it 'keeps text and files after a refusal, and the corrected reply is one message' do
      open_conversation
      picture = folder.join('bild.png')
      FileUtils.cp(Rails.root.join('spec/fixtures/files/test_avatar.png'), picture)
      pick(file('klein.txt', 'klein'), file('gross.txt', 'x' * 40), picture.to_s)
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)
      find_by_id('conversation_reply').set('Zwei Dateien')
      find('#conversation_composer button[type="submit"]').click

      expect(page).to have_css('#conversation-composer-error', wait: 10)
      expect(find_by_id('conversation_reply').value).to eq('Zwei Dateien')
      expect(chips).to eq(%w[klein.txt gross.txt bild.png])
      # The kept picture still draws: the form drawn anew gave its own address, and the one
      # that went gave back only its own.
      expect(page).to have_css("#conversation_composer [data-message-file][title='bild.png'] img") { |img|
        img.evaluate_script('this.complete && this.naturalWidth > 0')
      }
      find("[data-message-file] button[aria-label*='bild.png']").click
      # The files are still there: the line that asks to pick them again stays away.
      expect(page).to have_no_css('[data-message-files-reselect]', visible: true)
      expect(messages_of(ada)).to eq([])

      find("[data-message-file] button[aria-label*='gross.txt']").click
      find('#conversation_composer button[type="submit"]').click
      expect(page).to have_css('[data-conversation-post-body]', text: 'Zwei Dateien', wait: 10)
      expect(page).to have_no_css('#conversation-composer-error')
      expect(stored(messages_of(ada).sole)).to eq([%w[klein.txt klein]])
    end

    it 'sends with the button on a phone, where Enter is a new line' do
      page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                            deviceScaleFactor: 1, mobile: true)
      open_conversation(viewport: 'mobile')
      pick(file('telefon.txt'))
      field = find_by_id('conversation_reply')
      field.send_keys('Zeile', :enter)
      expect(field.value).to eq("Zeile\n")
      expect(messages_of(ada)).to eq([])

      find('#conversation_composer button[type="submit"]').click
      expect(page).to have_no_css('#conversation_composer [data-message-file]', wait: 10)
      expect(stored(messages_of(ada).sole)).to eq([['telefon.txt', 'Inhalt von telefon.txt']])
    ensure
      # The browser outlives the example: without this every later spec runs on a phone.
      page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
    end
  end

  describe 'the form that starts a conversation' do
    def started(organisation)
      ActsAsTenant.with_tenant(organisation) { Conversation.where(creator_id: ada.id).sole }
    end

    def first_post(organisation)
      ActsAsTenant.with_tenant(organisation) { started(organisation).conversation_posts.order(:position).first }
    end

    it 'keeps its files in the lane of the list after a refusal, and starts with what is left' do
      sign_in ada
      visit organisation_conversations_path(north, new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')
      wait_for_stimulus('#new_conversation_form', 'message-files')
      pick_person(ben)
      expect(page).to have_css('#new_conversation_form .message-files-box--stacked > #conversation_body.message-files-field + label ' \
                               "input[name='conversation[files][]']", visible: :all)
      pick(file('klein.txt', 'klein'), file('gross.txt', 'x' * 40), scope: :conversation)
      expect(chips('#new_conversation_form')).to eq(%w[klein.txt gross.txt])
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)
      find('#new_conversation_form button[type="submit"]').click

      expect(page).to have_css('#new_conversation_form [role="alert"]', wait: 10)
      expect(chips('#new_conversation_form')).to eq(%w[klein.txt gross.txt])
      expect(ActsAsTenant.with_tenant(north) { Conversation.where(creator_id: ada.id).count }).to eq(0)

      find("#new_conversation_form [data-message-file] button[aria-label*='gross.txt']").click
      find('#new_conversation_form button[type="submit"]').click
      expect(page).to have_no_css('#new_conversation_form', wait: 10)
      expect(stored(first_post(north))).to eq([%w[klein.txt klein]])
    end

    it 'keeps its files above the organisations after a refusal, and drops them when "In" moves to another organisation' do
      sign_in ada
      visit all_conversations_path(new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')
      wait_for_stimulus('#new_conversation_form', 'message-files')
      select 'Suedhang AG', from: 'conversation_in'
      pick_person(ben)
      pick(file('klein.txt', 'klein'), file('gross.txt', 'x' * 40), scope: :conversation)
      stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10)
      find('#new_conversation_form button[type="submit"]').click

      expect(page).to have_css('#new_conversation_form [role="alert"]', wait: 10)
      expect(chips('#new_conversation_form')).to eq(%w[klein.txt gross.txt])

      # Another organisation: the files were chosen for the first one and go, with a word.
      select 'Nord GmbH', from: 'conversation_in'
      expect(page).to have_css('#new_conversation_form [data-message-files-target="status"]',
                               text: I18n.t('views.organisations.conversations.files.moved'))
      expect(chips('#new_conversation_form')).to eq([])

      # Ben is a recipient in the north as well and stays chosen.
      expect(page).to have_css(people_field_chip(ben))
      pick(file('nord.txt', 'nord'), scope: :conversation)
      find('#new_conversation_form button[type="submit"]').click
      expect(page).to have_no_css('#new_conversation_form', wait: 10)
      expect(stored(first_post(north))).to eq([%w[nord.txt nord]])
      expect(ActsAsTenant.with_tenant(south) { Conversation.where(creator_id: ada.id).count }).to eq(0)
    end

    # "Yes" closes the lane, and the form with it; a form drawn later has a field of its own.
    it 'counts files as a draft: the lane asks before it closes, "no" keeps them and "yes" leaves none behind' do
      sign_in ada
      visit organisation_conversations_path(north, new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')
      wait_for_stimulus('#new_conversation_form', 'message-files')
      pick(file('entwurf.txt'), scope: :conversation)

      dismiss_confirm { find('body').send_keys(:escape) }
      expect(chips('#new_conversation_form')).to eq(['entwurf.txt'])

      accept_confirm { find('body').send_keys(:escape) }
      expect(page).to have_no_css('[data-message-file]')
      # Whatever form the page draws next (a list without conversations offers a new one)
      # holds no file of the dropped draft.
      held = page.evaluate_script(<<~JS)
        Array.from(document.querySelectorAll('[data-message-files-target="holder"]'))
             .map((holder) => (holder.messageFiles || []).length)
      JS
      expect(held).to all(eq(0))
      visit organisation_conversations_path(north, new: 'conversation')
      expect(page).to have_css('#ticket_pane #new_conversation_form')
      expect(chips('#new_conversation_form')).to eq([])
    end
  end
end
