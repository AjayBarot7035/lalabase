# frozen_string_literal: true

require 'rails_helper'

# The list state a member page carries in its links and forms: one panel at a
# time, and the history of an activity lane belongs to that lane alone.
RSpec.describe Organisations::MembershipsHelper, type: :helper do
  let(:organisation) { build_stubbed(:organisation) }

  before do
    org = organisation
    # Defined on the object rather than stubbed: a controller's helper method.
    helper.define_singleton_method(:current_organisation) { org }
  end

  def given(**values)
    allow(helper).to receive(:params).and_return(ActionController::Parameters.new(values))
  end

  describe '#membership_list_params' do
    it 'keeps the search, the sort and the whole history of an open activity lane, never a membership' do
      history = { page: '2', items: '10', category: 'auth', status: 'failed', action_type: 'login',
                  date_from: '2026-01-01', date_to: '2026-01-02' }
      given(q: 'a', sort: 'role', direction: 'desc', user_id: 'u', membership_id: 'm', other: 'x', **history)

      expect(helper.membership_list_params).to eq(q: 'a', sort: 'role', direction: 'desc', user_id: 'u', **history)
    end

    it 'keeps an open membership and nothing of an activity history' do
      given(q: 'a', membership_id: 'm', page: '2', items: '10', category: 'auth')

      expect(helper.membership_list_params).to eq(q: 'a', membership_id: 'm')
    end

    it 'drops empty values, so a form never sends them back' do
      given(q: '', sort: 'name', user_id: 'u', status: '', date_from: '')

      expect(helper.membership_list_params).to eq(sort: 'name', user_id: 'u')
    end
  end

  describe '#membership_panel_path' do
    it 'keeps only the search and the sort when it switches or closes a panel' do
      given(q: 'a', sort: 'role', direction: 'desc', user_id: 'u', page: '2', category: 'auth')

      expect(helper.membership_panel_path(membership_id: 'm'))
        .to eq(helper.organisation_memberships_path(organisation, q: 'a', sort: 'role', direction: 'desc', membership_id: 'm'))
      expect(helper.membership_panel_path)
        .to eq(helper.organisation_memberships_path(organisation, q: 'a', sort: 'role', direction: 'desc'))
    end
  end
end
