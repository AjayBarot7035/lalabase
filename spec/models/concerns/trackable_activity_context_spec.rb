# frozen_string_literal: true

require 'rails_helper'

# What: Trackable#activity_context (doc/ticket_bulk_edit_plan.md, D4).
# Type: model spec on Ticket.
# Why: the one generic hook of the bulk edit. The context lands in the
#   parameters of every activity the save creates, and a save without a
#   context is exactly today's save.
RSpec.describe 'Trackable#activity_context', :bulk_edit do
  let(:organisation) { create(:organisation) }
  let(:writer) { create(:user) }
  let(:project) { create(:project, organisation: organisation) }

  before do
    bulk_project_setup
    Current.user = writer
  end
  after do
    ActsAsTenant.current_tenant = nil
    Current.user = nil
  end

  it 'merges the context into every activity of the save' do
    ticket = bulk_ticket
    ticket.activity_context = { 'bulk_run_id' => 'run-1', 'skip_notifications' => true }

    ticket.update!(custom_attributes: { 'status' => 'wip' })

    activity = Activity.find_by(trackable: ticket, action: 'status_changed')
    expect(activity.parameters).to include('bulk_run_id' => 'run-1', 'skip_notifications' => true)
    expect(OutboxEvent.where(activity_id: activity.id)).not_to exist
  end

  it 'changes nothing without a context' do
    ticket = bulk_ticket

    ticket.update!(custom_attributes: { 'status' => 'wip' })

    activity = Activity.find_by(trackable: ticket, action: 'status_changed')
    expect(activity.parameters).to include('to_status' => 'wip', 'to_status_label' => { 'de' => 'in Arbeit', 'en' => 'in progress' })
    expect(activity.parameters.keys).not_to include('bulk_run_id', 'skip_notifications')
    expect(OutboxEvent.where(activity_id: activity.id)).to exist
  end

  describe '#status_change_parameters' do
    def ticket_with_status(labels)
      definition = build(:ticket_attribute_definition, project: project, name: 'status', field_type: 'select',
                                                       options: { 'allowed_values' => [{ 'value' => 'x', 'labels' => labels }] })
      bulk_ticket.tap { |ticket| allow(ticket).to receive(:attribute_definitions).and_return([definition]) }
    end

    it 'keeps the German and English labels only, without empty ones' do
      parameters = ticket_with_status('de' => 'Ix', 'en' => '', 'fr' => 'Iks').status_change_parameters('a', 'x')
      expect(parameters).to eq(from_status: 'a', to_status: 'x', to_status_label: { 'de' => 'Ix' })
    end

    it 'adds no label for an unknown option, an option without labels or no new status' do
      ticket = ticket_with_status('de' => 'Ix')
      expect(ticket.status_change_parameters('a', 'other')).to eq(from_status: 'a', to_status: 'other')
      expect(ticket.status_change_parameters('x', nil)).to eq(from_status: 'x', to_status: nil)
      expect(ticket_with_status(nil).status_change_parameters('a', 'x')).not_to have_key(:to_status_label)
    end
  end
end
