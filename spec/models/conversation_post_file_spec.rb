# frozen_string_literal: true

require 'rails_helper'

# What: one file of a message of a conversation. A row per file with the file as its
#   attachment, in the order of `position`, in the organisation of its message, held to
#   the limit of a file, and removed through the model alone.
# Why: a row that could name a message of another organisation would hang a file where
#   its sender cannot see it; and a row the database removed would leave its attachment
#   and the stored file behind, where nobody finds them again.
RSpec.describe ConversationPostFile, :ci_guard, type: :model do
  include UploadFiles
  include ConversationFiles

  let(:organisation) { create(:organisation) }
  let(:other_organisation) { create(:organisation) }
  let(:author) { member_of(organisation) }
  let(:conversation) { create(:conversation, creator: author) }
  let(:message) { create(:conversation_post, conversation: conversation, user: author) }
  let(:foreign_message) do
    ActsAsTenant.with_tenant(other_organisation) do
      create(:conversation_post, conversation: create(:conversation, creator: member_of(other_organisation)))
    end
  end

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  def member_of(org)
    user = create(:user)
    ActsAsTenant.with_tenant(org) do
      create(:membership, user: user, organisation: org, role: create(:role, organisation: org), active: true)
    end
    User.find(user.id)
  end

  def row(position: 1, post: message, **entry)
    described_class.new(conversation_post: post, organisation: post.organisation, position: position,
                        file: io_file(**entry))
  end

  def io_file(bytes: 'Zeile eins', name: 'notiz.txt', type: 'text/plain')
    super(bytes, name, type)
  end

  describe 'the message, inside the same organisation' do
    it 'takes a message of its own organisation' do
      expect(row).to be_valid
    end

    it 'refuses a message of another organisation under its own tenant' do
      file = described_class.new(conversation_post_id: foreign_message.id, organisation: organisation, position: 1,
                                 file: io_file)

      expect(file).not_to be_valid
      expect(file.errors.added?(:conversation_post, :invalid)).to be(true)
    end

    it 'refuses it as well when no tenant is set' do
      own_id = message.id
      foreign_id = foreign_message.id

      ActsAsTenant.without_tenant do
        fine = described_class.new(conversation_post_id: own_id, organisation: organisation, position: 1, file: io_file)
        file = described_class.new(conversation_post_id: foreign_id, organisation: organisation, position: 1,
                                   file: io_file)

        expect(fine).to be_valid
        expect(file).not_to be_valid
        expect(file.errors.added?(:conversation_post, :invalid)).to be(true)
      end
    end

    it 'refuses it as well under the other tenant, which stamps the row as its own, for a message of the first' do
      own_id = message.id
      file = ActsAsTenant.with_tenant(other_organisation) do
        described_class.new(conversation_post_id: own_id, position: 1, file: io_file).tap(&:valid?)
      end

      expect(file.organisation_id).to eq(other_organisation.id)
      expect(file.errors).to include(:conversation_post)
    end

    # The writers build a row together with its message: the message is new then, and
    # the row is held to the organisation the message is built with.
    it 'refuses a row of another organisation that is built with a new message' do
      own = conversation

      ActsAsTenant.without_tenant do
        post = own.conversation_posts.build(organisation: organisation, user: author, kind: 'message', origin: 'web')
        fine = post.conversation_post_files.build(organisation: organisation, position: 1, file: io_file)
        expect(post).to be_valid

        foreign = post.conversation_post_files.build(organisation: other_organisation, position: 2, file: io_file)

        expect(post).not_to be_valid
        expect(foreign.errors.added?(:conversation_post, :invalid)).to be(true)
        expect(fine.errors).to be_empty
      end
    end

    it 'declares the message before the tenant, so the tenant checks the id as well' do
      source = Rails.root.join('app/models/conversation_post_file.rb').read

      expect(source.index('belongs_to :conversation_post')).to be < source.index('acts_as_tenant(:organisation)')
      expect(described_class::TENANT_REFERENCES).to eq(%i[conversation_post])
    end

    it 'does not find a row of another organisation' do
      foreign = ActsAsTenant.with_tenant(other_organisation) do
        create(:conversation_post_file, conversation_post: foreign_message)
      end

      expect(described_class.where(id: foreign.id)).to be_empty
      ActsAsTenant.current_tenant = nil
      expect { described_class.count }.to raise_error(ActsAsTenant::Errors::NoTenantSet)
    end
  end

  describe 'the order' do
    it 'is the position inside the message, whatever the order the rows were written in' do
      per_file do
        row(position: 2, name: 'zwei.txt').save!
        row(position: 1, name: 'eins.txt').save!
        row(position: 3, name: 'drei.txt').save!
      end

      expect(message.conversation_post_files.map { |file| file.file.filename.to_s }).to eq(%w[eins.txt zwei.txt drei.txt])
    end

    it 'needs a position above zero, in the model and at the database' do
      expect(row(position: 0)).not_to be_valid
      expect(row(position: nil)).not_to be_valid
      expect(row(position: 1)).to be_valid

      file = create(:conversation_post_file, conversation_post: message, position: 1)
      expect { described_class.where(id: file.id).update_all(position: 0) }
        .to raise_error(ActiveRecord::StatementInvalid, /conversation_post_files_position_positive/)
    end

    it 'needs a whole number, instead of cutting a fraction off' do
      file = row(position: 1.5)

      expect(file).not_to be_valid
      expect(file.errors.added?(:position, :not_an_integer, value: 1.5)).to be(true)
    end

    it 'is held by the database: no two files of a message at one position' do
      row(position: 1).save!

      expect { row(position: 1).save!(validate: false) }.to raise_error(ActiveRecord::RecordNotUnique)
    end

    it 'keeps its message and its place' do
      file = create(:conversation_post_file, conversation_post: message, position: 1)

      other = create(:conversation_post, conversation: conversation, user: author)

      expect { file.update!(position: 2) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
      expect { file.update!(conversation_post_id: other.id) }.to raise_error(ActiveRecord::ReadonlyAttributeError)
      expect(described_class.find(file.id)).to have_attributes(position: 1, conversation_post_id: message.id)
    end
  end

  describe 'the file' do
    it 'is needed: a row without a file is not valid' do
      file = described_class.new(conversation_post: message, organisation: organisation, position: 1)

      expect(file).not_to be_valid
      expect(file.errors).to include(:file)
    end

    it 'stays the file it was written with: a row whose file is replaced or taken away is not saved' do
      written = row(bytes: 'eins', name: 'eins.txt').tap(&:save!)
      blob = written.file.blob

      written.file.attach(io_file(bytes: 'zwei', name: 'zwei.txt'))
      expect(written.save).to be(false)
      expect(written.errors.added?(:file, :invalid)).to be(true)

      taken = described_class.find(written.id)
      taken.file = nil
      expect(taken.save).to be(false)

      expect(described_class.find(written.id).file.blob).to eq(blob)
      expect(described_class.find(written.id).file.filename.to_s).to eq('eins.txt')
    end

    it 'is stored with the type Active Storage reads from bytes that carry a signature, not the one the sender names' do
      page = '<!DOCTYPE html><html><body><script>alert(1)</script></body></html>'
      file = row(bytes: page, name: 'bild.png', type: 'image/png').tap(&:save!)

      expect(file.reload.file.content_type).to eq('text/html')
      expect(file.file.filename.to_s).to eq('bild.png')
    end

    it 'takes an empty file and two files of one name, as a comment does' do
      per_file do
        row(position: 1, bytes: '', name: 'leer.txt').save!
        row(position: 2, name: 'notiz.txt').save!
        row(position: 3, name: 'notiz.txt').save!
      end

      expect(message.conversation_post_files.map { |file| file.file.byte_size }).to eq([0, 10, 10])
    end

    describe 'over the limit of a file' do
      before { stub_const('Lalabase::UploadLimits::MAX_FILE_BYTES', 10) }

      it 'takes a file exactly at the limit' do
        expect(row(bytes: 'x' * 10)).to be_valid
      end

      it 'is not saved, stores nothing and says why in German and in English' do
        file = row(bytes: 'x' * 11, name: 'gross.txt')
        before = conversation_rows
        keys = uploaded_keys { expect(file.save).to be(false) }

        expect(keys).to be_empty
        expect(conversation_rows).to eq(before)
        sentences = %i[de en].map { |locale| I18n.with_locale(locale) { file.tap(&:valid?).errors.full_messages } }
        expect(sentences).to eq([['Datei ist zu groß (gross.txt, 1 MB): höchstens 1 MB je Datei.'],
                                 ['File is too large (gross.txt, 1 MB): at most 1 MB per file.']])
        expect(sentences.flatten.join).not_to match(/translation missing/i)
      end

      it 'announces the refusal with its numbers and without the name of the file' do
        events = upload_refusals { row(bytes: 'x' * 11, name: 'gross.txt').valid? }

        expect(events).to eq([{ layer: :model, reason: :file_too_large, limit: 10, byte_size: 11,
                                record: 'ConversationPostFile' }])
      end
    end
  end

  describe 'removing a row' do
    it 'raises at the database when a message with files is deleted past the model' do
      create(:conversation_post_file, conversation_post: message)

      expect { ConversationPost.where(id: message.id).delete_all }.to raise_error(ActiveRecord::InvalidForeignKey)
    end

    it 'takes the attachment along when the row is destroyed, and the message destroys its rows' do
      create(:conversation_post_file, conversation_post: message)

      expect { per_file { message.reload.destroy! } }
        .to change { described_class.unscoped.count }.by(-1)
        .and change(ActiveStorage::Attachment, :count).by(-1)
    end

    it 'has no foreign key that cascades, to the message or to the organisation' do
      actions = described_class.connection.foreign_keys(:conversation_post_files).to_h { |key| [key.to_table, key.on_delete] }

      expect(actions).to eq('conversation_posts' => nil, 'organisations' => nil)
    end
  end

  describe 'what the model carries and what it does not' do
    it 'has one attachment and the limit of a file under every writer' do
      expect(described_class.attachment_reflections.keys).to eq(%w[file])
      expect(described_class.include?(AttachedFileLimit)).to be(true)
    end

    it 'has no fragments, no extracted text, no embeddings and no activity trail' do
      expect(described_class.include?(Trackable)).to be(false)
      expect(described_class.reflect_on_association(:fragments)).to be_nil
      expect(described_class.reflect_on_association(:activities)).to be_nil
      expect(described_class.column_names).to match_array(%w[id organisation_id conversation_post_id position created_at
                                                             updated_at])
    end
  end

  describe 'the factory' do
    it 'builds a valid row with a file' do
      file = create(:conversation_post_file, conversation_post: message)

      expect(file).to be_persisted
      expect(file.file).to be_attached
      expect(file.organisation_id).to eq(message.organisation_id)
    end
  end
end
