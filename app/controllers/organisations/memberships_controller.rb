# frozen_string_literal: true

class Organisations::MembershipsController < Organisations::BaseController
  include Pageable

  before_action :authenticate_user!

  def index
    authorize Membership
    load_members
    return load_activity_history if params[:user_id].present?
    return if params[:membership_id].blank?

    @membership = policy_scope(Membership).find(params[:membership_id])
    authorize @membership, :edit?
  end

  def edit
    @membership = policy_scope(Membership).find(params[:id])
    authorize @membership
    redirect_to organisation_memberships_path(current_organisation, membership_id: @membership.id)
  end

  def update
    @membership = policy_scope(Membership).find(params[:id])
    authorize @membership

    attributes = membership_params
    # Role assignment is restricted to this organisation, including direct PATCH requests.
    policy_scope(Role).find(attributes[:role_id]) if attributes[:role_id].present?

    # Track role changes
    old_role = @membership.role
    @membership.assign_attributes(attributes)

    if Memberships::LastAdminGuard.blocks?(@membership)
      @membership.errors.add(:base, t('flash.memberships.last_active_admin', organisation: current_organisation.name))
      return render_update_failure
    end

    if @membership.save
      # Track role change if it happened
      if old_role&.id != @membership.role_id
        new_role = @membership.role

        # Track role removal from old role
        if old_role
          @membership.user.track_role_removal(
            old_role,
            project: nil, # Organisation-wide role
            removed_by: current_user,
            organisation: current_organisation
          )
        end

        # Track role assignment to new role
        if new_role
          @membership.user.track_role_assignment(
            new_role,
            project: nil, # Organisation-wide role
            assigned_by: current_user,
            organisation: current_organisation
          )
        end
      end

      warn_if_guest_ceiling_exceeded(@membership.user)
      list_params = helpers.membership_list_params
      if @membership.user_id == current_user.id
        destination = @membership.active? ? organisation_memberships_path(current_organisation) : select_organisation_path
      else
        destination = organisation_memberships_path(current_organisation, **list_params)
        # The open panel confirms its own change beside the field that made it.
        panel_open = list_params[:membership_id] == @membership.id
      end
      if panel_open
        flash[:success] = saved_message(attributes)
      else
        flash[:notice] = t('flash.memberships.updated')
      end
      redirect_to destination, status: :see_other
    else
      render_update_failure
    end
  end

  # No warn_if_guest_ceiling_exceeded call here (unlike #update): removing a
  # membership can only shrink a user's guest footprint, never create a new
  # Guest-Ceiling violation -- a hint here would never fire and would be
  # dead code, not a missing check.
  def destroy
    @membership = Membership.find(params[:id])
    authorize @membership

    service = RemoveMembershipService.new(
      membership: @membership,
      admin: current_user
    )

    if service.call
      target_user = @membership.user
      notice = t('flash.memberships.removed', name: target_user.full_name)

      notice += " #{t('flash.memberships.deletion_recommended')}" if target_user.deletion_recommended?

      redirect_to organisation_memberships_path(current_organisation), notice: notice
    else
      redirect_to organisation_memberships_path(current_organisation),
                  alert: t('flash.memberships.remove_error', error: service.errors.join(', '))
    end
  end

  private

  def saved_message(attributes)
    return t('member_management.autosave.role_saved') unless attributes.key?(:active)

    @membership.active? ? t('member_management.autosave.activated') : t('member_management.autosave.blocked')
  end

  def render_update_failure
    # There is no draft in the lane. Keep the errors, but show the values still in effect.
    @membership.restore_attributes
    load_members
    render :index, status: :unprocessable_content
  end

  def load_activity_history
    return redirect_to organisation_memberships_path(current_organisation), alert: t('flash.user_activities.no_view_permission') unless policy(current_membership).manage?

    @membership = policy_scope(Membership).includes(:role, user: { avatar_attachment: :blob }).find_by(user_id: params.permit(:user_id)[:user_id])
    return redirect_to organisation_memberships_path(current_organisation), alert: t('flash.user_activities.not_member') unless @membership

    @activity_history = MembershipActivityQuery.new(membership: @membership, filters: params.permit(*MembershipActivityQuery::FILTERS))
    @pagy, @activities = paginate(@activity_history.results, count: @activity_history.filtered? ? nil : @activity_history.total)
  end

  def load_members
    @memberships = policy_scope(Membership).includes(:role, user: { avatar_attachment: :blob }).to_a
    @member_count = @memberships.size
    @invitations = policy_scope(Invitation).pending.includes(:role, :organisation).order(sent_at: :desc)
    # With their rights: the role selects of the pending invitations ask each role
    # whether an invitation may carry it (Role#grantable_by_invitation?).
    @roles = policy_scope(Role).includes(:permissions).order(:title).to_a if current_user.account_admin_in?(current_organisation)
    query = params[:q].to_s.strip.downcase
    # The shown email only (User::EmailDisplay): a hidden login address is neither matched nor sorted by.
    @memberships.select! { |member| [member.user.full_name, member.user.shown_email].any? { |value| value.to_s.downcase.include?(query) } } if query.present?
    @memberships.sort_by! do |member|
      case params[:sort]
      when 'role' then [helpers.membership_role_name(member.role).downcase, member.user.full_name.to_s.downcase, member.id]
      when 'since' then [member.created_at, member.id]
      else [helpers.viewer_display_name(member.user).downcase, member.user.shown_email.to_s, member.id]
      end
    end
    @memberships.reverse! if params[:direction] == 'desc'
  end

  def membership_params
    params.require(:membership).permit(:role_id, :active)
  end
end
