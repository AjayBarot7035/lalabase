# frozen_string_literal: true

require 'rails_helper'

# What: ConversationPostFilePolicy: a file of a message is read by whoever reads its
#   conversation, and taken back by whoever sent it while they read it.
# Why: the policy has no rule of its own. An admin role, a right on the labelled project,
#   having started the conversation or having sent the file opens nothing by itself.
# Each refusal stands next to a yes about the same file, and a person is loaded fresh after
#   their membership changed.
RSpec.describe ConversationPostFilePolicy, :ci_guard, type: :policy do
  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:starter) { member_of(organisation) }
  let(:sender) { member_of(organisation) }
  let(:conversation) { create(:conversation, creator: starter) }
  let(:post) { create(:conversation_post, conversation: conversation, user: sender) }
  let(:file) { create(:conversation_post_file, conversation_post: post, position: 1) }

  before do
    Prosopite.pause
    ActsAsTenant.current_tenant = organisation
    [starter, sender].each { |user| take_part(user) }
  end

  after do
    Prosopite.resume
    ActsAsTenant.current_tenant = nil
  end

  def role_in(org, **attributes)
    ActsAsTenant.with_tenant(org) { create(:role, organisation: org, **attributes) }
  end

  def member_of(org, role: nil)
    create(:user).tap { |user| create(:membership, user: user, organisation: org, role: role || role_in(org)) }
  end

  def take_part(user)
    create(:conversation_participant, conversation: conversation, user: user)
  end

  # [show?, destroy?] for a person as the database knows them now.
  def answers(user)
    policy = described_class.new(User.find(user.id), ConversationPostFile.find(file.id))
    [policy.show?, policy.destroy?]
  end

  it 'lets every participant read and only the sender take back' do
    expect(answers(sender)).to eq([true, true])
    expect(answers(starter)).to eq([true, false])
  end

  it 'lets a guest who takes part read, and take back what they sent' do
    guest = member_of(organisation, role: Role.guest_for(organisation))
    take_part(guest)
    theirs = create(:conversation_post_file, position: 1,
                                             conversation_post: create(:conversation_post, conversation: conversation, user: guest))

    expect(answers(guest)).to eq([true, false])
    expect(described_class.new(guest, theirs)).to have_attributes(show?: true, destroy?: true)
    expect(described_class.new(starter, theirs)).to have_attributes(show?: true, destroy?: false)
  end

  it 'refuses an account admin who does not take part, until they do' do
    admin = member_of(organisation, role: role_in(organisation, title: Role::ACCOUNT_ADMIN_TITLE))
    expect(answers(admin)).to eq([false, false])

    take_part(admin)
    expect(answers(admin)).to eq([true, false])
  end

  it 'refuses a member with a right on the labelled project who does not take part' do
    project = create(:project, organisation: organisation)
    conversation.update!(project: project)
    member = member_of(organisation)
    create(:project_permission, user: member, project: project, documents_access: 'read_write', tickets_access: 'read_write')

    expect(answers(member)).to eq([false, false])
  end

  it 'refuses a member of another organisation, also with a row left in the conversation' do
    stranger = member_of(other_organisation)
    expect(answers(stranger)).to eq([false, false])

    ConversationParticipant.insert!({ conversation_id: conversation.id, user_id: stranger.id, organisation_id: organisation.id })
    expect(answers(stranger)).to eq([false, false])
  end

  it 'refuses the sender once their participation ended' do
    expect { ConversationParticipant.where(conversation_id: conversation.id, user_id: sender.id).delete_all }
      .to change { answers(sender) }.from([true, true]).to([false, false])
  end

  it 'refuses a deactivated sender and gives both back with the membership' do
    memberships = Membership.where(user_id: sender.id)
    expect { memberships.update_all(active: false) }.to change { answers(sender) }.from([true, true]).to([false, false])
    expect { memberships.update_all(active: true) }.to change { answers(sender) }.to([true, true])
  end

  it 'answers nobody without an account' do
    expect { described_class.new(nil, file) }.to raise_error(Pundit::NotAuthorizedError)
  end
end
