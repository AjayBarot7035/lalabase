# frozen_string_literal: true

require 'rails_helper'

# What:  the surfaces beside the two inbox lists that list or count the
#        notifications of one organisation (the briefing, the two
#        overview widgets), and those that count everything unread nord purpose
#        (the cockpit, the counts of a project).
# Why:   a message has a place of its own with a count of its own. A surface of the
#        notifications that still listed or counted its row said one number
#        where the inbox it links to shows another. The cockpit and the
#        switcher stand above the two places and keep counting both; a count of
#        one project never held a message, because a conversation names none.
# How:   one reader with three unread rows about tickets and one unread row
#        about a conversation, in two organisations.
RSpec.describe 'The surfaces of the notifications without the rows of conversations', :ci_guard, type: :component do
  let(:nord) { create(:organisation, name: 'Nord GmbH') }
  let(:sued) { create(:organisation, name: 'Sued GmbH') }
  let(:reader) { create(:user) }
  let(:author) { create(:user) }

  before do
    Prosopite.pause # the fixtures and the components repeat reads that are not this spec's
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def in_org(org, &) = ActsAsTenant.with_tenant(org, &)

  def mix_in(org)
    project = in_org(org) do
      create(:membership, user: reader, organisation: org, role: create(:admin_role, organisation: org), active: true)
      create(:project, organisation: org)
    end
    { project: project,
      tickets: unread_ticket_rows(recipient: reader, project: project, count: 3),
      conversation_row: unread_conversation_rows(organisation: org, recipient: reader, author: author).first.first }
  end

  def briefing(org) = Dashboard::DailyBriefing.new(user: reader, organisation: org)

  describe 'the briefing (Dashboard::DailyBriefing)' do
    it 'counts the notifications only, in every organisation' do
      mix_in(nord)
      mix_in(sued)

      counts = [nord, sued].map { |org| in_org(org) { briefing(org).unread_notifications_count } }

      expect(counts).to eq([3, 3])
    end

    it 'counts per project as before: a conversation names no project' do
      mixes = [nord, sued].map { |org| mix_in(org) }

      per_project = [nord, sued].zip(mixes).map do |org, mix|
        in_org(org) { briefing(org).projects_overview.to_h { |entry| [entry.project.id, entry.unread_count] } }
          .slice(mix[:project].id)
      end

      expect(per_project).to eq(mixes.map { |mix| { mix[:project].id => 3 } })
    end
  end

  describe 'the unread summary of the overview (Overview::UnreadSummaryComponent)' do
    it 'counts the notifications only, in every organisation' do
      mix_in(nord)
      mix_in(sued)

      counts = [nord, sued].map do |org|
        in_org(org) { Overview::UnreadSummaryComponent.new(organisation: org, user: reader, briefing: briefing(org)).send(:unread_count) }
      end

      expect(counts).to eq([3, 3])
    end
  end

  describe 'the latest notifications of the overview (Overview::RecentNotificationsComponent)' do
    def latest(org)
      in_org(org) do
        Overview::RecentNotificationsComponent.new(organisation: org, user: reader, briefing: briefing(org), limit: 10)
                                              .send(:notifications).map(&:id)
      end
    end

    it 'lists the notifications only, in every organisation' do
      nord_mix = mix_in(nord)
      sued_mix = mix_in(sued)

      expect(latest(nord)).to match_array(nord_mix[:tickets].map(&:id))
      expect(latest(sued)).to match_array(sued_mix[:tickets].map(&:id))
    end
  end

  # Above the two places of an organisation: everything unread, as before.
  describe 'the counts that stand above the two places' do
    it 'count both: the cockpit tiles, the inbox rule and the number of the switcher' do
      mix_in(nord)
      mix_in(sued)

      aggregate_failures do
        expect(Dashboard::CrossOrgActionSummary.new(user: reader, importance: 'all').unread_counts)
          .to eq(nord.id => 4, sued.id => 4)
        expect([nord, sued].map { |org| in_org(org) { reader.unread_notifications_count(org) } }).to eq([4, 4])
        expect(Notifications::UnreadSignals.counts_for(reader, except: nil)).to eq(nord.id => 4, sued.id => 4)
      end
    end
  end

  describe 'the counts of one project' do
    it 'are what they were: the card, the stat card and the dot in the sidebar' do
      mix = mix_in(nord)
      project = mix[:project]

      in_org(nord) do
        aggregate_failures do
          expect(Dashboard::NotificationsComponent.new(project: project, user: reader).send(:unread_count)).to eq(3)
          expect(Dashboard::StatsCardsComponent.new(project: project, user: reader).send(:compute_notifications)[:value]).to eq(3)
          expect(SidebarProjectGroupingService.new(reader, nord, projects: [project]).send(:unread_project_ids, [project]))
            .to eq(Set[project.id])
          expect(Notification.inbox_unread(reader, nord).count).to eq(4)
        end
      end
    end
  end
end
