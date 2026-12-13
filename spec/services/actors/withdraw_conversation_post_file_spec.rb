# frozen_string_literal: true

require 'rails_helper'

# Who takes a file back when the actor is called directly, without the door in
# front of it: the sender while they read the conversation, a guest among them,
# also long after the message was written; nobody else, however wide their rights
# elsewhere. A refusal changes nothing.
RSpec.describe Actors::WithdrawConversationPostFile do
  include ConversationFiles
  include ActiveSupport::Testing::TimeHelpers

  let(:organisation) { create(:organisation) }
  let(:member_role) { create(:role, organisation: organisation) }
  let(:admin_role) { create(:role, organisation: organisation, title: Role::ACCOUNT_ADMIN_TITLE) }
  let(:creator) { member }
  let(:sender) { member }
  let(:participant) { member }

  let(:conversation) do
    create(:conversation, creator: creator, title: 'Angebot').tap do |created|
      [creator, sender, participant].each { |person| create(:conversation_participant, conversation: created, user: person) }
    end
  end

  # Paused for the files a message stores (Conversations::MessageFiles analyses each).
  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    allow(Conversations::LiveSignal).to receive(:call)
  end

  after do
    ActsAsTenant.current_tenant = nil
    Prosopite.resume
  end

  def member(role = member_role)
    user = create(:user)
    create(:membership, user: user, organisation: organisation, role: role)
    User.find(user.id)
  end

  def message_from(person)
    result = Actors::PostToConversation.call(conversation: Conversation.find(conversation.id), params: { body: '' },
                                             current_user: User.find(person.id),
                                             files: [io_file('Zeile eins', 'notiz.txt'), io_file('Zweite', 'zweite.txt')])
    raise "the message was not written: #{result.errors.inspect}" unless result.success?

    result.resource
  end

  def first_file(post) = ConversationPostFile.where(conversation_post_id: post.id).order(:position).first
  def counters(post) = ConversationPost.where(id: post.id).pick(:files_count, :withdrawn_files_count)

  def withdraw(file, as:)
    described_class.call(file: ConversationPostFile.find(file.id), current_user: User.find(as.id))
  end

  it 'lets the sender take a file back long after, and keeps the message and the other file' do
    post = message_from(sender)
    file = first_file(post)

    result = travel(400.days) { withdraw(file, as: sender) }

    expect(result).to be_success
    expect(result.resource.id).to eq(post.id)
    expect(counters(post)).to eq([1, 1])
    expect(ConversationPost.where(id: post.id)).to exist
    expect(ConversationPostFile.where(conversation_post_id: post.id).map { |each| each.file.filename.to_s }).to eq(['zweite.txt'])
  end

  it 'lets a guest who sent the file take it back' do
    guest = member(Role.guest_for(organisation))
    create(:conversation_participant, conversation: conversation, user: guest)
    file = first_file(message_from(guest))

    expect(withdraw(file, as: guest)).to be_success
  end

  it 'takes the last file of a message without text and keeps the message as a line' do
    post = message_from(sender)
    ConversationPostFile.where(conversation_post_id: post.id).order(:position).each { |file| withdraw(file, as: sender) }

    expect(counters(post)).to eq([0, 2])
    expect(ConversationPost.where(id: post.id)).to exist
  end

  describe 'refusals' do
    let(:post) { message_from(sender) }
    let(:file) { first_file(post) }

    before { file }

    def expect_refused(person, code)
      result = withdraw(file, as: person)
      expect(result).not_to be_success
      expect(result.code).to eq(code)
      expect(counters(post)).to eq([2, 0])
      expect(ConversationPostFile.where(id: file.id)).to exist
    end

    it 'refuses another participant and the creator of the conversation' do
      expect_refused(participant, :forbidden)
      expect_refused(creator, :forbidden)
    end

    it 'refuses an account admin who takes no part' do
      expect_refused(member(admin_role), :forbidden)
    end

    it 'refuses the sender once their participation ended' do
      ConversationParticipant.where(conversation_id: conversation.id, user_id: sender.id).delete_all

      expect_refused(sender, :forbidden)
    end

    it 'moves no counter below zero: a message that counts no file left keeps its row' do
      ConversationPost.where(id: post.id).update_all(files_count: 0)

      expect { withdraw(file, as: sender) }.to raise_error(ActiveRecord::StatementInvalid)
      expect(ConversationPostFile.where(id: file.id)).to exist
      expect(ConversationPost.where(id: post.id).pick(:files_count, :withdrawn_files_count)).to eq([0, 0])
    end

    it 'refuses the sender while their membership is deactivated' do
      Membership.where(user_id: sender.id, organisation_id: organisation.id).update_all(active: false)

      expect_refused(sender, :forbidden)
    end
  end
end
