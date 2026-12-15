# frozen_string_literal: true

require 'rails_helper'

# ProjectPolicy#create? asks the organisation the project is created in (the
# current tenant), and nothing else. Until 2026-12-15 it asked whether the
# person may create projects in ANY of their active organisations. That held
# only by accident: the role of another organisation is read through the
# tenant scope of Role and comes back as nil, unless the request already knew
# it. User#role_in_organisation keeps every role it read for the rest of the
# request, so once a role of organisation A was read under A's tenant, an
# account admin of A who is a viewer in B passed create? in B.
RSpec.describe ProjectPolicy, :ci_guard, type: :policy do
  let(:home) { create(:organisation) }
  let(:other) { create(:organisation) }
  let(:user) { create(:user) }

  def role_in(organisation, admin: false, create_projects: false)
    ActsAsTenant.with_tenant(organisation) do
      next create(:admin_role, organisation: organisation) if admin

      role = create(:role, organisation: organisation)
      create(:permission, role: role, category: 'projects', action: 'create_new_projects', allowed: true) if create_projects
      role
    end
  end

  def member_of(organisation, role, active: true)
    ActsAsTenant.with_tenant(organisation) do
      create(:membership, user: user, organisation: organisation, role: role, active: active)
    end
  end

  # The same user object, as in one request: what it read stays cached.
  def create_in(organisation)
    ActsAsTenant.with_tenant(organisation) { described_class.new(user, Project.new).create? }
  end

  def known_role_in(organisation)
    ActsAsTenant.with_tenant(organisation) { user.role_in_organisation(organisation) }
  end

  describe '#create?' do
    context 'with the admin role in one organisation and a viewer role in another' do
      before do
        member_of(home, role_in(home, admin: true))
        member_of(other, role_in(other))
      end

      it 'refuses in the other organisation' do
        expect(create_in(other)).to be false
      end

      it 'refuses in the other organisation once the request knows the admin role' do
        expect(known_role_in(home)).to be_account_admin

        expect(create_in(other)).to be false
      end

      it 'allows in the organisation it is admin of' do
        expect(create_in(home)).to be true
      end
    end

    context 'with the right to create projects in one organisation only' do
      before do
        member_of(home, role_in(home, create_projects: true))
        member_of(other, role_in(other))
      end

      it 'allows there' do
        expect(create_in(home)).to be true
      end

      it 'refuses in the other organisation once the request knows that right' do
        expect(known_role_in(home).has_permission?('projects', 'create_new_projects')).to be true

        expect(create_in(other)).to be false
      end
    end

    # Only create_new_projects opens the door: reading or changing every
    # project, or deleting one, is no right to create one.
    context 'with every other right of the projects category' do
      before do
        role = role_in(home)
        ActsAsTenant.with_tenant(home) do
          (Permission::CATEGORIES[:projects] - ['create_new_projects']).each do |action|
            create(:permission, role: role, category: 'projects', action: action, allowed: true)
          end
        end
        member_of(home, role)
      end

      it 'refuses' do
        expect(create_in(home)).to be false
      end
    end

    context 'with a deactivated membership that holds the right' do
      before do
        member_of(home, role_in(home, admin: true))
        member_of(other, role_in(other, create_projects: true), active: false)
      end

      it 'refuses there' do
        expect(create_in(other)).to be false
      end
    end

    it 'refuses without a current organisation' do
      member_of(home, role_in(home, admin: true))

      expect(described_class.new(user, Project).create?).to be false
    end
  end
end
