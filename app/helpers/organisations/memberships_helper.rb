# frozen_string_literal: true

module Organisations
  module MembershipsHelper
    def membership_role_name(role)
      return t('member_management.no_role') unless role

      return role.title if role.title == Role::GUEST_TITLE && !role.guest?

      t("organisations.memberships.index.role_labels.#{role.title}", default: role.title)
    end

    # The options of a role select for an invitation. A role an invitation may
    # not carry (Role#grantable_by_invitation?) stays in the list, disabled and
    # marked, so nobody wonders where it went. `roles` come with their rights
    # loaded; `blank` is the text of a first option without a role, or nil.
    def invitation_role_options(roles, selected:, blank: nil)
      refused, given = roles.partition { |role| !role.grantable_by_invitation? }
      choices = roles.map do |role|
        name = membership_role_name(role)
        [given.include?(role) ? name : t('member_management.invitation_role_disabled', role: name), role.id]
      end
      choices.unshift([blank, '']) if blank
      options_for_select(choices, selected: selected.to_s, disabled: refused.map(&:id))
    end

    def membership_list_path(**changes)
      organisation_memberships_path(current_organisation,
                                    **membership_list_params.merge(changes))
    end

    def membership_list_params
      @membership_list_params ||= begin
        panel = params[:user_id].present? ? [:user_id, :page, :items, *MembershipActivityQuery::FILTERS] : [:membership_id]
        params.permit(:q, :sort, :direction, *panel).to_h.symbolize_keys.compact_blank
      end
    end

    # Switching or closing a panel keeps the member search and sort, never the
    # filters or page of another member's history.
    def membership_panel_path(**selection)
      organisation_memberships_path(current_organisation, **membership_list_params.slice(:q, :sort, :direction), **selection)
    end

    def membership_sort_path(column)
      direction = params[:sort] == column && params[:direction] != 'desc' ? 'desc' : 'asc'
      membership_list_path(sort: column, direction: direction)
    end
  end
end
