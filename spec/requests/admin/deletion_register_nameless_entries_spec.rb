# frozen_string_literal: true

require 'rails_helper'

# What: the deletion register in the admin area shows an entry that was recorded without
#   the name of its file (the file of a message of a conversation) with a translated
#   "not recorded" in the place of the name, in German and in English.
# Why: the admin area shows no word of a conversation, and a file name is one. An empty
#   cell would read as a broken entry in a document whose purpose is proof.
RSpec.describe 'Admin::DeletionRegisters, entries without a file name', :ci_guard, type: :request do
  let(:admin_beuser) { create(:beuser) }

  before do
    post admin_log_in_path, params: { email: admin_beuser.email, password: admin_beuser.password }
    expect(response).to redirect_to(admin_dashboard_path)
    AttachmentDeletionRecord.create!(organisation_id: SecureRandom.uuid, organisation_name: 'Nord GmbH',
                                     storage_key: 'schluessel-ohne-namen', filename: '', content_type: 'application/pdf',
                                     byte_size: 2048, record_type: 'ConversationPostFile', deleted_at: 1.day.ago)
    AttachmentDeletionRecord.create!(organisation_id: SecureRandom.uuid, organisation_name: 'Süd AG',
                                     storage_key: 'schluessel-mit-namen', filename: 'Vertrag.pdf',
                                     content_type: 'application/pdf', byte_size: 1024, record_type: 'Document',
                                     deleted_at: 2.days.ago)
  end

  # The admin area has no language switch: it answers in the language of the request's
  # thread, the default one unless something set another.
  def name_cells(locale)
    I18n.with_locale(locale) { get admin_deletion_register_path }
    expect(response).to have_http_status(:ok)
    Nokogiri::HTML(response.body).css('tbody tr').to_h do |row|
      cells = row.css('td').map { |cell| cell.text.squish }
      [cells[0], cells[1]]
    end
  end

  it 'says "nicht erfasst" in German where the name was not recorded, and names every other file' do
    expect(name_cells(:de)).to eq('Nord GmbH' => 'nicht erfasst', 'Süd AG' => 'Vertrag.pdf')
  end

  it 'says "not recorded" in English' do
    expect(name_cells(:en)).to eq('Nord GmbH' => 'not recorded', 'Süd AG' => 'Vertrag.pdf')
  end

  it 'still shows the carrier and the size of such an entry' do
    get admin_deletion_register_path

    row = Nokogiri::HTML(response.body).css('tbody tr').find { |each| each.text.include?('Nord GmbH') }
    expect(row.text.squish).to include('ConversationPostFile').and include('2,00 KB')
    expect(response.body).not_to include('translation missing', 'Translation missing')
  end
end
