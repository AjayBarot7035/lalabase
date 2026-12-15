# frozen_string_literal: true

require 'rails_helper'

# Local, routable destinations survive account navigation. The cookie holds
# only short paths, while the first page can link to the full filtered URL.
RSpec.describe 'The way back out of the account area', :ci_guard, type: :request do
  let(:user) { create(:user) }
  let(:north) { create(:organisation, name: 'Nord GmbH') }
  let(:south) { create(:organisation, name: 'Sued AG') }
  let(:host) { 'http://www.example.com' }

  before do
    [north, south].each do |org|
      ActsAsTenant.with_tenant(org) do
        create(:membership, user: user, organisation: org, role: create(:admin_role, organisation: org), active: true)
      end
    end
    ActsAsTenant.current_tenant = nil
    sign_in user
  end

  def visit_account(path = edit_user_preferences_path, referer: nil, headers: {})
    headers = headers.merge('Referer' => referer) if referer
    get path, headers: headers
    expect(response).to have_http_status(:ok)
  end

  def back_link
    Nokogiri::HTML(response.body).at_css('[data-account-sidebar] a[data-account-return]')
  end

  def back_href
    back_link['href']
  end

  def home
    user_home_path_for(user)
  end

  def user_home_path_for(person)
    organisation_root_path(person.home_organisation)
  end

  let(:north_projects) { "/org/#{north.id}/projects?view=board" }

  it 'leads to the page of an organisation the reader came from, with its query' do
    visit_account(referer: "#{host}#{north_projects}")
    expect(back_href).to eq(north_projects)
    expect(back_link.text.squish).to eq(I18n.t('navigation.account_return.projects'))
    expect(back_link['data-account-return-entry']).to eq('true')
    expect(session[AccountReturn::SESSION_KEY]).to eq(north_projects)
  end

  it 'leads to the cockpit when the reader came from there' do
    visit_account(referer: "#{host}#{select_organisation_path}")
    expect(back_href).to eq(select_organisation_path)
  end

  it 'leads to the narrowed inbox above the organisations when the reader came from there' do
    narrowed = all_inboxes_path(org: south.id)
    visit_account(referer: "#{host}#{narrowed}")
    expect(back_href).to eq(narrowed)
    expect(back_link.text.squish).to eq(I18n.t('navigation.account_return.inbox'))
  end

  it 'keeps the first way back while the reader moves on through the account' do
    visit_account(referer: "#{host}#{north_projects}")
    visit_account(edit_user_registration_path, referer: "#{host}#{edit_user_preferences_path}")
    expect(back_href).to eq(north_projects)
    expect(back_link['data-account-return-entry']).to be_nil
    visit_account(users_personal_access_tokens_path, referer: "#{host}#{edit_user_registration_path}")
    expect(back_href).to eq(north_projects)
  end

  it 'replaces an old way back when the account is entered again from elsewhere' do
    visit_account(referer: "#{host}#{north_projects}")
    visit_account(referer: "#{host}#{select_organisation_path}")
    expect(back_href).to eq(select_organisation_path)
  end

  it 'links to the full filtered page without keeping a long address in the cookie' do
    visit_account(referer: "#{host}#{select_organisation_path}")
    long = "#{north_projects}&q=#{'x' * ReturnPath::MAX_RETURN_PATH_BYTES}"
    visit_account(referer: "#{host}#{long}")
    expect(back_href).to eq(long)
    expect(session[AccountReturn::SESSION_KEY]).to be_nil
  end

  it 'distinguishes a project from its ticket list' do
    project = ActsAsTenant.with_tenant(north) { create(:project, organisation: north) }
    visit_account(referer: "#{host}#{organisation_project_path(north, project)}")
    expect(back_link.text.squish).to eq(I18n.t('navigation.account_return.project'))
    visit_account(referer: "#{host}#{organisation_project_tickets_path(north, project)}")
    expect(back_link.text.squish).to eq(I18n.t('navigation.account_return.tickets'))
  end

  describe 'return paths sharing the session cookie' do
    %i[management account].each do |first|
      it "keeps both maximum-length paths when #{first} is entered first" do
        base = "#{north_projects}&q="
        longest = base + ('x' * (ReturnPath::MAX_RETURN_PATH_BYTES - base.bytesize))
        visits = {
          management: -> { get organisation_memberships_path(north), headers: { 'Referer' => "#{host}#{longest}" } },
          account: -> { visit_account(referer: "#{host}#{longest}") }
        }
        [first, (visits.keys - [first]).first].each do |area|
          visits.fetch(area).call
          expect(response).to have_http_status(:ok)
        end

        # Read both values back from the browser cookie on a subsequent request.
        visit_account(edit_user_registration_path, referer: "#{host}#{edit_user_preferences_path}")
        expect(back_href).to eq(longest)
        expect(session[Organisations::ManagementReturn::SESSION_KEY]).to eq(longest)
      end
    end
  end

  describe 'rejected account forms' do
    {
      profile: { page: :edit_user_registration_path, target: :user_registration_path, method: :put,
                 params: { user: { first_name: 'Changed', current_password: 'wrong-password' } } },
      password: { page: :edit_user_registration_password_path, target: :user_registration_path, method: :put,
                  params: { account_tab: 'password', user: { password: 'new-password123', password_confirmation: 'new-password123',
                                                             current_password: 'wrong-password' } } },
      display: { page: :edit_user_registration_path, target: :user_registration_display_path, method: :patch,
                 params: { user: { email_visibility: 'contact', contact_email: 'invalid' } } }
    }.each do |name, form|
      it "keeps the original return after a rejected #{name} update and another account page" do
        page = public_send(form[:page])
        target = public_send(form[:target])
        visit_account(page, referer: "#{host}#{north_projects}")
        public_send(form[:method], target, params: form[:params], headers: { 'Referer' => "#{host}#{page}" })
        expect(response).to have_http_status(:unprocessable_content)
        expect(back_href).to eq(north_projects)

        visit_account(referer: "#{host}#{target}")
        expect(back_href).to eq(north_projects)
      end
    end
  end

  describe 'falls back to the reader home' do
    it 'on a direct visit without a referer' do
      visit_account
      expect(back_href).to eq(home)
      expect(back_link.text.squish).to eq(I18n.t('navigation.account_return.home'))
      expect(session[AccountReturn::SESSION_KEY]).to be_nil
    end

    # The entry mark tells the tab's script to drop what it kept from an earlier trip.
    it 'on a direct visit after an earlier way back, marked as an entry for the tab' do
      visit_account(referer: "#{host}#{north_projects}")
      visit_account
      expect(back_href).to eq(home)
      expect(back_link['data-account-return-entry']).to eq('true')
    end

    it 'for a path no GET route answers' do
      visit_account(referer: "#{host}/not-an-app-page")
      expect(back_href).to eq(home)
      expect(session[AccountReturn::SESSION_KEY]).to be_nil
    end

    it 'for a referer of a foreign host' do
      visit_account(referer: "https://elsewhere.example.com#{north_projects}")
      expect(back_href).to eq(home)
    end

    it 'for a referer whose path starts with two slashes' do
      visit_account(referer: "#{host}//elsewhere.example.com/org/#{north.id}")
      expect(back_href).to eq(home)
      expect(session[AccountReturn::SESSION_KEY]).to be_nil
    end

    it 'for a referer that is itself an account page' do
      visit_account(referer: "#{host}#{edit_user_registration_path}")
      expect(back_href).to eq(home)
    end

    it 'for a path just within the limit it still leads back' do
      base = "#{north_projects}&q="
      fitting = base + ('x' * (ReturnPath::MAX_RETURN_PATH_BYTES - base.bytesize))
      visit_account(referer: "#{host}#{fitting}")
      expect(back_href).to eq(fitting)
    end
  end

  # The one rule of what may be followed, shared with the management area.
  describe 'ReturnPath.path?' do
    it 'accepts a path of this host within the limit, and nothing else' do
      expect(ReturnPath.path?('/org/1/projects?view=board')).to be(true)
      expect(ReturnPath.path?("/#{'x' * (ReturnPath::MAX_RETURN_PATH_BYTES - 1)}")).to be(true)
      expect(ReturnPath.path?("/#{'x' * ReturnPath::MAX_RETURN_PATH_BYTES}")).to be(false)
      expect(ReturnPath.path?('//elsewhere.example.com/org/1')).to be(false)
      expect(ReturnPath.path?('https://elsewhere.example.com/org/1')).to be(false)
      expect(ReturnPath.path?('/\\elsewhere.example.com')).to be(false)
      expect(ReturnPath.path?("/\n/elsewhere.example.com")).to be(false)
      expect(ReturnPath.path?('org/1')).to be(false)
      expect(ReturnPath.path?(nil)).to be(false)
    end

    # The cookie limit counts bytes: 257 characters of two bytes each are over it.
    it 'measures the limit in bytes, not characters' do
      expect(ReturnPath.path?("/#{'ä' * 255}")).to be(true)
      expect(ReturnPath.path?("/#{'ä' * 256}")).to be(false)
    end

    it 'does not follow a stored value that is no path' do
      visit_account(referer: "#{host}#{north_projects}")
      # A value the session could only hold if the rule above had let it in.
      allow_any_instance_of(ActionDispatch::Request::Session).to receive(:[]).and_call_original
      allow_any_instance_of(ActionDispatch::Request::Session).to receive(:[]).with(AccountReturn::SESSION_KEY)
                                                                             .and_return('//elsewhere.example.com/x')
      get edit_user_preferences_path, headers: { 'Referer' => "#{host}#{edit_user_registration_path}" }
      expect(back_href).to eq(home)
    end
  end

  # The first page may link to a path too long for the cookie; the host rules stay the same.
  describe 'ReturnPath.local_path?' do
    it 'accepts a local path over the cookie limit' do
      long = "/#{'x' * ReturnPath::MAX_RETURN_PATH_BYTES}"
      expect(ReturnPath.local_path?(long)).to be(true)
      expect(ReturnPath.path?(long)).to be(false)
    end

    it 'rejects every control character up to the unit separator, and a backslash' do
      ["/a\x00b", "/a\tb", "/a\x1fb", '/a\\b'].each do |value|
        expect(ReturnPath.local_path?(value)).to be(false), "accepted #{value.inspect}"
      end
      expect(ReturnPath.local_path?('/a b~')).to be(true)
    end

    it 'rejects what is no local path' do
      ['//elsewhere.example.com', 'https://elsewhere.example.com/', 'org/1', '', nil, :'/org'].each do |value|
        expect(ReturnPath.local_path?(value)).to be(false), "accepted #{value.inspect}"
      end
    end
  end

  # One route lookup for the way back and its label.
  describe 'ReturnPath.route_of' do
    it 'names the Rails controller_name and action, ignoring the query' do
      expect(ReturnPath.route_of("#{north_projects}&q=x")).to eq(%w[projects index])
      expect(ReturnPath.route_of(edit_user_registration_path)).to eq(%w[registrations edit])
    end

    it 'asks the route of the given method' do
      expect(ReturnPath.route_of(user_registration_path, method: :put)).to eq(%w[registrations update])
      expect(ReturnPath.route_of(user_registration_path)).to be_nil
    end

    it 'answers nil for a path no route answers, and for nothing' do
      expect(ReturnPath.route_of('/not-an-app-page')).to be_nil
      expect(ReturnPath.route_of(nil)).to be_nil
    end
  end

  it 'keeps a path and never a host' do
    visit_account(referer: "#{host}#{north_projects}")
    stored = session[AccountReturn::SESSION_KEY]
    expect(stored).to start_with('/')
    expect(stored).not_to include('example.com', '//')
  end

  describe 'requests that are no page keep nothing' do
    before { visit_account(referer: "#{host}#{north_projects}") }

    it 'a frame load' do
      get edit_user_registration_path, headers: { 'Referer' => "#{host}#{select_organisation_path}", 'Turbo-Frame' => 'some_frame' }
      expect(session[AccountReturn::SESSION_KEY]).to eq(north_projects)
    end

    it 'a stream request' do
      get edit_user_registration_path, headers: { 'Referer' => "#{host}#{select_organisation_path}",
                                                  'Accept' => 'text/vnd.turbo-stream.html, text/html' }
      expect(session[AccountReturn::SESSION_KEY]).to eq(north_projects)
    end

    it 'a write' do
      patch user_preferences_path, params: { user_preferences: {} },
                                   headers: { 'Referer' => "#{host}#{select_organisation_path}" }
      expect(session[AccountReturn::SESSION_KEY]).to eq(north_projects)
    end
  end

  # The management area shares ReturnPath; a path below the organisation that no route
  # answers is no way out of it either (review PR 3 round 1).
  it 'keeps no way out of the management area for a path no route answers' do
    get organisation_memberships_path(north), headers: { 'Referer' => "#{host}/org/#{north.id}/gibt-es-nicht" }
    expect(response).to have_http_status(:ok)
    expect(session[Organisations::ManagementReturn::SESSION_KEY]).to be_nil
  end

  it 'leaves the way out of the management area alone' do
    get organisation_memberships_path(north), headers: { 'Referer' => "#{host}/org/#{north.id}/projects" }
    expect(session[Organisations::ManagementReturn::SESSION_KEY]).to eq("/org/#{north.id}/projects")
    visit_account(referer: "#{host}#{north_projects}")
    expect(session[Organisations::ManagementReturn::SESSION_KEY]).to eq("/org/#{north.id}/projects")
  end
end
