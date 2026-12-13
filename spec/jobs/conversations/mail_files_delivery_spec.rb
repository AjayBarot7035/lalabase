# frozen_string_literal: true

require 'rails_helper'

# What: the mail about new messages with files, from the post to the delivery, through the
#   real jobs (Conversations::MailJob, Conversations::MailSweepJob, EmailDeliveryJob) and the
#   test delivery of ActionMailer.
# Why: the names of the files are made into the mail when it is delivered, never earlier and
#   never kept: the row carries post ids, the job carries the row, the log row keeps neither
#   body nor title nor names, also where a delivery fails with an error that quotes the mail.
#   A file taken back before the delivery, or before a retry, is a number there. Every gate
#   that keeps a mail from leaving keeps one with files from leaving.
# How: messages written through the actor of the page, the jobs run from their queue.
RSpec.describe 'The mail about new messages with files', :ci_guard, type: :job do
  include ActiveSupport::Testing::TimeHelpers
  include ConversationFiles

  let(:organisation) { create(:organisation, name: 'Nord GmbH') }
  let(:author) { member_of(organisation, %w[Anna Autorin]) }
  let(:reader) { member_of(organisation, %w[Ben Leser]) }
  let(:conversation) { create(:conversation, creator: author, title: 'Budget Nord GmbH') }
  let(:start) { Time.zone.local(2026, 12, 8, 9, 0, 0) }
  let(:secret) { 'zz-vertraulich-angebot.pdf' }

  around { |example| with_test_queue_adapter { example.run } }

  before do
    ActsAsTenant.current_tenant = organisation
    travel_to(start)
    [author, reader].each { |user| create(:conversation_participant, conversation: conversation, user: user) }
    ActionMailer::Base.deliveries.clear
  end

  after do
    travel_back
    ActsAsTenant.current_tenant = nil
  end

  def member_of(org, name)
    user = create(:user, first_name: name.first, last_name: name.last)
    create(:membership, user: user, organisation: org, role: create(:role, organisation: org))
    User.find(user.id)
  end

  def write(body, files: [], at: start + 1.minute)
    travel_to(at)
    result = Prosopite.pause do
      Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: body },
                                      current_user: author, files: files)
    end
    expect(result).to be_success
    result.resource
  end

  def take_back(post, position)
    file = ConversationPostFile.find_by!(conversation_post_id: post.id, position: position)
    file.destroy!
    post.reload.update_columns(files_count: post.files_count - 1, withdrawn_files_count: post.withdrawn_files_count + 1)
  end

  def row = Notification.where(notifiable: conversation, channel: Notifications::Constants::CHANNEL_EMAIL).sole

  # The row is written and its delivery queued, as five minutes after the post.
  def written_row
    travel_to(start + 6.minutes)
    perform_enqueued_jobs(only: Conversations::MailJob, at: Time.current.to_f)
    row
  end

  def deliver = perform_enqueued_jobs(only: EmailDeliveryJob)
  def delivered_text = ActionMailer::Base.deliveries.sole.text_part.decoded

  # Everything the database keeps of the row and its log, as one string.
  def kept_of(notification)
    log = EmailLog.where(notification_id: notification.id).sole
    [notification.reload.payload, notification.attributes.except('payload'), log.attributes].to_json
  end

  def kept_of_all(notification)
    [notification.reload.attributes, EmailLog.where(notification_id: notification.id).map(&:attributes)].to_json
  end

  it 'names the files when it is delivered, and keeps no name anywhere but in the mail' do
    post = write('Hier.', files: [io_file('x', secret, 'application/pdf'), io_file('y', 'zweite.txt')])
    notification = written_row
    queued = enqueued_jobs.select { |job| job[:job] == EmailDeliveryJob }

    expect(notification.payload.slice('post_ids', 'first_post_id', 'last_post_id').values.flatten.uniq).to eq([post.id])
    expect(notification.payload.keys).to contain_exactly('post_ids', 'first_post_id', 'last_post_id', 'actor_ids')
    expect(queued.map { |job| job[:args] }).to eq([[notification.id]])
    deliver

    expect(delivered_text).to include("- #{secret}\n- zweite.txt\n")
    log = EmailLog.where(notification_id: notification.id).sole
    expect([log.status, log.body_html, log.body_text, log.body_preview]).to eq(['sent', nil, nil, nil])
    expect(kept_of(notification)).not_to include(secret, 'zweite.txt', 'Budget Nord GmbH', 'Hier.')
  end

  it 'leaves out a file taken back between the row and the delivery, and one taken back before a retry' do
    post = write('Drei.', files: [io_file('a', 'bleibt.txt'), io_file('b', secret), io_file('c', 'spaeter-weg.txt')])
    notification = written_row
    take_back(post, 2)

    error = Net::SMTPFatalError.new(Net::SMTP::Response.parse("554 rejected: #{secret}"))
    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(error)
    allow(Rails.logger).to receive(:error).and_call_original
    clear_enqueued_jobs
    EmailDeliveryJob.perform_now(notification.id) # fails, and retry_on queues the next attempt
    expect(enqueued_jobs.map { |job| [job[:job], job[:args]] }).to eq([[EmailDeliveryJob, [notification.id]]])

    log = EmailLog.where(notification_id: notification.id).sole
    expect([log.status, log.metadata['error']]).to eq(['failed', 'Email delivery failed: Net::SMTPFatalError'])
    expect(kept_of(notification)).not_to include(secret, 'bleibt.txt')
    expect(Rails.logger).not_to have_received(:error).with(a_string_including(secret))

    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_call_original
    take_back(post, 3)
    travel(1.minute) # past the wait of retry_on and its jitter
    perform_enqueued_jobs(only: EmailDeliveryJob, at: Time.current.to_f)

    expect(delivered_text).to include("Drei.\n1 Datei, in Lalabase zu öffnen:\n- bleibt.txt\n2 Dateien wurden entfernt.\n")
    expect(delivered_text).not_to include(secret, 'spaeter-weg.txt')
    expect(EmailLog.where(notification_id: notification.id).pluck(:status)).to include('sent')
    expect(kept_of_all(notification)).not_to include(secret, 'bleibt.txt', 'spaeter-weg.txt')
  end

  it 'hands on no error text that quotes the mail: not to a warning, not to the queue after the last attempt' do
    write('Eins.', files: [io_file('b', secret)])
    notification = written_row
    error = Net::SMTPFatalError.new(Net::SMTP::Response.parse("554 rejected: #{secret}"))
    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(error)
    allow(Rails.logger).to receive(:warn).and_call_original

    # the third of three attempts (retry_on counts per rule)
    last = EmailDeliveryJob.new(notification.id).tap { |job| job.exception_executions = { '[StandardError]' => 2 } }
    expect { last.perform_now }.to raise_error(StandardError) { |raised|
      expect([raised.message, raised.cause]).to eq(['Net::SMTPFatalError', nil])
      expect(raised.backtrace).to be_present
    }
    expect(Rails.logger).not_to have_received(:warn).with(a_string_including(secret))
  end

  it 'still retries a timeout of such a mail five times, and drops a row that is gone' do
    write('Eins.', files: [io_file('b', secret)])
    notification = written_row
    allow_any_instance_of(Mail::TestMailer).to receive(:deliver!).and_raise(Net::ReadTimeout.new(secret))
    clear_enqueued_jobs

    EmailDeliveryJob.new(notification.id).tap { |job| job.exception_executions = { '[Timeout::Error]' => 3 } }.perform_now
    expect(enqueued_jobs.map { |job| job[:job] }).to eq([EmailDeliveryJob])

    allow(NotificationMailer).to receive(:conversation_posts).and_raise(ActiveRecord::RecordNotFound)
    expect { EmailDeliveryJob.perform_now(notification.id) }.not_to raise_error
  end

  it 'keeps the message of an error of a mail whose content the log keeps, as before' do
    ticket_row = create(:notification, recipient: reader, organisation: organisation, channel: Notifications::Constants::CHANNEL_EMAIL)
    error = Net::ReadTimeout.new('smtp host slow')

    expect(EmailDeliveryJob.new.send(:failure_detail, ticket_row, error)).to eq(error.message)
    write('Eine.', files: [io_file('x', secret)])
    expect(EmailDeliveryJob.new.send(:failure_detail, written_row, error)).to eq('Net::ReadTimeout')
  end

  it 'gets its delivery again from the sweep, with the names, once' do
    allow(Rails.error).to receive(:report)
    allow(EmailDeliveryJob).to receive(:perform_later).and_raise(ActiveJob::EnqueueError)
    write('Verloren.', files: [io_file('x', 'gefunden.txt')])
    notification = written_row
    allow(EmailDeliveryJob).to receive(:perform_later).and_call_original

    travel_to(notification.created_at + Conversations::MailSweepJob::HAND_OVER_LOST_AFTER + 1.second)
    clear_enqueued_jobs
    Conversations::MailSweepJob.perform_now
    deliver
    EmailDeliveryJob.perform_now(notification.id)

    expect(ActionMailer::Base.deliveries.size).to eq(1)
    expect(delivered_text).to include('- gefunden.txt')
  end

  describe 'every gate holds for a mail with files' do
    def nothing_leaves
      deliver
      expect(ActionMailer::Base.deliveries).to be_empty
    end

    before { write('Datei.', files: [io_file('x', secret)]) }

    it 'sends nothing once the reader said "never"' do
      written_row
      expect(Actors::SetConversationMail.call(current_user: reader, choice: User::NotificationSettings::CONVERSATION_MAIL_NEVER)).to be_success
      nothing_leaves
    end

    it 'sends nothing once the reader muted the conversation' do
      written_row
      NotificationSubscription.create!(user: reader, subscribable: conversation, mode: 'mute', organisation: organisation)
      nothing_leaves
    end

    it 'sends nothing once the reader read the messages' do
      notification = written_row
      ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id)
                             .update_all(last_read_position: Conversation.find(conversation.id).last_post_position)
      nothing_leaves
      expect(notification.reload.state).not_to eq('sent')
    end

    it 'sends nothing to a reader who left' do
      written_row
      ConversationParticipant.where(conversation_id: conversation.id, user_id: reader.id).delete_all
      nothing_leaves
    end

    it 'sends nothing to a deactivated member' do
      written_row
      Membership.where(user_id: reader.id, organisation_id: organisation.id).update_all(active: false)
      nothing_leaves
    end

    it 'sends nothing to a removed member' do
      written_row
      Membership.where(user_id: reader.id, organisation_id: organisation.id).sole.destroy!
      nothing_leaves
    end

    it 'sends nothing for a deleted conversation' do
      written_row
      expect(Actors::DestroyConversation.call(conversation: Conversation.find(conversation.id), current_user: author)).to be_success
      nothing_leaves
    end
  end
end
