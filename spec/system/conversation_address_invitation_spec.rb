# frozen_string_literal: true

require 'rails_helper'

# What:  an e-mail address invited from the participants panel of a conversation
#        ("+ Person" in its head), with real clicks: on the page of the conversation
#        beside a second browser, in the lane beside the list, for somebody who is
#        alone in the conversation, and on a phone.
# Why:   the request specs pin what the answers hold. This pins what the page does with
#        them: the panel says who was invited and empties its field, the waiting line
#        appears where it stands, the address of the page stays, and the reply field is
#        never drawn again, so a draft in it stays. A refusal says why at the form and
#        keeps what was typed. Somebody who was alone can write again at once. The page
#        of another participant is told nothing; its next draw names who invited, never
#        the address.
# How:   Ben invites; his role takes a seat. Ada takes part and looks on from a browser
#        of her own.
RSpec.describe 'Inviting an address from the participants panel', type: :system do
  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:ben) { create(:user, first_name: 'Ben', last_name: 'Leser') }
  let(:ada) { create(:user, first_name: 'Ada', last_name: 'Autorin') }
  let(:address) { 'gast.neu@example.com' }
  let(:conversation) { conversation_of(ben, ada) }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [ben, ada].each { |user| create(:membership, user: user, organisation: organisation, role: member_role, active: true) }
    conversation
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def conversation_of(creator, *others)
    create(:conversation, organisation: organisation, creator: creator, title: 'Budget-Giraffe').tap do |made|
      [creator, *others].each { |user| create(:conversation_participant, conversation: made, user: user) }
      create(:conversation_post, conversation: made, user: creator, body: 'Das Angebot steht.')
    end
  end

  def panel_key(key, **) = I18n.t("views.organisations.conversation_participants.panel.#{key}", **)
  def line_key(key, **) = I18n.t("views.organisations.conversations.invitations.#{key}", **)
  def reply_field = find_field('conversation_reply', disabled: :all)
  def waiting_line = '[data-conversation-waiting] li'

  def open_conversation(user, of: conversation, **address)
    sign_in user
    visit organisation_conversation_path(organisation, of, **address)
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')
  end

  def invite_from_panel(typed = address)
    within('[data-conversation-people-panel]') do
      fill_in panel_key('invite_label'), with: typed
      click_on panel_key('invite'), exact: true
    end
  end

  # A picture for whoever reviews the change, only where a directory is named: a run
  # writes none by itself.
  def picture(name)
    directory = ENV['CONVERSATION_PICTURES'].presence or return

    page.execute_script('document.getAnimations().forEach((animation) => animation.finish())')
    page.driver.browser.save_screenshot(File.join(directory, "#{name}.png"))
  end

  it 'invites from the page, keeps the draft of the reply, and tells the other participant nothing but who invited' do
    Capybara.using_session(:ada) { open_conversation(ada) }
    open_conversation(ben)
    reply_field.set('Ein Entwurf, der bleibt')

    find('[data-conversation-add-person]').click
    within('[data-conversation-people-panel]') do
      expect(page).to have_field(panel_key('invite_label'), type: 'email')
      expect(page).to have_text(panel_key('invite_note'))
    end
    picture('panel-desk')

    # His own address first: the reason at the form, what he typed still in the field.
    invite_from_panel(ben.email)
    within('[data-conversation-people-panel]') do
      expect(page).to have_css('[data-conversation-invite-error]', text: I18n.t('services.actors.conversations.own_address'))
      expect(page).to have_field(panel_key('invite_label'), with: ben.email)
    end
    expect(page).to have_no_css(waiting_line)
    expect(reply_field.value).to eq('Ein Entwurf, der bleibt')
    picture('panel-desk-refused')

    invite_from_panel
    within('[data-conversation-people-panel]') do
      expect(page).to have_css('[data-conversation-invited]', text: panel_key('invited', address: address))
      expect(page).to have_field(panel_key('invite_label'), with: '')
      expect(page).to have_no_css('[data-conversation-invite-error]')
    end
    expect(page).to have_css(waiting_line, count: 1, text: line_key('waiting', address: address, until: '').strip)
    expect(page).to have_current_path(organisation_conversation_path(organisation, conversation))
    expect(reply_field.value).to eq('Ein Entwurf, der bleibt')
    expect(reply_field).not_to be_disabled
    expect(Invitation.where(email: address).count).to eq(1)
    expect(ConversationParticipant.where(conversation_id: conversation.id).count).to eq(2)
    picture('panel-desk-invited')

    # The same address again: still one line.
    invite_from_panel
    expect(page).to have_css('[data-conversation-invited]', text: panel_key('invited', address: address))
    expect(page).to have_css(waiting_line, count: 1)
    expect(Invitation.where(email: address).count).to eq(1)

    Capybara.using_session(:ada) do
      # Nothing was signalled: her open page shows no line and no entry.
      expect(page).to have_no_css(waiting_line)
      expect(page).to have_css('[data-conversation-post-body]', count: 1)

      visit organisation_conversation_path(organisation, conversation)
      expect(page).to have_css(waiting_line, count: 1, text: line_key('waiting_by', name: 'Ben Leser', until: '').strip)
      expect(page).to have_no_text(address)
    end
  end

  it 'invites from the lane beside the list, and the list stays' do
    sign_in ben
    visit organisation_conversations_path(organisation, conversation: conversation.id)
    wait_for_stimulus('[data-controller~="conversation-head"]', 'conversation-head')

    find('[data-conversation-add-person]').click
    invite_from_panel

    expect(page).to have_css('[data-conversation-invited]', text: panel_key('invited', address: address))
    expect(page).to have_css(waiting_line, count: 1, text: line_key('waiting', address: address, until: '').strip)
    expect(page).to have_css("#conversation_row_#{conversation.id}")
    expect(page).to have_current_path(organisation_conversations_path(organisation, conversation: conversation.id))
  end

  it 'opens the reply field of somebody who was alone, without a reload, with the draft that stood in it' do
    alone = conversation_of(ben)
    open_conversation(ben, of: alone)
    expect(page).to have_css('[data-conversation-alone]')
    expect(reply_field).to be_disabled
    # A draft from before the field was locked: nobody types into a locked field.
    page.execute_script('arguments[0].value = arguments[1]', reply_field.native, 'Entwurf von vorhin')

    within('[data-conversation-alone]') { click_on I18n.t('views.organisations.conversations.head.add_person_label') }
    invite_from_panel

    expect(page).to have_css(waiting_line, count: 1)
    expect(page).to have_no_css('[data-conversation-alone]')
    expect(page).to have_no_css('fieldset[data-conversation-head-target="field"][disabled]')
    expect(reply_field).not_to be_disabled
    expect(reply_field.value).to eq('Entwurf von vorhin')
    expect(page).to have_current_path(organisation_conversation_path(organisation, alone))

    reply_field.send_keys(', jetzt liest bald jemand mit', :enter)
    expect(page).to have_css('#conversation_posts [data-conversation-post-body]',
                             text: 'Entwurf von vorhin, jetzt liest bald jemand mit')
  end

  describe 'on a phone' do
    before do
      page.driver.browser.execute_cdp('Emulation.setDeviceMetricsOverride', width: 390, height: 844,
                                                                            deviceScaleFactor: 1, mobile: true)
    end

    # The browser outlives the example: without this every later spec runs on a phone.
    after do
      page.driver.browser.execute_cdp('Emulation.clearDeviceMetricsOverride')
      page.driver.browser.execute_cdp('Emulation.setTouchEmulationEnabled', enabled: false)
    end

    it 'has the form in the panel, inside the width of the screen, and invites' do
      open_conversation(ben, viewport: 'mobile')
      expect(page).to have_css('.mobile-bottom-bar')

      find('[data-conversation-add-person]').click
      within('[data-conversation-people-panel]') do
        expect(page).to have_field(panel_key('invite_label'), type: 'email')
      end
      form = page.evaluate_script(<<~JS)
        (() => {
          const box = document.querySelector('form[data-conversation-invite-form]').getBoundingClientRect()
          return { left: box.left, right: box.right, page: document.documentElement.scrollWidth, screen: window.innerWidth }
        })()
      JS
      expect(form['left']).to be >= 0
      expect(form['right']).to be <= form['screen']
      expect(form['page']).to be <= form['screen']
      picture('panel-phone')

      invite_from_panel

      expect(page).to have_css('[data-conversation-invited]', text: panel_key('invited', address: address))
      expect(page).to have_css(waiting_line, count: 1, text: line_key('waiting', address: address, until: '').strip)
      expect(Invitation.where(email: address).count).to eq(1)
      picture('panel-phone-invited')
    end
  end
end
