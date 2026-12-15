# frozen_string_literal: true

# The invitation mails put on the queue so far (InvitationMailer#invite_email),
# as the params each one was enqueued with: the invitation, who invited, the
# organisation.
#
# Lives here rather than in the specs of the doors that invite into a
# conversation (the form of a new conversation, the address form of the
# participants panel, Actors::InviteToConversation): a copy per spec drifted
# apart, one read past Prosopite and one did not. A spec that counts every mail
# job of InvitationMailer (the two-connection specs) keeps a method of its own
# under this name, which wins over this one.
module InvitationMails
  def invitation_mails
    Prosopite.pause do
      ActiveJob::Base.queue_adapter.enqueued_jobs.select { |job| job[:job] <= ActionMailer::MailDeliveryJob }
                     .map { |job| ActiveJob::Arguments.deserialize(job[:args]) }
                     .select { |arguments| arguments[0..1] == %w[InvitationMailer invite_email] }
                     .map { |arguments| arguments.last[:params] }
    end
  end
end

RSpec.configure { |config| config.include InvitationMails }
