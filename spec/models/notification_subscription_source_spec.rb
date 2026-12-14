# frozen_string_literal: true

require 'rails_helper'

RSpec.describe NotificationSubscription, 'source' do
  let(:organisation) { create(:organisation) }
  let(:admin_role) { create(:admin_role, organisation: organisation) }
  let(:user) { create(:user) }
  let(:other_user) { create(:user) }
  let(:project) { create(:project, organisation: organisation) }
  let(:ticket) { create(:ticket, project: project, creator: create(:user)) }

  before do
    ActsAsTenant.current_tenant = organisation
    [user, other_user, ticket.creator].each do |u|
      create(:membership, user: u, organisation: organisation, role: admin_role, active: true)
    end
  end

  describe 'source validation' do
    it 'keeps every source written by ticket creation' do
      expect(described_class::SOURCES).to contain_exactly('creator', 'assignee', 'self', 'manual')
    end

    it 'accepts valid source values' do
      described_class::SOURCES.each do |source|
        sub = described_class.new(
          user: user, subscribable: ticket, organisation: organisation,
          mode: 'follow', source: source,
          subscribed_by: source == 'manual' ? other_user : nil
        )
        expect(sub).to be_valid, -> { "#{source}: #{sub.errors.full_messages.to_sentence}" }
      end
    end

    it 'rejects invalid source values' do
      sub = described_class.new(
        user: user, subscribable: ticket, organisation: organisation,
        mode: 'follow', source: 'invalid'
      )
      expect(sub).not_to be_valid
      expect(sub.errors.of_kind?(:source, :inclusion)).to be(true)
    end

    it 'allows nil source' do
      sub = described_class.new(
        user: user, subscribable: ticket, organisation: organisation,
        mode: 'follow', source: nil
      )
      sub.valid?
      expect(sub.errors[:source]).to be_empty
    end
  end

  describe 'subscribed_by validation for manual source' do
    it 'requires subscribed_by when source is manual' do
      sub = described_class.new(
        user: user, subscribable: ticket, organisation: organisation,
        mode: 'follow', source: 'manual', subscribed_by: nil
      )
      expect(sub).not_to be_valid
      expect(sub.errors.of_kind?(:subscribed_by, :blank)).to be(true)
    end

    it 'does not require subscribed_by for non-manual sources' do
      sub = described_class.new(
        user: user, subscribable: ticket, organisation: organisation,
        mode: 'follow', source: 'creator', subscribed_by: nil
      )
      sub.valid?
      expect(sub.errors[:subscribed_by]).to be_empty
    end
  end

  describe 'one subscription per person and item' do
    it 'defaults to follow when the insert omits mode and source' do
      described_class.insert!({ user_id: user.id, organisation_id: organisation.id,
                                subscribable_type: 'Ticket', subscribable_id: ticket.id })

      expect(described_class.find_by!(user: user, subscribable: ticket))
        .to have_attributes(mode: 'follow', source: nil, subscribed_by_id: nil)
    end

    it 'reports a duplicate on user_id even when mode and source differ' do
      described_class.create!(user: user, subscribable: ticket, mode: :mute, source: 'self')
      duplicate = described_class.new(user: user, subscribable: ticket, mode: :follow, source: 'manual', subscribed_by: other_user)

      expect(duplicate).not_to be_valid
      expect(duplicate.errors.of_kind?(:user_id, :taken)).to be(true)
    end

    it 'also rejects a duplicate in PostgreSQL when the write skips model validation' do
      described_class.create!(user: user, subscribable: ticket, mode: :mute)
      duplicate = described_class.new(user: user, subscribable: ticket, mode: :follow)

      expect do
        described_class.transaction(requires_new: true) { duplicate.save!(validate: false) }
      end.to raise_error(ActiveRecord::RecordNotUnique, /idx_subscription_uniqueness/)
    end

    it 'distinguishes different tickets and a project with the same UUID as a ticket' do
      same_id = create(:ticket, id: project.id, project: project, organisation: organisation, creator: ticket.creator)
      items = [ticket, same_id, project]

      items.each { |item| described_class.create!(user: user, subscribable: item, organisation: organisation) }

      expect(described_class.for_user(user).pluck(:subscribable_type, :subscribable_id))
        .to contain_exactly(['Ticket', ticket.id], ['Ticket', project.id], ['Project', project.id])
    end

    it 'deletes the manual subscription with its ticket and leaves the other ticket alone' do
      other_ticket = create(:ticket, project: project, organisation: organisation, creator: ticket.creator)
      removed = described_class.subscribe_other(user: user, item: ticket, subscribed_by: other_user)
      kept = described_class.create!(user: user, subscribable: other_ticket)

      expect { ticket.destroy! }.to change { described_class.exists?(removed.id) }.from(true).to(false)
      expect(described_class.exists?(kept.id)).to be(true)
    end

    it 'removes a manual subscription when the recipient is deleted' do
      subscription = described_class.subscribe_other(user: user, item: ticket, subscribed_by: other_user)

      expect { user.destroy! }.to change { described_class.exists?(subscription.id) }.from(true).to(false)
    end
  end

  describe '.add_followers' do
    let(:third_user) { create(:user).tap { |u| create(:membership, user: u, organisation: organisation, role: admin_role, active: true) } }

    def rows_of(item)
      described_class.where(subscribable: item).pluck(:user_id, :mode, :source, :subscribed_by_id)
    end

    it 'inserts manual follows for others and a self follow for the chooser, on this item and organisation' do
      added = described_class.add_followers(user_ids: [user.id, other_user.id], item: ticket, subscribed_by: other_user)

      expect(added).to contain_exactly(user.id, other_user.id)
      expect(rows_of(ticket)).to include([user.id, 'follow', 'manual', other_user.id], [other_user.id, 'follow', 'self', nil])
      expect(described_class.where(user_id: [user.id, other_user.id]).pluck(:organisation_id).uniq).to eq([organisation.id])
    end

    it 'keeps an existing mute and an existing creator row and returns only the users it added' do
      described_class.create!(user: user, subscribable: ticket, mode: :mute, source: 'self')
      creator_row = described_class.find_or_create_by!(user: ticket.creator, subscribable: ticket) { |s| s.source = 'creator' }

      added = described_class.add_followers(user_ids: [user.id, ticket.creator.id, third_user.id], item: ticket, subscribed_by: other_user)

      expect(added).to eq([third_user.id])
      expect(described_class.find_by!(user: user, subscribable: ticket)).to have_attributes(mode: 'mute', source: 'self', subscribed_by_id: nil)
      expect(creator_row.reload).to have_attributes(mode: 'follow', source: 'creator', subscribed_by_id: nil)
    end

    it 'sends no statement and returns nothing for an empty list' do
      ticket # created before counting
      statements = []
      callback = ->(*, payload) { statements << payload[:sql] unless payload[:name] == 'SCHEMA' }

      result = ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
        described_class.add_followers(user_ids: [], item: ticket, subscribed_by: other_user)
      end

      expect(result).to eq([])
      expect(statements).to be_empty
    end
  end

  describe '.system_subscribe with source' do
    it 'sets source when creating new subscription' do
      sub = described_class.system_subscribe(
        user: user, item: ticket, source: NotificationSubscription::SOURCE_CREATOR
      )
      expect(sub.source).to eq('creator')
    end

    it 'does not overwrite existing source' do
      described_class.system_subscribe(
        user: user, item: ticket, source: NotificationSubscription::SOURCE_CREATOR
      )
      sub = described_class.system_subscribe(
        user: user, item: ticket, source: NotificationSubscription::SOURCE_ASSIGNEE
      )
      expect(sub.source).to eq('creator')
    end

    it 'respects mute even with source' do
      described_class.create!(user: user, subscribable: ticket, mode: 'mute')
      sub = described_class.system_subscribe(
        user: user, item: ticket, source: NotificationSubscription::SOURCE_ASSIGNEE
      )
      expect(sub).to be_nil
    end
  end

  describe '.subscribe_other' do
    it 'creates a manual subscription' do
      sub = described_class.subscribe_other(
        user: other_user, item: ticket, subscribed_by: user
      )
      expect(sub).to be_persisted
      expect(sub.source).to eq('manual')
      expect(sub.subscribed_by).to eq(user)
      expect(sub.user).to eq(other_user)
      expect(sub.mode).to eq('follow')
    end

    it 'returns existing subscription if already following' do
      existing = described_class.system_subscribe(user: other_user, item: ticket)
      sub = described_class.subscribe_other(
        user: other_user, item: ticket, subscribed_by: user
      )
      expect(sub.id).to eq(existing.id)
    end

    it 'returns nil if user has muted' do
      described_class.create!(user: other_user, subscribable: ticket, mode: 'mute')
      sub = described_class.subscribe_other(
        user: other_user, item: ticket, subscribed_by: user
      )
      expect(sub).to be_nil
    end

    it 'is idempotent on race condition' do
      # First create
      described_class.subscribe_other(user: other_user, item: ticket, subscribed_by: user)
      # Second attempt should not raise
      expect do
        described_class.subscribe_other(user: other_user, item: ticket, subscribed_by: user)
      end.not_to raise_error
    end
  end

  describe 'auto_subscribe_creator sets source' do
    it 'creates subscription with creator source' do
      creator = create(:user)
      create(:membership, user: creator, organisation: organisation, role: admin_role, active: true)
      creator.notification_settings.update('auto_follow_created' => true)

      new_ticket = create(:ticket, project: project, creator: creator)

      sub = described_class.find_by(user: creator, subscribable: new_ticket)
      expect(sub).to be_present
      expect(sub.source).to eq('creator')
    end
  end

  describe 'auto_subscribe_assignee sets source' do
    it 'creates subscription with assignee source' do
      create(:ticket_assignment, user: other_user, ticket: ticket)

      sub = described_class.find_by(user: other_user, subscribable: ticket)
      expect(sub).to be_present
      expect(sub.source).to eq('assignee')
    end
  end

  describe '.toggle_for sets source on new self-subscribe' do
    it 'sets source to self' do
      sub = described_class.toggle_for(user: user, item: ticket)
      expect(sub.source).to eq('self')
    end
  end

  describe 'scopes' do
    it '.visible excludes muted subscriptions' do
      # Clear any auto-created subscriptions first
      described_class.where(subscribable: ticket).destroy_all

      described_class.create!(user: user, subscribable: ticket, mode: 'follow')
      described_class.create!(user: other_user, subscribable: ticket, mode: 'mute')

      visible = described_class.for_item(ticket).visible
      expect(visible.count).to eq(1)
      expect(visible.first.user).to eq(user)
    end

    it '.with_subscribers eager loads user and subscribed_by' do
      described_class.create!(user: user, subscribable: ticket, mode: 'follow')

      subs = described_class.for_item(ticket).with_subscribers
      expect(subs.first.association(:user)).to be_loaded
      expect(subs.first.association(:subscribed_by)).to be_loaded
    end
  end
end
