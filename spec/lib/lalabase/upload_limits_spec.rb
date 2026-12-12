# frozen_string_literal: true

require 'rails_helper'

# What:  The numbers of the regular upload doors, as decided, and how they relate.
# Type:  Unit spec of the owner, Lalabase::UploadLimits. :ci_guard.
# Why:   Each number is read by several layers (the body limit, and later the check of a
#        request's files and the validator of each file). A change belongs here, once,
#        and this spec is where it is noticed.
RSpec.describe Lalabase::UploadLimits, :ci_guard do
  include UploadFiles

  it 'takes a file of up to 50 MB' do
    expect(described_class::MAX_FILE_BYTES).to eq(50 * 1024 * 1024)
  end

  it 'takes 20 files for a ticket, a comment or a message of a conversation and one for a document version' do
    expect(described_class::MAX_FILES_PER_REQUEST).to eq(ticket: 20, post: 20, document: 1, conversation_post: 20)
  end

  it 'takes a body of two files at the limit and 16 MB for the rest of the form' do
    expect(described_class::NON_FILE_ALLOWANCE_BYTES).to eq(16 * 1024 * 1024)
    expect(described_class::MAX_REQUEST_BYTES).to eq(116 * 1024 * 1024)
  end

  it 'holds an upload to the file limit and leaves the import of an archive and a stock rewrite unbounded' do
    expect(described_class.max_file_bytes).to eq(described_class::MAX_FILE_BYTES)
    expect(described_class.max_file_bytes(:upload)).to eq(described_class::MAX_FILE_BYTES)
    expect(described_class.max_file_bytes(:archive_import)).to be_nil
    expect(described_class.max_file_bytes(:stock)).to be_nil
    expect { described_class.max_file_bytes(:import) }.to raise_error(ArgumentError, /unknown file origin/)
  end

  it 'names a size in whole megabytes, rounded up so a refusal never names less than it refused' do
    expect(described_class.megabytes(50 * 1024 * 1024)).to eq(50)
    expect(described_class.megabytes((50 * 1024 * 1024) + 1)).to eq(51)
    expect(described_class.megabytes(1)).to eq(1)
  end

  it 'announces a refusal as one event and one warning line, with the facts it was given' do
    allow(Rails.logger).to receive(:warn)

    events = upload_refusals do
      described_class.announce_refusal(layer: :body, reason: :body_too_large, limit: 3, declared: 4)
    end

    expect(events).to eq([{ layer: :body, reason: :body_too_large, limit: 3, declared: 4 }])
    expect(Rails.logger).to have_received(:warn)
      .with('[UploadLimits] upload refused: layer=body reason=body_too_large limit=3 declared=4').once
  end
end
