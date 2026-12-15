# frozen_string_literal: true

require 'rails_helper'

# What: Projects::TableRowComponent, the row of a project table (the overview's widget and the
#       projects page).
# Type: Component spec, rules only. The rendered row needs the route helpers of a request, so
#       its cells and links are read through real pages:
#       spec/requests/organisations/overview_projects_table_spec.rb (the widget) and
#       spec/requests/organisations/projects_list_spec.rb (the page).
RSpec.describe Projects::TableRowComponent, type: :component do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { create(:project, organisation: organisation) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def row(open: 0, last_activity_at: nil, open_moved_at: nil)
    { project: project, open_count: open, overdue_count: 0, unbilled_hours: 0.0,
      unread_count: 0, last_activity_at: last_activity_at, open_moved_at: open_moved_at }
  end

  def component(**)
    described_class.new(row: row(**), organisation: organisation, user: user, show_billing: false)
  end

  # Stale = open tickets AND none of them moved for STALE_DAYS days; a project without open tickets
  # is never stale, however old its last activity, and a closed ticket that moved does not count.
  describe '#stale?' do
    def stale?(**)
      component(**).send(:stale?)
    end

    it 'marks open tickets that did not move for longer than STALE_DAYS' do
      expect(stale?(open: 1, open_moved_at: (described_class::STALE_DAYS + 1).days.ago)).to be true
    end

    it 'marks open tickets whose project saw a closed ticket move since' do
      expect(stale?(open: 1, open_moved_at: (described_class::STALE_DAYS + 1).days.ago, last_activity_at: 1.day.ago))
        .to be true
    end

    it 'does not mark open tickets that moved just inside STALE_DAYS' do
      expect(stale?(open: 1, open_moved_at: (described_class::STALE_DAYS - 1).days.ago)).to be false
    end

    it 'does not mark a project without open tickets' do
      expect(stale?(open: 0, last_activity_at: 1.year.ago)).to be false
    end

    it 'marks open tickets of which none ever moved' do
      expect(stale?(open: 1, open_moved_at: nil)).to be true
    end
  end

  describe '.hours_text' do
    it 'writes the hours by the number format of the language' do
      expect(I18n.with_locale(:de) { described_class.hours_text(12.5) }).to eq('12,5 h')
      expect(I18n.with_locale(:en) { described_class.hours_text(12.5) }).to eq('12.5 h')
    end
  end

  # The date itself goes through ApplicationHelper#display_date, which needs a page: "the date of
  # the last activity" in spec/requests/organisations/projects_list_spec.rb.
  describe 'the date of the last activity' do
    it 'is the sign of an empty cell where no ticket ever changed' do
      expect(component.send(:last_activity_text)).to eq(described_class::EMPTY_SIGN)
    end
  end
end
