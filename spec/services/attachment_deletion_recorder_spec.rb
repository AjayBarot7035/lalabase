# frozen_string_literal: true

require 'rails_helper'

# What: The deletion register of AVV § 12 Abs. 7 — one entry per attachment that
#       leaves the production system.
# Type: Service + integration spec (the hook is exercised through real destroys,
#       not by calling the service directly, because the hook IS the contract).
# Why:  Two opposite failures are expensive. A missing entry breaks a promise the
#       contract makes to a controller; a raising recorder would create files that
#       can no longer be deleted at all. Both directions are pinned here.
RSpec.describe AttachmentDeletionRecorder, :ci_guard do
  let(:organisation) { create(:organisation) }
  # The factory attaches this file itself — deliberately used as-is rather than
  # attaching a second one, because on has_one_attached that would REPLACE the
  # first and produce a deletion of its own.
  let(:document) { create(:ticket_document, organisation: organisation) }

  before { ActsAsTenant.current_tenant = organisation }
  after { ActsAsTenant.current_tenant = nil }

  describe 'the entry that Rails automatism produces' do
    it 'records a deletion when the carrier is destroyed' do
      key = document.ticket_document_file.blob.key

      expect { document.destroy! }.to change(AttachmentDeletionRecord, :count).by(1)

      entry = AttachmentDeletionRecord.last
      expect(entry.storage_key).to eq(key)
      expect(entry.filename).to eq('test_document.txt')
      expect(entry.content_type).to eq('text/plain')
      expect(entry.byte_size).to eq('test file content'.bytesize)
      expect(entry.record_type).to eq('TicketDocument')
      expect(entry.deleted_at).to be_present
    end

    it 'records the organisation by id AND by name' do
      document.destroy!

      entry = AttachmentDeletionRecord.last
      expect(entry.organisation_id).to eq(organisation.id)
      expect(entry.organisation_name).to eq(organisation.name)
    end

    it 'never stores file content — only metadata' do
      document.destroy!

      values = AttachmentDeletionRecord.last.attributes.values.map(&:to_s)
      expect(values).to all(satisfy { |value| !value.include?('test file content') })
    end

    # Replacing a file on has_one_attached destroys the old attachment. That is a
    # deletion from the production system like any other and must be recorded.
    it 'records the replaced file when an attachment is overwritten' do
      document

      expect do
        document.ticket_document_file.attach(
          io: StringIO.new('neu'), filename: 'neu.txt', content_type: 'text/plain'
        )
      end.to change(AttachmentDeletionRecord, :count).by(1)

      expect(AttachmentDeletionRecord.last.filename).to eq('test_document.txt')
    end
  end

  # The whole point of the loose reference: the proof must outlive the customer
  # it concerns, because end of contract is exactly when it gets requested.
  describe 'when the organisation itself is deleted' do
    it 'keeps the entry and its denormalised name' do
      document.destroy!
      name = organisation.name

      ActsAsTenant.without_tenant { organisation.destroy }

      entry = AttachmentDeletionRecord.last
      expect(entry).to be_present
      expect(entry.organisation_name).to eq(name)
    end
  end

  describe 'carriers that are out of scope' do
    it 'does not record operator documents (AiCredentialDocument)' do
      credential_document = create(:ai_credential_document)
      credential_document.file.attach(
        io: StringIO.new('dpa'), filename: 'dpa.pdf', content_type: 'application/pdf'
      )

      expect { credential_document.destroy! }.not_to change(AttachmentDeletionRecord, :count)
    end

    it 'keeps the exclusion in ONE place (negative list, not scattered checks)' do
      expect(described_class::EXCLUDED_RECORD_TYPES).to eq(%w[AiCredentialDocument])
    end
  end

  # The file of a message of a conversation: recorded like every file, without its
  # name. The register is read in the admin area, where no word of a conversation
  # is shown.
  describe 'a carrier that is recorded without the name of its file' do
    let(:author) { create(:user) }
    let(:conversation) { create(:conversation, creator: author) }
    let(:message) { create(:conversation_post, conversation: conversation, user: author) }
    let(:file) do
      create(:conversation_post_file, conversation_post: message, bytes: 'Inhalt-Okapi', filename: 'geheim-zebra.pdf',
                                      content_type: 'application/pdf')
    end

    it 'writes one entry with the organisation, the size, the type, the key and the time, and an empty name' do
      blob = file.file.blob

      expect { Prosopite.pause { file.destroy! } }.to change(AttachmentDeletionRecord, :count).by(1)

      expect(AttachmentDeletionRecord.last).to have_attributes(
        organisation_id: organisation.id, organisation_name: organisation.name, storage_key: blob.key,
        filename: '', content_type: 'application/pdf', byte_size: 12, record_type: 'ConversationPostFile', user_id: nil
      )
      expect(AttachmentDeletionRecord.last.deleted_at).to be_within(5.seconds).of(Time.current)
    end

    it 'holds the name of the file in no column of the entry' do
      Prosopite.pause { file.destroy! }

      values = AttachmentDeletionRecord.connection.select_rows('SELECT * FROM attachment_deletion_records').flatten
      expect(values.map(&:to_s).grep(/zebra|Okapi/)).to be_empty
    end

    it 'leaves the name out where the carrier cannot be loaded, too' do
      attachment = file.file_attachment
      allow(described_class).to receive(:carriers_of).and_return({})

      entry = described_class.call(attachment: attachment)

      expect(entry).to have_attributes(filename: '', record_type: 'ConversationPostFile', organisation_id: nil)
    end

    it 'names the file of every other carrier as before, next to it' do
      Prosopite.pause do
        file.destroy!
        document.destroy
      end

      expect(AttachmentDeletionRecord.order(:created_at).pluck(:record_type, :filename))
        .to eq([['ConversationPostFile', ''], ['TicketDocument', document.ticket_document_file.filename.to_s]])
    end

    it 'keeps the list in ONE place, asked by the recorder and by the entry' do
      source = Rails.root.join('app/services/attachment_deletion_recorder.rb').read

      expect(source.scan('NAMELESS_RECORD_TYPES =').size).to eq(1)
      expect(described_class.nameless?('ConversationPostFile')).to be(true)
      %w[ConversationPost TicketDocument ActionText::RichText].each do |named|
        expect(described_class.nameless?(named)).to be(false)
      end
      expect(Rails.root.join('app/models/attachment_deletion_record.rb').read).not_to include("'ConversationPostFile'")
    end
  end

  # Rails allows several attachments to share a blob; only the last one going
  # away actually removes the file.
  describe 'when a second attachment holds the same blob' do
    it 'records nothing for the first one' do
      first = document
      blob = first.ticket_document_file.blob
      second = create(:ticket_document, organisation: organisation)
      second.ticket_document_file.attach(blob)

      expect { first.destroy! }.not_to change(AttachmentDeletionRecord, :count)
    end

    it 'records the deletion once the last reference goes' do
      first = document
      blob = first.ticket_document_file.blob
      second = create(:ticket_document, organisation: organisation)
      second.ticket_document_file.attach(blob)
      first.destroy!

      expect { second.destroy! }.to change(AttachmentDeletionRecord, :count).by(1)
    end
  end

  # The defect this register exists to document must not be recreated BY it.
  describe 'when recording fails' do
    it 'still deletes the attachment' do
      document
      allow(AttachmentDeletionRecord).to receive(:create!).and_raise('register unreachable')

      expect { document.destroy! }.not_to raise_error
      expect(TicketDocument.exists?(document.id)).to be(false)
    end

    it 'logs the failure instead of swallowing it silently' do
      document
      allow(AttachmentDeletionRecord).to receive(:create!).and_raise('register unreachable')
      allow(Rails.logger).to receive(:error)

      document.destroy!

      expect(Rails.logger).to have_received(:error).with(/\[deletion_register\] FAILED/)
    end
  end

  describe 'a carrier without a resolvable organisation' do
    it 'writes an entry without one rather than blocking the deletion' do
      export = create(:user_data_export, :completed)

      expect { export.destroy! }.to change(AttachmentDeletionRecord, :count).by(1)

      entry = AttachmentDeletionRecord.last
      expect(entry.organisation_id).to be_nil
      expect(entry.user_id).to eq(export.user_id)
      expect(entry.record_type).to eq('UserDataExport')
    end
  end
end
