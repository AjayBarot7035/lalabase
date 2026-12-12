# frozen_string_literal: true

require 'rails_helper'

# What: Conversations::MessageFiles, the step both writers of a message take for its
#   files: the entries are checked when they are handed over, stored once inside the
#   transaction of the write, and their bytes go again when that transaction does not
#   commit.
# Why: the writers hold their rules by this step (spec/services/actors/
#   conversation_message_files_spec.rb shows them through the writers); what is asked
#   here is the step itself: what passes through it twice, what it cleans up of its own
#   temporary files, and that a removal that fails is reported and raises nothing.
RSpec.describe Conversations::MessageFiles, :ci_guard, type: :service do
  include UploadFiles
  include ConversationFiles

  def refusal
    yield
    raise 'expected a refusal'
  rescue Actors::ActorError => e
    e
  end

  # Stores inside a transaction of its own, as a writer does. Paused for Prosopite:
  # Active Storage asks once per file (UploadFiles#per_file).
  def stored(files)
    per_file { ActiveRecord::Base.transaction(requires_new: true) { files.store! } }
  end

  it 'answers with the files it was handed, and stores nothing by being asked' do
    keys = uploaded_keys do
      files = described_class.call(files: [io_file, text_upload(2)])

      expect(files.size).to eq(2)
      expect(files).not_to be_empty
      expect(described_class.call(files: [])).to be_empty
      expect { files.blobs }.to raise_error(ArgumentError, /before #store!/)
    end

    expect(keys).to be_empty
  end

  it 'passes what it answered through unchanged, so a second writer copies nothing again' do
    files = described_class.call(files: [io_file('eins'), io_file('zwei')])

    keys = uploaded_keys do
      stored(files)
      expect(described_class.call(files: files)).to equal(files)
      expect(stored(files)).to eq(files.blobs)
    end

    expect(keys).to eq(files.blobs.map(&:key))
    expect(files.blobs.map(&:download)).to eq(%w[eins zwei])
  end

  it 'refuses a list that holds anything but uploaded files and entries, and a value that is no list' do
    [[io_file, 'signiert'], [ActiveStorage::Blob.new], 'datei.txt', nil, { io: StringIO.new('x'), filename: 'a.txt' },
     [{ io: StringIO.new('x'), filename: :a }], [{ 'io' => StringIO.new('x'), 'filename' => 'a.txt' }]].each do |files|
      expect(refusal { described_class.call(files: files) }.code).to eq(:invalid_file), files.inspect
    end
  end

  it 'asks the limits of a message of a conversation, by their owner' do
    expect(described_class::CONTEXT).to eq(:conversation_post)
    expect(refusal { described_class.call(files: Array.new(21) { io_file }) }.code).to eq(:too_many_files)
  end

  it 'reads an entry once into a temporary file of its own and removes that file again' do
    spools = []
    allow(Tempfile).to(receive(:new).and_wrap_original { |original, *args, **options| original.call(*args, **options).tap { |file| spools << file } })
    upload = text_upload(4, 'formular.txt')

    stored(described_class.call(files: [io_file('eins'), upload, io_file('zwei')]))

    expect(spools.size).to eq(2)
    expect(spools.map(&:path)).to all(be_nil)
    expect(upload.tempfile).not_to be_closed
  end

  it 'removes its temporary files when the copy breaks, too' do
    spools = []
    allow(Tempfile).to(receive(:new).and_wrap_original { |original, *args, **options| original.call(*args, **options).tap { |file| spools << file } })
    allow(ActiveStorage::Blob.service).to receive(:upload).and_raise(Errno::ENOSPC)
    allow(Rails.error).to receive(:report)

    expect(refusal { stored(described_class.call(files: [io_file('eins'), io_file('zwei')])) }.code).to eq(:files_not_stored)

    expect(spools.size).to eq(2)
    expect(spools.map(&:path)).to all(be_nil)
  end

  it 'removes the bytes when the transaction it stored them in rolls back, and keeps them when it commits' do
    kept = described_class.call(files: [io_file('bleibt')])
    gone = described_class.call(files: [io_file('geht'), io_file('geht auch')])

    stored(kept)
    gone_keys = nil
    per_file do
      ActiveRecord::Base.transaction(requires_new: true) do
        gone_keys = gone.store!.map(&:key)
        expect(gone_keys.map { |key| on_storage?(key) }).to eq([true, true])
        raise ActiveRecord::Rollback
      end
    end

    expect(on_storage?(kept.blobs.first.key)).to be(true)
    expect(gone_keys.map { |key| on_storage?(key) }).to eq([false, false])
    expect(ActiveStorage::Blob.where(key: gone_keys)).not_to exist
    expect(ActiveStorage::Blob.where(key: kept.blobs.first.key)).to exist
  end

  it 'stores nothing outside a transaction: the removal would have nothing to hang on' do
    keys = uploaded_keys do
      expect { described_class.call(files: [io_file]).store! }.to raise_error(ArgumentError, /needs the transaction of the write/)
    end

    expect(keys).to be_empty
  end

  it 'reports a removal that fails and raises nothing: the rollback is not turned into another error' do
    reported = []
    allow(Rails.error).to receive(:report) { |error, **options| reported << [error.class, options[:context][:step]] }
    allow(ActiveStorage::Blob.service).to receive(:delete).and_raise(Errno::EACCES)

    expect do
      ActiveRecord::Base.transaction(requires_new: true) do
        described_class.call(files: [io_file]).store!
        raise ActiveRecord::Rollback
      end
    end.not_to raise_error

    expect(reported).to eq([[Errno::EACCES, 'conversation message files: remove after rollback']])
  end

  it 'names no file in what it reports' do
    reported = []
    allow(Rails.error).to receive(:report) { |error, **options| reported << [error.message, options.inspect] }
    allow(ActiveStorage::Blob.service).to receive(:upload).and_raise(Errno::ENOSPC)

    refusal { stored(described_class.call(files: [io_file('x', 'geheim-zebra.txt')])) }

    expect(reported.size).to eq(1)
    expect(reported.to_s).not_to include('zebra')
  end
end
