# frozen_string_literal: true

# Invites an address into a conversation that exists (the second form of the
# participants panel behind "+ Person"): a person without an account, or one the
# inviter cannot see, takes part from the moment they accept
# (Actors::AcceptInvitation, Conversations::JoinByInvitation), never before.
#
# The write is Conversations::GuestInvitation, the one service of every
# invitation into a conversation: its rules hold here unchanged (a guest
# invitation per address and organisation while it can be accepted, a period per
# conversation, the mail after the commit, nothing in the demo).
#
# * Whoever reads the conversation and whose own role takes a seat may
#   (ConversationPolicy#invite_guest?). It is asked before anything is read of
#   the form, so a participant who may not invite is refused whatever was
#   sent, and again under the lock of the conversation row.
# * One address, as text. Nothing, a list, an address mail cannot reach: refused
#   as `invalid_invitation`, before any statement names what was sent. The
#   inviter's own address (login or shown) is refused as `own_address`, with its
#   reason: the service would leave it out without a word.
# * The answer is the same for every address. Nothing is looked up by address
#   but invitations: whether an account with it exists, whether it belongs to a
#   member or to somebody who takes part already, is never asked. Nobody joins
#   before accepting.
# * An address has one line in a conversation. A row whose period runs under
#   the guest invitation the address can accept: the period starts again, no
#   second mail. Every other row is sent again as "Erneut einladen" sends it
#   (`renewing:`), so it keeps the person who invited first: one whose period
#   ended gets its mail again, one that runs under an invitation an admin gave
#   another role stays as it is, as it still brings the address in. A row that
#   is gone once its locks are held (its invitation withdrawn meanwhile) was
#   sent nothing: the address is invited as one without a row. A row another
#   write left for the address beside the one linked here goes under the locks
#   (the role of a running invitation changed between the look and the lock).
# * Nothing else is written: no system entry, no notification, no activity, and
#   no signal to the open pages. The door draws the waiting line for the person
#   who asked; everybody else reads it with their next draw.
#
# Lock order, as for every write of an invitation: the address, the invitation
# rows (both in the service), then the conversation row (the block), then the
# rows that link them. A conversation deleted while this write waited for its
# row is refused like one the person reads no more.
#
# Two exceptions, known:
# * The second call of the service for a row that was gone runs behind the
#   conversation row. It asks again for the address and for the invitation
#   rows the first call holds, so it waits for nobody, unless an admin gave
#   another pending invitation of the address the guest role back between the
#   two calls: that one row it would lock behind the conversation row.
# * A withdrawal on the members page deletes the rows that link an invitation
#   before the invitation row, the other way round. Beside a write that links
#   that invitation to the same conversation again (this one, or "Erneut
#   einladen"), PostgreSQL ends one of the two with a deadlock: nothing is
#   half-written, and the request that lost goes through when it is sent again.
module Actors
  class InviteToConversation < BaseActor
    include ConversationWrite

    def initialize(conversation:, email:, current_user:)
      super()
      @conversation = conversation
      @email = email
      @current_user = current_user
    end

    def record
      @invitation
    end

    def perform
      ActsAsTenant.with_tenant(@conversation.organisation) do
        refuse!(:invitations_unavailable) if Lalabase::Demo.enabled?
        refuse!(:forbidden) unless ConversationPolicy.new(current_user, @conversation).invite_guest?
        # As it is stored: without the blanks around it, in lower case. Held to the
        # shape of an address here: the look below is the first statement that names it.
        @address = Conversations::GuestInvitation.addresses([@email]).first
        refuse!(:invalid_invitation) unless Conversations::GuestInvitation.valid_address?(@address)
        refuse!(:own_address) if Conversations::GuestInvitation.own_address?(@address, current_user: current_user)

        row = standing_row
        sent = invite_by(row)
        # The row went between the look and the locks, so nothing was sent again. The
        # address and the conversation are held by now: invited as one without a row.
        sent = invite_by(nil) if row && sent.invitations.empty? && !rows_of_the_address.exists?
        keep_one_row(sent.invitations)
        @invitation = sent.invitations.first || row&.invitation
      end
    end

    private

    # The way of a row that is sent again, or the way of an address without one. Either
    # way the service holds the address and its invitations before the block locks the
    # conversation. (Called a second time, it finds all of them held by the first call.)
    def invite_by(row)
      way = send_again?(row) ? { renewing: row } : { emails: [@address] }
      Conversations::GuestInvitation.call(conversation: @conversation, current_user: current_user, **way) do
        lock_and_ask_again
      end
    end

    # The row this conversation waits for the address with, the newest first, read with
    # its invitation: one withdrawn since the row was found leaves no row to send again.
    def standing_row
      row = rows_of_the_address.order(sent_at: :desc, id: :desc).first
      row if row&.invitation
    end

    def rows_of_the_address
      @conversation.waiting_invitations.merge(Invitation.addressed_to_any([@address]))
    end

    # A row whose period here runs gets its period started again by a plain
    # invitation of the address (the service links the invitation it has). Every
    # other row is sent again in its place: linked plainly, an invitation that
    # expired or is no guest's any more would get a second row beside it.
    def send_again?(row)
      row.present? && !(row.running? && row.invitation.conversation_only? && row.invitation.role&.guest?)
    end

    # The conversation row, after the address and its invitations, and the
    # policy once more there: a participation that ended while this write waited
    # invites nobody.
    def lock_and_ask_again
      under_conversation_lock(:invite_guest?) { nil }
    rescue ActiveRecord::RecordNotFound
      refuse!(:forbidden)
    end

    # Under the locks: no other row of this conversation waits for the address
    # beside the one this write linked.
    def keep_one_row(linked)
      return if linked.empty?

      rows_of_the_address.where.not(invitation_id: linked.map(&:id)).delete_all
    end
  end
end
