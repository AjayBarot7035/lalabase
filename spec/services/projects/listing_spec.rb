# frozen_string_literal: true

require 'rails_helper'

# What: Projects::Listing, the list state of the projects page: which rows a search and a tab
#       leave, in which order, and what the address may say.
# Type: Service spec. The figures come from Projects::Portfolio (its own spec) and are handed in
#       here as rows, so each rule is asked alone. The page with real data:
#       spec/requests/organisations/projects_list_spec.rb.
RSpec.describe Projects::Listing do
  let(:organisation) { create(:organisation) }
  let(:user) { create(:user) }
  let(:alpha) { project('Alpha') }
  let(:beta) { project('Beta') }
  let(:gamma) { project('gamma Werk') }
  let(:rows) do
    [
      portfolio_row(alpha, open: 2, overdue: 0, unbilled: 4.0, last_activity_at: 3.days.ago),
      portfolio_row(beta, open: 0, overdue: 0, unbilled: 9.5, last_activity_at: 1.day.ago),
      portfolio_row(gamma, open: 5, overdue: 3, unbilled: 0.0, last_activity_at: nil)
    ]
  end

  before do
    ActsAsTenant.current_tenant = organisation
    allow(Projects::Portfolio).to receive(:call).and_return(rows)
  end

  after { ActsAsTenant.current_tenant = nil }

  def project(name)
    create(:project, organisation: organisation, name: name)
  end

  def portfolio_row(project, open:, overdue:, unbilled:, last_activity_at:)
    Projects::Portfolio::Row.new(project: project, open_count: open, overdue_count: overdue, unbilled_hours: unbilled,
                                 unread_count: 0, last_activity_at: last_activity_at,
                                 open_moved_at: last_activity_at, inactive_statuses: [])
  end

  def listing(params = {})
    described_class.new(user: user, organisation: organisation, projects: Project.none, params: params)
  end

  def names(params = {})
    listing(params).rows.map { |row| row.project.name }
  end

  def pin(project)
    user.sidebar_pins.pin_project!(organisation, project.id)
  end

  it 'reads the projects through Projects::Portfolio, with the relation it was handed' do
    relation = Project.where(id: alpha.id)

    described_class.new(user: user, organisation: organisation, projects: relation, params: {}).rows

    expect(Projects::Portfolio).to have_received(:call).with(user: user, organisation: organisation, projects: relation)
  end

  describe 'the default order' do
    it 'sorts by the last activity, newest first, a project without any last' do
      expect(names).to eq(['Beta', 'Alpha', 'gamma Werk'])
    end

    it 'puts the pinned projects first, each group by its last activity' do
      pin(gamma)
      pin(alpha)

      expect(names).to eq(['Alpha', 'gamma Werk', 'Beta'])
    end

    it 'says for every row whether the reader pinned it' do
      pin(beta)
      list = listing

      expect(list.rows.to_h { |row| [row.project.name, list.pinned?(row)] })
        .to eq('Alpha' => false, 'Beta' => true, 'gamma Werk' => false)
    end

    it 'does not count the pin of another organisation' do
      other = create(:organisation)
      user.sidebar_pins.pin_project!(other, alpha.id)
      list = listing

      expect(list.rows.map { |row| list.pinned?(row) }).to all(be(false))
      expect(names).to eq(['Beta', 'Alpha', 'gamma Werk'])
    end
  end

  describe 'a column asked for by name' do
    before { pin(beta) }

    it 'sorts all rows by the name, upper and lower case alike, pinned or not' do
      expect(names('sort' => 'name')).to eq(['Alpha', 'Beta', 'gamma Werk'])
    end

    it 'sorts by the open tickets, most first' do
      expect(names('sort' => 'open')).to eq(['gamma Werk', 'Alpha', 'Beta'])
    end

    it 'sorts by the overdue tickets, most first, then by name' do
      expect(names('sort' => 'overdue')).to eq(['gamma Werk', 'Alpha', 'Beta'])
    end

    it 'sorts by the hours not billed, most first' do
      expect(names('sort' => 'unbilled')).to eq(['Beta', 'Alpha', 'gamma Werk'])
    end

    it 'takes an unknown column for the default order' do
      expect(names('sort' => 'created_at; DROP TABLE projects')).to eq(names)
      expect(listing('sort' => 'nonsense').sort).to eq('activity')
    end
  end

  describe 'the search' do
    it 'narrows to the projects whose name holds the term, upper and lower case alike' do
      expect(names('q' => 'GAMMA')).to eq(['gamma Werk'])
      expect(names('q' => 'a', 'sort' => 'name')).to eq(['Alpha', 'Beta', 'gamma Werk'])
    end

    # Both sides are compared in lower case: a lower-case term finds a capitalised name, and a
    # capitalised term a lower-case one.
    it 'finds a capitalised name by a lower-case term, and the other way round' do
      expect(names('q' => 'alp')).to eq(['Alpha'])
      expect(names('q' => 'WERK')).to eq(['gamma Werk'])
    end

    it 'ignores blanks around the term and a term of blanks alone' do
      expect(names('q' => '  beta ')).to eq(['Beta'])
      expect(listing('q' => '   ').query).to be_nil
      expect(names('q' => '   ')).to eq(names)
    end

    it 'cuts a term at MAX_QUERY_LENGTH' do
      long = 'x' * (described_class::MAX_QUERY_LENGTH + 20)

      expect(listing('q' => long).query.length).to eq(described_class::MAX_QUERY_LENGTH)
    end

    it 'finds nothing for a term no name holds, and still knows there are projects' do
      empty = listing('q' => 'zzz')

      expect(empty.rows).to be_empty
      expect(empty.any_project?).to be true
    end
  end

  describe 'the tabs' do
    before { pin(beta) }

    it 'shows every project on "all"' do
      expect(names('show' => 'all').size).to eq(3)
      expect(listing.tab).to eq('all')
    end

    it 'shows the pinned projects on "pinned"' do
      expect(names('show' => 'pinned')).to eq(['Beta'])
    end

    it 'shows the projects with open tickets on "open"' do
      expect(names('show' => 'open')).to contain_exactly('Alpha', 'gamma Werk')
    end

    it 'takes an unknown tab for "all"' do
      expect(listing('show' => 'archived').tab).to eq('all')
    end

    it 'counts each tab under the search, whichever tab is shown' do
      expect(listing('show' => 'pinned').counts).to eq('all' => 3, 'pinned' => 1, 'open' => 2)
      expect(listing('q' => 'gamma', 'show' => 'pinned').counts).to eq('all' => 1, 'pinned' => 0, 'open' => 1)
    end
  end

  describe 'the state the address carries' do
    it 'is empty for the defaults' do
      expect(listing.state).to eq({})
      expect(listing('show' => 'all', 'sort' => 'activity', 'q' => '').state).to eq({})
    end

    it 'names what differs from the default, and nothing the list does not know' do
      state = listing('q' => ' beta ', 'show' => 'open', 'sort' => 'name', 'page' => '3', 'list' => 'projects').state

      expect(state).to eq('q' => 'beta', 'show' => 'open', 'sort' => 'name')
    end

    it 'reads a parameter only as text: a list or a hash is no value' do
      odd = listing('q' => ['beta'], 'show' => { 'x' => 'pinned' }, 'sort' => ['name'])

      expect(odd.state).to eq({})
      expect(odd.rows.size).to eq(3)
    end

    it 'reads the parameters of a request as well as a plain hash, with string or symbol keys' do
      params = ActionController::Parameters.new(q: 'beta', show: 'pinned')

      expect(listing(params).state).to eq('q' => 'beta', 'show' => 'pinned')
      expect(listing(q: 'beta', show: 'pinned').state).to eq('q' => 'beta', 'show' => 'pinned')
    end
  end

  # The addresses of the tabs, the column heads and "clear the search".
  describe '#state_for' do
    let(:searched) { listing('q' => 'beta', 'show' => 'open', 'sort' => 'name') }

    it 'changes one part and keeps the others' do
      expect(searched.state_for('sort' => 'overdue')).to eq('q' => 'beta', 'show' => 'open', 'sort' => 'overdue')
      expect(searched.state_for('show' => 'pinned')).to eq('q' => 'beta', 'show' => 'pinned', 'sort' => 'name')
    end

    it 'drops a part set to a default, so the plain list keeps the plain address' do
      expect(searched.state_for('show' => 'all', 'sort' => 'activity')).to eq('q' => 'beta')
    end

    it 'drops a part set to nil: the search cleared' do
      expect(searched.state_for('q' => nil)).to eq('show' => 'open', 'sort' => 'name')
    end

    it 'takes symbol keys as well' do
      expect(searched.state_for(sort: 'open')).to include('sort' => 'open')
    end

    it 'is the state itself without a change' do
      expect(searched.state_for).to eq(searched.state)
    end
  end

  it 'says that the reader sees no project when the portfolio is empty' do
    allow(Projects::Portfolio).to receive(:call).and_return([])

    expect(listing.any_project?).to be false
    expect(listing.counts).to eq('all' => 0, 'pinned' => 0, 'open' => 0)
  end
end
