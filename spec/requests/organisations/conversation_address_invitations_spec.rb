# frozen_string_literal: true

require 'rails_helper'

# What:  the address form of the participants panel ("+ Person" in the head of a
#        conversation): POST /org/:organisation_id/conversations/:conversation_id/invitations
#        (Organisations::ConversationInvitationsController#create, Actors::InviteToConversation)
#        invites one address into a conversation that exists, as a guest of the organisation.
# Why:   an invitation makes a membership and mails an address nobody has confirmed, from a
#        page whose reader must never learn what account an address belongs to. Pinned:
#        * the form stands only for a participant whose role takes a seat, never in the demo;
#        * the answer is the same for every address, and nothing looks an account up by it;
#        * the person's own address, no address and a value that is no address are refused
#          with the reason at the form, the typed address kept, nothing written, no mail;
#        * whoever does not read the conversation gets the 404 of one that does not exist,
#          and nothing here answers 403;
#        * an address has one line in a conversation;
#        * the answer draws the panel, the waiting line and the notice of somebody left
#          alone into the opening that asked, never the reply field.
# How:   requests of signed-in people, the rows counted before and after, the mails read
#        from the test queue, the answers of the address table compared as text.
RSpec.describe 'Inviting an address from the participants panel', :ci_guard, type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:other_organisation) { create(:organisation, name: 'Suedhang AG') }
  let(:admin_role) { in_org { create(:admin_role, organisation: organisation) } }
  let(:member_role) { in_org { create(:role, organisation: organisation) } }
  let(:guest_role) { in_org { Role.guest_for(organisation) } }
  let(:project) { in_org { create(:project, organisation: organisation, name: 'Relaunch-Zebra') } }
  let(:other_project) { in_org { create(:project, organisation: organisation, name: 'Intern-Okapi') } }

  # Ben invites: he takes part and his role takes a seat. Ada takes part too. Gina reads
  # along as a guest.
  let(:ben) { person('Ben', 'Leser', member_role, projects: [project]) }
  let(:ada) { person('Ada', 'Autorin', member_role, projects: [project]) }
  let(:gina) { person('Gina', 'Gast', guest_role) }
  let(:address) { 'gast.neu@example.com' }
  let(:token) { 'c3' * 16 }
  let(:conversation) { conversation_of(ben, ada, gina) }
  let(:panel_texts) { 'views.organisations.conversation_participants.panel' }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    allow(Conversations::LiveSignal).to receive(:call)
    Prosopite.pause # the layout's render path repeats reads that are not this door's
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org = organisation, &) = ActsAsTenant.with_tenant(org, &)

  def person(first_name, last_name, role, projects: [], organisation: self.organisation, **attributes)
    user = create(:user, first_name: first_name, last_name: last_name, **attributes)
    in_org(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: true)
      projects.each do |each_project|
        create(:project_permission, user: user, project: each_project, tickets_access: 'read_write')
      end
    end
    user
  end

  def conversation_of(creator, *others, **attributes)
    in_org do
      create(:conversation, organisation: organisation, creator: creator, title: 'Budget-Giraffe', **attributes).tap do |made|
        [creator, *others].each { |user| create(:conversation_participant, conversation: made, user: user) }
        create(:conversation_post, conversation: made, user: creator, body: 'Das Angebot steht bei viertausend.')
      end
    end
  end

  # A row of `into` that waits for `email`, sent `sent_at` by `by`.
  def waiting_row(sent_at:, email: address, by: ben, into: conversation)
    in_org do
      invitation = create(:invitation, organisation: organisation, email: email, inviter: by, conversation_only: true,
                                       role: guest_role, sent_at: sent_at)
      create(:conversation_invitation, conversation: into, invitation: invitation, added_by: by)
    end
  end

  def page = Nokogiri::HTML(response.body)
  def stream_headers = { 'Accept' => 'text/vnd.turbo-stream.html, text/html, application/xhtml+xml' }
  def html_headers = { 'Accept' => 'text/html, application/xhtml+xml' }
  def opening(of = conversation) = "[data-conversation-id='#{of.id}'][data-conversation-view='#{token}']"
  def streams = page.css('turbo-stream')
  def stream_targets = streams.map { |stream| stream['targets'] }

  # What an answer drew into the target that ends with `id`, as a document of its own.
  def drawn(id)
    stream = streams.find { |each| each['targets'].to_s.end_with?(" ##{id}") }
    stream && Nokogiri::HTML.fragment(stream.at_css('template').inner_html)
  end

  def invite(email = address, into: conversation, headers: stream_headers, **extra)
    post organisation_conversation_invitations_path(organisation, into),
         params: { invitation: { email: email }, conversation_view: token, **extra }, headers: headers
  end

  def invite_form(node = page) = node.at_css('form[data-conversation-invite-form]')
  def invite_field(node = page) = node.at_css('form[data-conversation-invite-form] input[name="invitation[email]"]')
  def invite_error(node = page) = node.at_css('[data-conversation-invite-error]')&.text&.squish
  def waiting_lines(node = page) = node.css('[data-conversation-waiting] li').map { |line| line.text.squish }
  def period_end(time, reader: ben) = I18n.l(time.in_time_zone(reader.time_zone), format: :short)

  def links_of(of = conversation) = in_org { ConversationInvitation.where(conversation_id: of.id).order(:created_at).to_a }
  def invitations_of(email) = in_org { Invitation.where(email: email).order(:created_at).to_a }

  def written
    in_org do
      { invitations: Invitation.count, links: ConversationInvitation.count, posts: ConversationPost.count,
        participants: ConversationParticipant.count, memberships: Membership.unscoped.count,
        notifications: Notification.unscoped.count, activities: Activity.unscoped.count,
        outbox: OutboxEvent.unscoped.count, seat_events: SeatEvent.count }
    end
  end

  def invitation_mails
    ActiveJob::Base.queue_adapter.enqueued_jobs.select { |job| job[:job] <= ActionMailer::MailDeliveryJob }
                   .map { |job| ActiveJob::Arguments.deserialize(job[:args]) }
                   .select { |arguments| arguments[0..1] == %w[InvitationMailer invite_email] }
                   .map { |arguments| arguments.last[:params] }
  end

  describe 'the address form of the panel' do
    def panel(headers: stream_headers, of: conversation)
      get new_organisation_conversation_participant_path(organisation, of, conversation_view: token), headers: headers
    end

    it 'stands in the panel of a participant whose role takes a seat, beside the form that adds a member' do
      sign_in ben
      panel

      form = invite_form
      expect(form['action']).to eq(organisation_conversation_invitations_path(organisation, conversation))
      expect(form['method']).to eq('post')
      expect(form.at_css('input[name="conversation_view"]')['value']).to eq(token)
      expect(form.ancestors('form')).to be_empty
      expect(form.css('form')).to be_empty
      field = invite_field
      expect(field.attributes.slice('type', 'autocomplete', 'maxlength', 'required').transform_values(&:value))
        .to eq('type' => 'email', 'autocomplete' => 'off', 'required' => 'required',
               'maxlength' => Conversations::GuestInvitation::MAX_ADDRESS_LENGTH.to_s)
      expect(field['value']).to be_nil
      expect(form.at_css("label[for='#{field['id']}']").text.squish).to eq(I18n.t("#{panel_texts}.invite_label"))
      expect(form.at_css("##{field['aria-describedby']}").text.squish).to eq(I18n.t("#{panel_texts}.invite_note"))
      expect(form.at_css('button[type="submit"]').text.squish).to eq(I18n.t("#{panel_texts}.invite"))
    end

    it 'stands wherever the panel is drawn: the stream, its own page, the page of the conversation and the lane' do
      sign_in ben

      { 'the stream' => -> { panel },
        'the page of the panel' => -> { panel(headers: html_headers) },
        'the page of the conversation' => -> { get organisation_conversation_path(organisation, conversation, people: 1) },
        'the lane' => lambda {
          get organisation_conversation_path(organisation, conversation, people: 1, frame: 'content'),
              headers: { 'Turbo-Frame' => 'inbox-detail' }
        } }.each do |where, request|
        request.call
        expect(response).to have_http_status(:ok), where
        expect(invite_form).to be_present, where
      end
    end

    it 'does not stand for a guest who reads along, and for nobody in the demo' do
      sign_in gina
      panel
      expect(page.at_css('[data-conversation-people-panel]')).to be_present
      expect(invite_form).to be_nil
      get organisation_conversation_path(organisation, conversation, people: 1)
      expect(invite_form).to be_nil

      allow(Lalabase::Demo).to receive(:enabled?).and_return(true)
      sign_in ben
      panel
      expect(page.at_css('[data-conversation-people-panel]')).to be_present
      expect(invite_form).to be_nil
    end

    it 'still stands where nobody is left to add' do
      everybody = conversation_of(ben, ada)
      sign_in ben
      panel(of: everybody)

      expect(page.at_css('[data-conversation-no-candidates]')).to be_present
      expect(page.at_css('[data-conversation-candidates]')).to be_nil
      expect(invite_form).to be_present
    end
  end

  describe 'inviting a new address' do
    before { sign_in ben }

    it 'makes one guest invitation for conversations, linked here by the inviter, and sends one mail' do
      conversation
      before = written

      freeze_time do
        invite(" Gast.Neu@Example.com\t")

        expect(response).to have_http_status(:ok)
        invitation = invitations_of(address).sole
        expect(invitation).to have_attributes(conversation_only: true, role_id: guest_role.id, inviter_id: ben.id,
                                              sent_at: Time.current, accepted_at: nil)
        expect(links_of.sole).to have_attributes(invitation_id: invitation.id, added_by_id: ben.id, sent_at: Time.current)
        expect(invitation_mails).to eq([{ invitation: invitation, inviter: ben }])
      end
      expect(written).to eq(before.merge(invitations: before[:invitations] + 1, links: before[:links] + 1))
    end

    it 'mails who invites and the organisation, and nothing of the conversation' do
      invite
      mail = Prosopite.pause { InvitationMailer.with(**invitation_mails.sole).invite_email }
      text = [mail.subject, mail.text_part&.body, mail.html_part&.body, mail.body].compact.join("\n")

      expect(mail.to).to eq([address])
      expect(text).to include('Ben Leser').and include('Nord GmbH')
      ['Budget-Giraffe', 'viertausend', 'Ada', 'Autorin', 'Gina', 'Relaunch-Zebra', conversation.id].each do |word|
        expect(text).not_to include(word)
      end
    end

    it 'draws the panel, the waiting line and the notice into the opening that asked, and nothing else' do
      ben.update!(timezone: 'Asia/Tokyo')

      freeze_time do
        invite

        expect(response.media_type).to eq('text/vnd.turbo-stream.html')
        expect(stream_targets).to eq(["#{opening} #conversation_people_panel",
                                      "#{opening} #waiting_conversation_#{conversation.id}",
                                      "#{opening} #alone_conversation_#{conversation.id}"])
        expect(streams.map { |stream| stream['action'] }).to eq(%w[update replace replace])
        # The reply field is no part of the answer: a draft in it stays.
        expect(response.body).not_to include('conversation_composer')
        expect(response.body).not_to include('conversation_reply')
        expect(response.headers).not_to have_key(ConversationHead::CHANGED_HEADER)

        panel = drawn('conversation_people_panel')
        expect(panel.at_css('[data-conversation-invited]').text.squish).to eq(I18n.t("#{panel_texts}.invited", address: address))
        expect(invite_field(panel)['value']).to be_nil
        expect(invite_error(panel)).to be_nil

        line = I18n.t('views.organisations.conversations.invitations.waiting',
                      address: address, until: period_end(Invitation::VALIDITY.from_now))
        expect(waiting_lines(drawn("waiting_conversation_#{conversation.id}"))).to eq([line])
        expect(line).to end_with(I18n.l(Invitation::VALIDITY.from_now.in_time_zone('Asia/Tokyo'), format: :short))

        # The page says the same line as the answer.
        get organisation_conversation_path(organisation, conversation)
        expect(waiting_lines).to eq([line])
      end
    end

    it 'leads back to the conversation without a script, with no address in the flash' do
      invite(headers: html_headers)

      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(organisation_conversation_path(organisation, conversation))
      expect(flash.to_hash.values.join(' ')).not_to include('example.com')
      expect(invitations_of(address).size).to eq(1)

      follow_redirect!
      expect(waiting_lines.sole).to include(address)
    end

    it 'shows everybody else whose invitation it is, never the address' do
      invite

      [ada, gina].each do |reader|
        sign_in reader
        get organisation_conversation_path(organisation, conversation)

        expect(waiting_lines.sole).to start_with(I18n.t('views.organisations.conversations.invitations.waiting_by',
                                                        name: 'Ben Leser', until: '').strip)
        expect(page.at_css('[data-conversation-waiting]').to_html).not_to include(address)
      end
    end

    it 'writes no post, no entry, no signal, no inbox row and no activity' do
      conversation
      posts = in_org { ConversationPost.where(conversation_id: conversation.id).pluck(:id, :system_event) }
      before = written.slice(:posts, :participants, :notifications, :activities, :outbox, :memberships, :seat_events)

      invite

      expect(written.slice(*before.keys)).to eq(before)
      expect(in_org { ConversationPost.where(conversation_id: conversation.id).pluck(:id, :system_event) }).to eq(posts)
      expect(Conversations::LiveSignal).not_to have_received(:call)
    end
  end

  describe 'somebody who is alone in the conversation' do
    let(:alone) { conversation_of(ben) }

    def reply(to)
      post organisation_conversation_posts_path(organisation, to),
           params: { post: { body: 'Noch eine Frage.' }, conversation_view: token }, headers: stream_headers
    end

    it 'is not alone any more once an address is invited: the notice goes and a reply is taken' do
      sign_in ben
      get organisation_conversation_path(organisation, alone)
      expect(page.at_css("turbo-frame#alone_conversation_#{alone.id}")['data-alone-state']).to eq('alone')
      expect(in_org { alone.state_for(ben) }).to eq('alone')
      reply(alone)
      expect(response).to have_http_status(:unprocessable_content)

      invite(into: alone)

      expect(response).to have_http_status(:ok)
      notice = drawn("alone_conversation_#{alone.id}").at_css('turbo-frame')
      expect(notice['data-alone-state']).to eq('open')
      expect(notice.at_css('[data-conversation-alone]')).to be_nil
      expect(in_org { Conversation.find(alone.id).state_for(ben) }).to eq('open')
      reply(alone)
      expect(response).to have_http_status(:ok)
    end
  end

  # The form must not tell what account an address belongs to. Six addresses, each into a
  # conversation of its own in the same state, at one moment: the answers are the same
  # text but for the address and the ids of rows.
  describe 'the same answer for every address' do
    let(:cleo) { person('Cleo', 'Verborgen', member_role, projects: [other_project], email_visibility: 'none') }
    let(:outside) { create(:user, email: 'konto.woanders@example.com') }
    let(:cases) do
      { 'an address nobody has' => 'niemand@example.com',
        'an account outside the organisation' => outside.email,
        'the address a member shows' => ada.email,
        'the login address a member hides' => cleo.email,
        'the address of a person who takes part' => gina.email,
        'an address another conversation invited' => 'schon.eingeladen@example.com' }
    end

    def normalised(text, email, of)
      text.gsub(email, ':address').gsub(of.id, ':conversation').gsub(/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/, ':id')
    end

    def recording_statements
      recorded = []
      subscriber = ActiveSupport::Notifications.subscribe('sql.active_record') do |*, payload|
        binds = payload[:type_casted_binds]
        recorded << [payload[:sql], Array(binds.respond_to?(:call) ? binds.call : binds)] unless payload[:name] == 'SCHEMA'
      end
      yield
      recorded
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    # A conversation of its own per address, made before the clock stands still: the
    # people of each stand in the order they came, and the six requests share one moment.
    def answers
      sign_in ben
      waiting_row(sent_at: 1.day.ago, email: 'schon.eingeladen@example.com', by: ada, into: conversation_of(ada))
      rooms = cases.transform_values { conversation_of(ben, ada, gina) }
      freeze_time { cases.to_h { |name, email| [name, answer_for(email, rooms.fetch(name))] } }
    end

    def answer_for(email, into)
      statements = recording_statements { invite(email, into: into) }
      answer = { status: response.status, body: normalised(response.body, email, into) }
      get organisation_conversation_path(organisation, into)
      answer.merge(line: waiting_lines.map { |line| line.sub(email, ':address') }, statements: statements,
                   people: in_org { ConversationParticipant.where(conversation_id: into.id).count },
                   rows: links_of(into).size)
    end

    it 'is one status and one body for all six, and nobody joins before accepting' do
      [cleo, outside]
      table = answers

      expect(table.values.map { |answer| answer[:status] }.uniq).to eq([200])
      expect(table.values.map { |answer| answer[:body] }.uniq.size).to eq(1), -> { table.transform_values { |a| a[:body] }.inspect }
      expect(table.values.map { |answer| answer[:line] }.uniq.size).to eq(1)
      expect(table.values.map { |answer| answer.slice(:people, :rows) }.uniq).to eq([{ people: 3, rows: 1 }])
      # One mail per new invitation; the address that had one gets none, and nothing shows it.
      expect(invitation_mails.map { |mail| mail[:invitation].email }).to match_array(cases.values - ['schon.eingeladen@example.com'])
      expect(in_org { Membership.find_by(user: cleo, organisation: organisation).role_id }).to eq(member_role.id)
    end

    it 'looks no account, no membership and no participant up by the address' do
      [cleo, outside]
      table = answers

      table.each do |name, answer|
        email = cases.fetch(name)
        by_address = answer[:statements].select { |sql, binds| sql.include?(email) || binds.any? { |bind| bind.to_s.include?(email) } }
                                        .map(&:first)
        account_lookups = by_address.grep(/"users"|"memberships"|"conversation_participants"|"people"/)
        expect(by_address).not_to be_empty, name
        expect(account_lookups).to be_empty, "#{name}: #{account_lookups.join("\n")}"
      end
    end
  end

  describe 'a refusal' do
    before { sign_in ben }

    # Nothing written, no mail, the reason at the form, what was typed still in the field.
    def expect_refused(typed, reason, kept: typed, **request)
      conversation
      before = written
      invite(typed, **request)

      expect(response).to have_http_status(:unprocessable_content)
      expect(written).to eq(before)
      expect(invitation_mails).to be_empty
      panel = request[:headers] == html_headers ? page : drawn('conversation_people_panel')
      expect(invite_error(panel)).to eq(I18n.t("services.actors.conversations.#{reason}"))
      expect(panel.at_css('[data-conversation-invited]')).to be_nil
      expect(invite_field(panel)&.[]('value')).to eq(kept)
    end

    it 'names the person\'s own login address and the address they show as their own' do
      ben.update!(email_visibility: 'contact', contact_email: 'ben.kontakt@example.com')

      [ben.email.upcase, 'Ben.Kontakt@example.com'].each { |own| expect_refused(own, :own_address) }
    end

    it 'asks for a full address where none was given' do
      expect_refused('', :invalid_invitation, kept: nil)
      expect_refused("  \t", :invalid_invitation, kept: nil)
    end

    it 'asks for a full address for a text that is none, and for one that is too long' do
      too_long = "#{'a' * Conversations::GuestInvitation::MAX_ADDRESS_LENGTH}@example.com"

      ['kein adresse', 'gast@example', too_long].each { |typed| expect_refused(typed, :invalid_invitation) }
    end

    # A NUL byte never reaches a statement: the answer is the one of a text that is no
    # address, not an error of the database.
    it 'asks for a full address for a text with a NUL byte in it' do
      conversation
      before = written

      invite("gast\u0000neu@example.com")

      expect(response).to have_http_status(:unprocessable_content)
      expect(invite_error(drawn('conversation_people_panel'))).to eq(I18n.t('services.actors.conversations.invalid_invitation'))
      expect(written).to eq(before)
      expect(invitation_mails).to be_empty
    end

    # A part of a hand-made form can name a charset of its own. The refusal draws what was
    # typed into the field again, as text the page can hold, whatever the part called it.
    describe 'a part of the form that names another charset' do
      def invite_in_charset(charset, bytes)
        body = "--grenze\r\nContent-Disposition: form-data; name=\"invitation[email]\"\r\n" \
               "Content-Type: text/plain; charset=#{charset}\r\n\r\n".b + bytes.b +
               "\r\n--grenze\r\nContent-Disposition: form-data; name=\"conversation_view\"\r\n\r\n#{token}\r\n--grenze--\r\n".b
        post organisation_conversation_invitations_path(organisation, conversation),
             params: body, headers: stream_headers.merge('CONTENT_TYPE' => 'multipart/form-data; boundary=grenze')
      end

      def expect_asked_for_a_full_address(kept:)
        expect(response).to have_http_status(:unprocessable_content)
        panel = drawn('conversation_people_panel')
        expect(invite_error(panel)).to eq(I18n.t('services.actors.conversations.invalid_invitation'))
        expect(invite_field(panel)['value']).to eq(kept)
      end

      it 'asks for a full address and draws what was typed as text' do
        conversation
        before = written

        invite_in_charset('ISO-8859-1', "j\xF6rg@example.com")

        expect_asked_for_a_full_address(kept: 'jörg@example.com')
        expect(written).to eq(before)
        expect(invitation_mails).to be_empty
      end

      # Ruby knows the charset and has nothing that converts it: the field starts empty.
      it 'asks for a full address and keeps nothing of a charset nothing converts' do
        conversation
        before = written

        invite_in_charset('EUC-TW', "\xA4\xA1@example.com")

        expect_asked_for_a_full_address(kept: nil)
        expect(written).to eq(before)
      end
    end

    it 'asks for a full address for a value that is no text, and for a form that names none' do
      expect_refused(%w[a@example.com b@example.com], :invalid_invitation, kept: nil)
      expect_refused({ 'first' => 'a@example.com' }, :invalid_invitation, kept: nil)

      conversation
      before = written
      post organisation_conversation_invitations_path(organisation, conversation),
           params: { invitation: 'a@example.com', conversation_view: token }, headers: stream_headers
      expect(response).to have_http_status(:unprocessable_content)
      post organisation_conversation_invitations_path(organisation, conversation),
           params: { conversation_view: token }, headers: stream_headers
      expect(response).to have_http_status(:unprocessable_content)
      expect(written).to eq(before)
    end

    it 'says that a custom role holds the name of the guest role' do
      solo = conversation_of(ben, ada)
      in_org { create(:role, organisation: organisation).update_column(:title, Role::GUEST_TITLE) }
      before = written

      invite(into: solo)

      expect(response).to have_http_status(:unprocessable_content)
      expect(invite_error(drawn('conversation_people_panel'))).to eq(I18n.t('services.actors.conversations.guest_role_taken'))
      expect(invite_field(drawn('conversation_people_panel'))['value']).to eq(address)
      expect(written).to eq(before)
      expect(invitation_mails).to be_empty
    end

    # The demo draws no form, so there is no field to keep an address in: the reason
    # stands in the panel.
    it 'says in the demo that invitations are not available, at the panel' do
      conversation
      before = written
      allow(Lalabase::Demo).to receive(:enabled?).and_return(true)

      invite

      expect(response).to have_http_status(:unprocessable_content)
      panel = drawn('conversation_people_panel')
      expect(invite_error(panel)).to eq(I18n.t('services.actors.conversations.invitations_unavailable',
                                               locale: Lalabase::Demo::LOCALE))
      expect(invite_form(panel)).to be_nil
      expect(written).to eq(before)
      expect(invitation_mails).to be_empty
    end

    it 'draws into the opening that asked, and leaves the list beside it alone' do
      invite('kein adresse')

      expect(stream_targets).to all(start_with("#{opening} #"))
      expect(response.body).not_to include('conversation_composer')
      expect(response.headers).not_to have_key(ConversationHead::CHANGED_HEADER)
    end

    it 'answers the page of the panel without a script: the reason, the typed address, no flash' do
      expect_refused('kein adresse', :invalid_invitation, headers: html_headers)

      expect(response.media_type).to eq('text/html')
      expect(page.at_css('[data-conversation-participants-page]')).to be_present
      expect(flash.to_hash).to be_empty
    end
  end

  describe 'who may not' do
    let(:dora) { person('Dora', 'Admin', admin_role) }
    let(:finn) { person('Finn', 'Projekt', member_role, projects: [project]) }
    let(:stranger) { person('Sven', 'Fremd', in_org(other_organisation) { create(:role, organisation: other_organisation) }, organisation: other_organisation) }
    let(:labelled) { conversation_of(ben, ada, gina, project: project) }

    # The answer of the door beside the answer the page of the conversation gives the same person.
    def answers_like_the_page(user, into: labelled)
      sign_in user
      get organisation_conversation_path(organisation, into)
      shown = [response.status, response.location]
      sign_in user # the page of a 404 signs the session of a request spec out
      invite(into: into)
      [[response.status, response.location], shown]
    end

    it 'answers the 404 of a conversation that does not exist to whoever does not take part, whatever right they hold' do
      [labelled, dora, finn]
      before = written

      { 'an account admin' => dora, 'a member with every right on the label' => finn }.each do |who, user|
        door, shown = answers_like_the_page(user)
        expect(door).to eq([404, nil]), who
        expect(door).to eq(shown), who
      end
      sign_in dora
      invite(into: Struct.new(:id).new(SecureRandom.uuid))
      expect(response).to have_http_status(:not_found)

      expect(written).to eq(before)
      expect(invitation_mails).to be_empty
    end

    it 'answers somebody from another organisation and a deactivated participant as every door of the conversation does' do
      labelled
      stranger
      in_org { Membership.find_by(user: ada).update!(active: false) }
      before = written

      { 'somebody from another organisation' => stranger, 'a deactivated participant' => ada }.each do |who, user|
        door, shown = answers_like_the_page(user)
        expect(door).to eq(shown), who
        expect(door.first).not_to eq(403), who
        expect(door.first).not_to eq(200), who
      end

      expect(written).to eq(before)
      expect(invitation_mails).to be_empty
    end

    it 'answers a guest who reads along with the 404, whatever they send, and writes nothing' do
      labelled
      before = written
      sign_in gina

      [address, '', gina.email, 'kein adresse'].product([stream_headers, html_headers]).each do |typed, headers|
        sign_in gina # the page of a 404 signs the session of a request spec out
        invite(typed, into: labelled, headers: headers)
        expect(response).to have_http_status(:not_found), typed.inspect
      end

      expect(written).to eq(before)
      expect(invitation_mails).to be_empty
    end

    it 'answers a member whose role takes no seat like the guest' do
      seatless_role = in_org { create(:role, organisation: organisation, billable: false) }
      reader = person('Rita', 'Leserin', seatless_role)
      in_org { create(:conversation_participant, conversation: labelled, user: reader) }
      before = written
      sign_in reader

      invite(into: labelled)

      expect(response).to have_http_status(:not_found)
      expect(written).to eq(before)
    end

    it 'sends somebody who is not signed in to the sign-in, and writes nothing' do
      labelled
      before = written

      invite(into: labelled)

      expect(response).to redirect_to(new_user_session_path)
      expect(written).to eq(before)
    end

    it 'answers 403 to nobody' do
      labelled
      answers = [dora, finn, stranger, gina, ben].flat_map do |user|
        [address, '', user.email].map do |typed|
          sign_in user # the page of a 404 signs the session of a request spec out
          invite(typed, into: labelled)
          [response.status, response.location]
        end
      end

      expect(answers.map(&:first)).not_to include(403)
      # Every one of them reached the door: none was sent to the sign-in.
      expect(answers.map(&:last)).not_to include(new_user_session_url)
    end
  end

  describe 'an address the conversation waits for already' do
    before { sign_in ben }

    it 'starts the period again while it runs: one line, no second mail' do
      row = waiting_row(sent_at: 1.day.ago)

      freeze_time do
        invite

        expect(response).to have_http_status(:ok)
        expect(links_of.sole).to have_attributes(id: row.id, sent_at: Time.current)
        line = I18n.t('views.organisations.conversations.invitations.waiting',
                      address: address, until: period_end(Invitation::VALIDITY.from_now))
        expect(waiting_lines(drawn("waiting_conversation_#{conversation.id}"))).to eq([line])
      end
      expect(invitations_of(address).size).to eq(1)
      expect(invitation_mails).to be_empty
    end

    it 'sends it again once its period ended, as "Erneut einladen" does: one line, not two' do
      row = waiting_row(sent_at: 4.days.ago)

      freeze_time do
        invite

        expect(response).to have_http_status(:ok)
        expect(links_of.sole).to have_attributes(id: row.id, sent_at: Time.current)
        expect(waiting_lines(drawn("waiting_conversation_#{conversation.id}")).size).to eq(1)
      end
      expect(invitations_of(address).size).to eq(1)
      expect(invitation_mails).to eq([{ invitation: row.invitation, inviter: ben }])
    end

    it 'leaves the address with the person who invited it first: the one who types it now is shown no address on the line' do
      { 'laeuft@example.com' => 1.day.ago, 'abgelaufen@example.com' => 4.days.ago }.each do |address, sent_at|
        into = conversation_of(ben, ada, gina)
        row = waiting_row(sent_at: sent_at, email: address, by: ada, into: into)

        invite(address, into: into)

        expect(response).to have_http_status(:ok)
        expect(links_of(into).sole).to have_attributes(id: row.id, added_by_id: ada.id)
        line = drawn("waiting_conversation_#{into.id}")
        expect(waiting_lines(line).sole).to start_with(I18n.t('views.organisations.conversations.invitations.waiting_by',
                                                              name: 'Ada Autorin', until: '').strip)
        expect(line.to_html).not_to include(address)
      end
    end
  end

  describe 'accepting an invitation sent through the panel' do
    let(:cleo) { person('Cleo', 'Verborgen', member_role, projects: [other_project], email_visibility: 'none') }

    def sign_up_with(invitation)
      sign_out :user
      post user_registration_path, params: {
        token: invitation.token,
        user: { first_name: 'Klara', last_name: 'Kundin', password: 'securePassword1!',
                password_confirmation: 'securePassword1!', terms_accepted: '1' }
      }.merge(bot_trap_params)
      User.find_by(email: invitation.normalized_email)
    end

    def entries = in_org { ConversationPost.where(conversation_id: conversation.id).where.not(system_event: nil).pluck(:system_event) }

    it 'brings a new account in as a guest who reads the whole history, and the line goes' do
      sign_in ben
      invite
      invitation = invitations_of(address).sole

      klara = sign_up_with(invitation)

      expect(in_org { conversation.visible_to?(klara) }).to be(true)
      expect(in_org { Membership.find_by(user: klara, organisation: organisation).role_id }).to eq(guest_role.id)
      expect(entries).to eq([ConversationPost::SystemEvents::INVITATION_ACCEPTED])
      sign_in klara
      get organisation_conversation_path(organisation, conversation)
      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Das Angebot steht bei viertausend.')
      expect(page.at_css('[data-conversation-waiting]')).to be_nil
    end

    it 'lets an active member accept and keep their role' do
      sign_in ben
      invite(cleo.email)
      invitation = invitations_of(cleo.email).sole
      sign_in cleo

      expect do
        patch organisation_accept_invitation_path(organisation_id: organisation.id),
              params: { invitation: { token: invitation.token, terms_accepted: '1' } }
      end.not_to change(SeatEvent, :count)

      expect(in_org { conversation.visible_to?(cleo) }).to be(true)
      expect(in_org { Membership.find_by(user: cleo, organisation: organisation).role_id }).to eq(member_role.id)
      expect(entries).to eq([ConversationPost::SystemEvents::INVITATION_ACCEPTED])
    end

    it 'brings nobody in once the period ended' do
      sign_in ben
      invite
      invitation = invitations_of(address).sole

      klara = travel(Invitation::VALIDITY + 1.hour) { sign_up_with(invitation) }

      expect(klara).to be_nil
      expect(in_org { ConversationParticipant.where(conversation_id: conversation.id).count }).to eq(3)
      expect(entries).to be_empty
    end
  end
end
