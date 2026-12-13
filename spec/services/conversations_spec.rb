# frozen_string_literal: true

require 'rails_helper'

# What: the module of the conversations: the organisations a person may write in
#   (organisations_for), narrowed by the reach of a token, and the one door every
#   controller of the conversations of a token opens through.
# Why: conversations are on in every organisation; who reads one is the read rule
#   (Conversation.visible_to), and a token reads only where it reaches every project.
RSpec.describe Conversations, :ci_guard do
  describe '.organisations_for' do
    let(:alpha) { create(:organisation, name: 'Alpha Werkstatt') }
    let(:beta) { create(:organisation, name: 'Beta Werkstatt') }
    let(:gamma) { create(:organisation, name: 'Gamma Werkstatt') }
    let(:delta) { create(:organisation, name: 'Delta Werkstatt') }
    let(:user) { create(:user, organisation: alpha) }

    before do
      ActsAsTenant.with_tenant(beta) { create(:membership, user: user, organisation: beta) }
      ActsAsTenant.with_tenant(gamma) { create(:membership, user: user, organisation: gamma) }
      ActsAsTenant.with_tenant(delta) { create(:membership, user: user, organisation: delta, active: false) }
    end

    it 'lists every active organisation, by name' do
      expect(described_class.organisations_for(user).to_a).to eq([alpha, beta, gamma])
    end

    it 'lists none for nobody' do
      expect(described_class.organisations_for(nil).to_a).to eq([])
    end

    # The doors of a token hand in its reach (Api::V1::ConversationsController::Door,
    # Conversations::AcrossOrganisations): among the organisations above only those the
    # token reaches with every project, as a condition of the same statement.
    describe 'with the reach of a token (reach:)' do
      let(:project) { ActsAsTenant.with_tenant(gamma) { create(:project, organisation: gamma) } }

      def reach_of(by_organisation)
        PersonalAccessToken::Reach.new(project_ids_by_organisation: by_organisation)
      end

      it 'lists the organisations held with every project, not one held with one project, and loads no other' do
        reach = reach_of(alpha.id => nil, gamma.id => [project.id])
        found = nil

        loaded = organisation_ids_loaded { found = described_class.organisations_for(user, reach: reach).to_a }

        expect(found).to eq([alpha])
        expect(loaded).to eq([alpha.id])
      end

      it 'still asks the active membership inside the reach' do
        reach = reach_of(alpha.id => nil, beta.id => nil, gamma.id => nil, delta.id => nil)

        expect(described_class.organisations_for(user, reach: reach).to_a).to eq([alpha, beta, gamma])
      end

      it 'lists none for a reach that holds no organisation with every project' do
        [reach_of({}), reach_of(gamma.id => [project.id]), reach_of(gamma.id => [])].each do |reach|
          expect(described_class.organisations_for(user, reach: reach).to_a).to eq([])
          expect(described_class.organisations_for(nil, reach: reach).to_a).to eq([])
        end
      end

      it 'narrows nothing without a reach, as before' do
        expect(described_class.organisations_for(user, reach: nil).to_a).to eq([alpha, beta, gamma])
      end
    end
  end

  it 'says in its header how it is entered and that the read rule decides who reads' do
    header = Rails.root.join('app/services/conversations.rb').read.lines.take_while { |line| !line.start_with?('module ') }.join

    expect(header).to match(/^# Entry point: organisations_for$/)
    expect(header).to include('Conversation.visible_to')
  end

  # The two controllers of a token have no organisation in the address; they open a
  # conversation through their one door, which finds the organisation of the
  # conversation within the reach of the token
  # (spec/requests/api/v1/conversations_spec.rb, conversation_posts_spec.rb).
  # Including the door opens nothing by itself, so every action of the two is
  # held to go through it: with_conversation or the list's choice among the
  # organisations of the token (choice_and_listing, through chosen_organisations).
  # Since a token starts conversations (API 1.20.0) a third controller lists whom to
  # write to, and the list's controller starts one; both open the organisation of
  # the address through the door's with_conversation_organisation, one of the
  # organisations of the token (conversation_organisations). Since API 1.28.0 a
  # fourth reads the files of a message (the file and its small picture), each
  # action through with_conversation as well.
  it 'opens every controller of the conversations of a token through their door' do
    over_a_token = Rails.root.glob('app/controllers/api/v1/conversation*_controller.rb')

    expect(over_a_token.map { |path| path.relative_path_from(Rails.root).to_s }).to contain_exactly(
      'app/controllers/api/v1/conversations_controller.rb', 'app/controllers/api/v1/conversation_posts_controller.rb',
      'app/controllers/api/v1/conversation_recipients_controller.rb',
      'app/controllers/api/v1/conversation_post_files_controller.rb'
    )
    over_a_token.each do |path|
      source = path.read
      expect(source).to match(/^\s+include (?:ConversationsController::)?Door$/), path.to_s
      actions = source.split(/^      private$/).first.scan(/^      def (\w+)$(.*?)^      end$/m)
      # Every public method of the class is one the scan saw: an action spelled
      # another way (an endless method, a comment behind its name) is none it could miss.
      controller = "Api::V1::#{path.basename('.rb').to_s.camelize}".constantize
      expect(actions.map(&:first)).to match_array(controller.public_instance_methods(false).map(&:to_s)), path.to_s
      actions.each do |name, body|
        code = body.gsub(/^\s*#.*$/, '')
        expect(code).to match(/\bwith_conversation(?:_organisation)?\(|= choice_and_listing\(/), "#{path}##{name}"
      end
      next unless source.include?('def choice_and_listing')

      expect(source[/^      def choice_and_listing.*?^      end$/m].scan('chosen = chosen_organisations').size).to eq(2), path.to_s
    end

    door = Rails.root.join('app/controllers/api/v1/conversations_controller.rb').read[/^      module Door$.*?^      end$/m]
    # Both ways to an organisation take the reach of the token, where the organisations
    # are found: neither loads the owner's organisations and drops some afterwards.
    expect(door).to include('@conversation_organisations ||= Conversations.organisations_for(current_user, reach: current_token.reach).to_a')
    expect(door).to include('Conversations::Locate.call(user: current_user, id: id, reach: current_token.reach)')
    expect(door).to include('organisation = conversation_organisations.find { |candidate| candidate.id == wanted }')
    expect(door).not_to match(/\.(?:select|reject|filter|filter_map)\b/)
  end
end
