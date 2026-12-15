# frozen_string_literal: true

require 'rails_helper'

# What: Projects::TableRowComponent, the row of a project table (the overview's widget and the
#       projects page).
# Type: Component spec, rules only. The rendered row needs the route helpers of a request, so
#       its cells and links are read through real pages:
#       spec/requests/organisations/overview_projects_table_spec.rb (the widget) and
#       spec/requests/organisations/projects_list_spec.rb (the page). The rules of the figures
#       (stale, entries) are Projects::Portfolio::Row's: spec/services/projects/portfolio_spec.rb.
RSpec.describe Projects::TableRowComponent, type: :component do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:project) { create(:project, organisation: organisation) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def row(last_activity_at: nil)
    Projects::Portfolio::Row.new(project: project, open_count: 0, overdue_count: 0, unbilled_hours: 0.0,
                                 unread_count: 0, last_activity_at: last_activity_at, open_moved_at: nil,
                                 inactive_statuses: [])
  end

  def component(variant: :overview)
    described_class.new(row: row, organisation: organisation, user: user, variant: variant)
  end

  it 'knows the two places a row stands in, and refuses any other' do
    expect { component(variant: :overview) }.not_to raise_error
    expect { component(variant: :projects_page) }.not_to raise_error
    expect { component(variant: :sidebar) }.to raise_error(ArgumentError, /unknown variant/)
  end

  it 'has a padding for each place, which the heads of both tables read as well' do
    expect(described_class::CELL_PADDING.keys).to match_array(described_class::VARIANTS)
  end

  # The column of the hours: head and rows ask the same question.
  describe '.hours_column?' do
    it 'is true for a reader with time access in some project' do
      allow(Current).to receive(:area_access_anywhere?).with(user, organisation, :time_sessions, :read).and_return(true)

      expect(described_class.hours_column?(user: user, organisation: organisation)).to be true
    end

    it 'is false for a reader without time access anywhere' do
      allow(Current).to receive(:area_access_anywhere?).with(user, organisation, :time_sessions, :read).and_return(false)

      expect(described_class.hours_column?(user: user, organisation: organisation)).to be false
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
