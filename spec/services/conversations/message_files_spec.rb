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

  # => the temporary files made from here on; a removed one has no path.
  def temporary_files
    [].tap do |made|
      allow(Tempfile).to(receive(:new).and_wrap_original { |original, *args, **options| original.call(*args, **options).tap { |file| made << file } })
    end
  end

  it 'answers with the files it was handed, and stores nothing by being asked' do
    keys = uploaded_keys do
      files = described_class.call(files: [io_file, text_upload(2)])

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
    spools = temporary_files
    upload = text_upload(4, 'formular.txt')

    stored(described_class.call(files: [io_file('eins'), upload, io_file('zwei')]))

    expect(spools.size).to eq(2)
    expect(spools.map(&:path)).to all(be_nil)
    expect(upload.tempfile).not_to be_closed
  end

  it 'removes its temporary files when the copy breaks, too' do
    spools = temporary_files
    allow(ActiveStorage::Blob.service).to receive(:upload).and_raise(Errno::ENOSPC)
    allow(Rails.error).to receive(:report)

    expect(refusal { stored(described_class.call(files: [io_file('eins'), io_file('zwei')])) }.code).to eq(:files_not_stored)

    expect(spools.size).to eq(2)
    expect(spools.map(&:path)).to all(be_nil)
  end

  it 'removes the temporary file of an entry that breaks while it is read, whatever it raises' do
    spools = temporary_files
    allow(Rails.error).to receive(:report)

    [IOError, NoMethodError].each do |error|
      broken = StringIO.new('x').tap { |io| io.define_singleton_method(:rewind) { raise error, 'broken' } }
      files = described_class.call(files: [io_file('eins'), { io: broken, filename: 'zwei.txt' }])

      expect { stored(files) }.to raise_error(error == IOError ? Actors::ActorError : error)
    end

    expect(spools.size).to eq(4)
    expect(spools.map(&:path)).to all(be_nil)
  end

  # Something in front of the writer may have read the file of a request already.
  it 'stores an uploaded file from its start, wherever it was read to' do
    upload = text_upload(4, 'formular.txt')
    whole = upload.read
    expect(whole.bytesize).to eq(4)

    expect(stored(described_class.call(files: [upload])).map(&:download)).to eq([whole])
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

  # A copy that breaks halfway leaves a part of the file on a disk storage. The removal is
  # registered before the copy starts, so the part goes as well.
  it 'removes the part of a file whose copy broke halfway' do
    service = ActiveStorage::Blob.service
    parts = []
    allow(service).to receive(:upload).and_wrap_original do |_original, key, _io, **|
      FileUtils.mkdir_p(File.dirname(service.path_for(key)))
      File.binwrite(service.path_for(key), 'ha')
      parts << key
      raise Errno::ENOSPC
    end
    allow(Rails.error).to receive(:report)

    expect(refusal { stored(described_class.call(files: [io_file('halb')])) }.code).to eq(:files_not_stored)

    expect(parts.size).to eq(1)
    expect(parts.map { |key| on_storage?(key) }).to eq([false])
  end

  it 'copies again when it is used after a rollback: what it remembered went with that transaction' do
    files = described_class.call(files: [io_file('noch einmal')])
    first = nil
    per_file do
      ActiveRecord::Base.transaction(requires_new: true) do
        first = files.store!.map(&:key)
        raise ActiveRecord::Rollback
      end
    end

    second = stored(files).map(&:key)

    expect(second).not_to eq(first)
    expect(second.map { |key| on_storage?(key) }).to eq([true])
    expect(files.blobs.map(&:download)).to eq(['noch einmal'])
    expect(ActiveStorage::Blob.where(key: first + second).pluck(:key)).to eq(second)
  end

  # The word of the writer ("a message stands with these files") is said inside a
  # transaction and belongs to it, whichever transaction stored the files.
  describe 'the word that a message was written with the files' do
    it 'refuses them for another message while that transaction stands, a savepoint that was released too' do
      files = described_class.call(files: [])

      ActiveRecord::Base.transaction(requires_new: true) do
        ActiveRecord::Base.transaction(requires_new: true) { files.written! }

        expect(refusal { described_class.call(files: files) }.code).to eq(:invalid_file)
      end
      expect(refusal { described_class.call(files: files) }.code).to eq(:invalid_file)
    end

    it 'is taken back when the transaction around it rolls back, for a list without a file as well' do
      files = described_class.call(files: [])

      ActiveRecord::Base.transaction(requires_new: true) do
        ActiveRecord::Base.transaction(requires_new: true) { files.written! }
        raise ActiveRecord::Rollback
      end

      expect(described_class.call(files: files)).to be(files)
    end

    it 'is taken back by a savepoint that rolls back, and the files stored around it stay stored' do
      files = described_class.call(files: [io_file('bleibt')])

      per_file do
        ActiveRecord::Base.transaction(requires_new: true) do
          key = files.store!.first.key
          ActiveRecord::Base.transaction(requires_new: true) do
            files.written!
            raise ActiveRecord::Rollback
          end

          expect(described_class.call(files: files)).to be(files)
          expect(files.blobs.map(&:key)).to eq([key])
          expect(on_storage?(key)).to be(true)
        end
      end
    end
  end

  it 'takes only an uploaded file of a request for one: a look-alike that names its own size is refused' do
    bytes = StringIO.new('x' * 500)
    bytes.define_singleton_method(:size) { 3 }
    look_alike = Struct.new(:tempfile, :original_filename, :content_type).new(bytes, 'klein.bin', 'application/octet-stream')

    keys = uploaded_keys { expect(refusal { described_class.call(files: [look_alike]) }.code).to eq(:invalid_file) }

    expect(keys).to be_empty
  end

  it 'refuses a name or a type that cannot be stored: a NUL byte, no name, bytes that are no text' do
    [text_upload(1, "a\u0000b.txt"), io_file('x', "a\u0000b.txt"), io_file('x', ''), io_file('x', '   '),
     io_file('x', "\xFF.txt".b), io_file('x', 'a.txt', "text/\u0000plain"), io_file('x', 'a.txt', :text),
     Rack::Test::UploadedFile.new(StringIO.new('x'), "text/\u0000plain", original_filename: 'a.txt'),
     io_file('x', 'a.txt'.encode(Encoding::UTF_16LE)), io_file('x', 'a.txt', 'text/plain'.encode(Encoding::UTF_16LE))].each do |file|
      keys = uploaded_keys { expect(refusal { described_class.call(files: [file]) }.code).to eq(:invalid_file) }

      expect(keys).to be_empty
    end
  end

  it 'answers whatever a storage raises when it takes no bytes as not stored' do
    allow(Rails.error).to receive(:report)

    [Errno::ENOSPC, IOError, Timeout::Error, ActiveStorage::IntegrityError].each do |error|
      allow(ActiveStorage::Blob.service).to receive(:upload).and_raise(error)

      expect(refusal { stored(described_class.call(files: [io_file])) }.code).to eq(:files_not_stored), error.name
    end
  end

  describe 'an io that cannot go back' do
    let(:pipe) { IO.pipe }
    let(:files) { described_class.call(files: [{ io: pipe.first, filename: 'leitung.txt', content_type: 'text/plain' }]) }

    before do
      pipe.last.write('aus der Leitung')
      pipe.last.close
    end

    after { pipe.first.close }

    it 'is read from where it stands' do
      expect(stored(files).map(&:download)).to eq(['aus der Leitung'])
    end

    it 'is not read a second time after a rollback: its bytes are gone, and an empty file would be a lie' do
      allow(Rails.error).to receive(:report)
      per_file do
        ActiveRecord::Base.transaction(requires_new: true) do
          files.store!
          raise ActiveRecord::Rollback
        end
      end

      keys = uploaded_keys { expect(refusal { stored(files) }.code).to eq(:files_not_stored) }

      expect(keys).to be_empty
    end

    it 'is not read a second time either when a later entry failed before anything was stored' do
      allow(Rails.error).to receive(:report)
      later = { io: StringIO.new('x').tap(&:close), filename: 'spaeter.txt' }
      both = described_class.call(files: [{ io: pipe.first, filename: 'leitung.txt' }, later])
      expect(refusal { stored(both) }.code).to eq(:files_not_stored)
      later[:io] = StringIO.new('jetzt lesbar')

      keys = uploaded_keys { expect(refusal { stored(both) }.code).to eq(:files_not_stored) }

      expect(keys).to be_empty
    end

    it 'is still read after a call that read nothing: stored outside a transaction by mistake' do
      expect { files.store! }.to raise_error(ArgumentError, /needs the transaction of the write/)

      expect(stored(files).map(&:download)).to eq(['aus der Leitung'])
    end
  end

  it 'refuses an io that has no way back at all when it is used again after a rollback' do
    allow(Rails.error).to receive(:report)
    once = Class.new do
      def initialize = @bytes = StringIO.new('einmal lesbar')
      def read(...) = @bytes.read(...)
    end.new
    files = described_class.call(files: [{ io: once, filename: 'einmal.txt' }])
    per_file do
      ActiveRecord::Base.transaction(requires_new: true) do
        expect(files.store!.map(&:download)).to eq(['einmal lesbar'])
        raise ActiveRecord::Rollback
      end
    end

    keys = uploaded_keys { expect(refusal { stored(files) }.code).to eq(:files_not_stored) }

    expect(keys).to be_empty
  end

  it 'refuses the files when an entry cannot be read, reported without a name' do
    reported = []
    allow(Rails.error).to receive(:report) { |error, **options| reported << [error.class, options[:context][:step], error.message] }
    closed = StringIO.new('x').tap(&:close)

    keys = uploaded_keys do
      files = described_class.call(files: [io_file('eins', 'geheim-zebra.txt'), { io: closed, filename: 'geheim-zebra-2.txt' }])
      expect(refusal { stored(files) }.code).to eq(:files_not_stored)
    end

    expect(keys).to be_empty
    expect(reported.map { |entry| entry.first(2) }).to eq([[IOError, 'conversation message files: read']])
    expect(reported.to_s).not_to include('zebra')
  end

  # Active Storage reads the type from the bytes where they carry a signature. Bytes that
  # carry none (plain text) keep the type that was named, then the one their name ends in:
  # the stored type of such a file is the sender's word.
  it 'stores the type the bytes show, and for bytes that show none the type that was named' do
    png = Rails.root.join('spec/fixtures/files/test_avatar.png').binread
    files = described_class.call(files: [{ io: StringIO.new(png), filename: 'bild.txt', content_type: 'text/plain' },
                                         io_file('<p>Text</p>', 'seite.txt', 'text/html'),
                                         { io: StringIO.new('a;b'), filename: 'liste.csv' }])

    expect(stored(files).map(&:content_type)).to eq(%w[image/png text/html text/csv])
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
