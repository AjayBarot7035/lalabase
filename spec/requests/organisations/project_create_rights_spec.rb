# frozen_string_literal: true

require 'rails_helper'

# Whether somebody may create a project is a right in the organisation the
# project is created in, never in another one: the form, the POST and the "+"
# of the sidebar, for a person with different roles in two organisations.
# These requests refused before 2026-12-15 as well: none of them reads the
# role of the other organisation before the policy asks, so they guard the
# doors, not the fix. The fix itself, with the request-level role cache that
# made the old "any organisation" rule pass, is held by
# spec/policies/project_policy_create_spec.rb.
RSpec.describe 'Creating a project needs the right in that organisation', :ci_guard, type: :request do
  let(:home) { create(:organisation) }
  let(:other) { create(:organisation) }
  let(:user) { create(:user) }

  # A role of the organisation; with create_projects it grants the one
  # permission ProjectPolicy#create? asks for, without it it grants nothing.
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

  def project_count(organisation)
    ActsAsTenant.with_tenant(organisation) { Project.count }
  end

  def create_project_in(organisation)
    post organisation_projects_path(organisation),
         params: { project: { name: 'Neues Projekt' }, create_default_attributes: '0' }
  end

  def new_project_link?(organisation)
    response.body.include?(%(href="#{new_organisation_project_path(organisation_id: organisation.id)}"))
  end

  context 'with the admin role in one organisation and a viewer role in another' do
    before do
      member_of(home, role_in(home, admin: true))
      member_of(other, role_in(other))
      sign_in user
    end

    it 'does not create a project in the other organisation' do
      expect { create_project_in(other) }.not_to(change { project_count(other) })
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
    end

    it 'refuses the form in the other organisation' do
      get new_organisation_project_path(other)

      expect(response).to have_http_status(:redirect)
      expect(flash[:alert]).to eq(I18n.t('shared.errors.not_authorized'))
    end

    it 'offers no "+" for a new project in the other organisation' do
      get organisation_root_path(other)

      expect(response).to have_http_status(:ok)
      expect(new_project_link?(other)).to be false
    end

    it 'still creates a project in the organisation it is admin of' do
      expect { create_project_in(home) }.to change { project_count(home) }.by(1)
    end

    it 'still offers the "+" in the organisation it is admin of' do
      get organisation_root_path(home)

      expect(response).to have_http_status(:ok)
      expect(new_project_link?(home)).to be true
    end
  end

  context 'with the right to create projects in the other organisation only' do
    before do
      member_of(home, role_in(home))
      member_of(other, role_in(other, create_projects: true))
      sign_in user
    end

    it 'creates a project there' do
      expect { create_project_in(other) }.to change { project_count(other) }.by(1)
    end

    it 'does not create a project in the organisation without the right' do
      expect { create_project_in(home) }.not_to(change { project_count(home) })
    end
  end

  context 'with a deactivated admin membership in the organisation' do
    before do
      member_of(home, role_in(home, admin: true))
      member_of(other, role_in(other, admin: true), active: false)
      sign_in user
    end

    # The organisation is not found for a deactivated member, so the request
    # goes to the organisation picker before any controller of it asks the
    # policy (the policy's own refusal: project_policy_create_spec.rb).
    it 'does not create a project there and leads to the organisation picker' do
      expect { create_project_in(other) }.not_to(change { project_count(other) })
      expect(response).to redirect_to(select_organisation_path)
    end
  end
end
