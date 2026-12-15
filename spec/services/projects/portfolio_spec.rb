# frozen_string_literal: true

require 'rails_helper'

# What: Projects::Portfolio, the figures per project behind the overview's project table and the
#       projects page.
# Type: Service spec with real tickets. It asks what the reader itself decides: which projects
#       get a row, that each figure is the reader's own, and the order. What a figure counts is
#       pinned where its list is read (the rules of a Row, stale and entries, are asked at the end
#       of this file):
#         open / overdue and their links -> spec/requests/organisations/overview_projects_table_spec.rb
#         hours not billed               -> spec/requests/organisations/briefings_spec.rb
#         unread rows                    -> spec/components/notification_surfaces_without_conversation_rows_spec.rb,
#                                           spec/services/notifications/area_rights_spec.rb
RSpec.describe Projects::Portfolio do
  let(:organisation) { create(:organisation) }
  let(:reader) { create(:user) }
  let(:alpha) { new_project('Alpha') }
  let(:beta) { new_project('Beta') }
  let(:closed_to_reader) { new_project('Geheim') }

  before do
    ActsAsTenant.current_tenant = organisation
    # The set-up writes rows one by one; Prosopite is for the reader, not for the factories.
    Prosopite.pause do
      [alpha, beta, closed_to_reader].each { |project| status_field(project) }
      make_token_owner_a_member(reader, organisation, projects: [alpha, beta])
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def new_project(name)
    create(:project, organisation: organisation, name: name)
  end

  def status_field(project)
    allowed_values = [['Open', ['is_new']], ['Done', ['is_completed']]].map do |value, functions|
      { 'value' => value, 'labels' => { 'de' => value }, 'system_functions' => functions }
    end
    create(:ticket_attribute_definition, project: project, name: 'status', field_type: 'select', system: true,
                                         options: { 'allowed_values' => allowed_values })
  end

  def ticket(project, status, due_date: nil, updated_at: nil)
    Prosopite.pause do
      attributes = { 'status' => status, 'due_date' => due_date&.iso8601 }.compact
      create(:ticket, project: project, organisation: organisation, custom_attributes: attributes).tap do |created|
        created.update_columns(updated_at: updated_at) if updated_at
      end
    end
  end

  def portfolio(projects)
    described_class.call(user: reader, organisation: organisation, projects: projects)
  end

  def row_of(rows, project)
    rows.find { |row| row.project.id == project.id }
  end

  it 'has no row and reads nothing where no project is handed in' do
    expect(portfolio(Project.none)).to eq([])
  end

  it 'has one row per project it was handed, and none for another project of the organisation' do
    ticket(beta, 'Open')

    rows = portfolio(Project.where(id: [alpha.id, beta.id]))

    expect(rows.map { |row| row.project.name }).to eq(%w[Alpha Beta])
    expect(portfolio(Project.where(id: alpha.id)).map { |row| row.project.name }).to eq(%w[Alpha])
  end

  it 'counts the open and the overdue tickets of each project, and when the latest open one moved' do
    moved = 2.days.ago.change(usec: 0)
    ticket(alpha, 'Open', due_date: Date.current - 1, updated_at: moved)
    ticket(alpha, 'Open', updated_at: 5.days.ago)
    ticket(alpha, 'Done', due_date: Date.current - 9, updated_at: 1.hour.ago.change(usec: 0))
    ticket(beta, 'Done')

    rows = portfolio(Project.where(id: [alpha.id, beta.id]))

    expect(row_of(rows, alpha)).to have_attributes(open_count: 2, overdue_count: 1, open_moved_at: moved)
    # The last activity is the last change of ANY ticket: the done one moved an hour ago.
    expect(row_of(rows, alpha).last_activity_at).to be > moved
    expect(row_of(rows, beta)).to have_attributes(open_count: 0, overdue_count: 0, open_moved_at: nil)
  end

  it 'counts nothing in a project whose tickets the reader may not read, even when it is handed in' do
    ticket(closed_to_reader, 'Open', due_date: Date.current - 1)

    row = row_of(portfolio(Project.where(id: closed_to_reader.id)), closed_to_reader)

    expect(row).to have_attributes(open_count: 0, overdue_count: 0, last_activity_at: nil, unbilled_hours: 0.0, unread_count: 0)
  end

  # The order is each page's (DailyBriefing#projects_overview, Projects::Listing): the portfolio
  # keeps the one it was handed, so no page undoes an order it never asked for.
  it 'keeps the order of the projects it was handed' do
    ticket(beta, 'Open', due_date: Date.current - 1)

    rows = portfolio([beta, alpha])

    expect(rows.map { |row| row.project.name }).to eq(%w[Beta Alpha])
  end

  it 'names the status values that close a ticket in each project, for the links of the counts' do
    rows = portfolio(Project.where(id: [alpha.id, beta.id]))

    expect(row_of(rows, alpha).inactive_statuses).to eq(['Done'])
    expect(row_of(rows, beta).inactive_statuses).to eq(['Done'])
  end

  describe Projects::Portfolio::Row do
    include ActiveSupport::Testing::TimeHelpers

    def row(open: 0, unread: 0, unbilled: 0.0, last_activity_at: nil, open_moved_at: nil)
      described_class.new(project: alpha, open_count: open, overdue_count: 0, unbilled_hours: unbilled,
                          unread_count: unread, last_activity_at: last_activity_at,
                          open_moved_at: open_moved_at, inactive_statuses: [])
    end

    let(:stale_days) { Projects::Portfolio::STALE_DAYS }

    # Stale = open tickets AND none of them moved for STALE_DAYS days.
    describe '#stale?' do
      it 'is true for open tickets that did not move for longer than STALE_DAYS' do
        expect(row(open: 1, open_moved_at: (stale_days + 1).days.ago)).to be_stale
      end

      it 'is true although a closed ticket of the project moved since' do
        expect(row(open: 1, open_moved_at: (stale_days + 1).days.ago, last_activity_at: 1.day.ago)).to be_stale
      end

      it 'is false for open tickets that moved just inside STALE_DAYS' do
        expect(row(open: 1, open_moved_at: (stale_days - 1).days.ago)).not_to be_stale
      end

      # The boundary itself: exactly STALE_DAYS ago is not yet stale, a second more is.
      it 'turns stale only once the latest open ticket moved more than STALE_DAYS ago' do
        freeze_time do
          expect(row(open: 1, open_moved_at: stale_days.days.ago)).not_to be_stale
          expect(row(open: 1, open_moved_at: stale_days.days.ago - 1.second)).to be_stale
        end
      end

      it 'is true for open tickets of which none ever moved' do
        expect(row(open: 1, open_moved_at: nil)).to be_stale
      end

      it 'is false for a project without open tickets, however old its last activity' do
        expect(row(open: 0, last_activity_at: 1.year.ago)).not_to be_stale
      end
    end

    describe '#entries?' do
      it 'is true for an open ticket, an unread row or hours still to bill, each alone' do
        expect([row(open: 1), row(unread: 1), row(unbilled: 0.5)].map(&:entries?)).to eq([true, true, true])
      end

      it 'is false for a project with none of the three' do
        expect(row.entries?).to be false
      end
    end
  end
end
