# frozen_string_literal: true

require 'rails_helper'

# What:  The files of one message of a conversation are checked like the files of every
#        other request (FileUploads::Batch, context :conversation_post): at most 20, each
#        at most the file limit, one over either refuses them all. Its entries are
#        `{ io:, filename:, content_type: }` as well as uploaded files, and such an entry
#        is measured by the size its io names.
# Type:  Service spec. :ci_guard. The rule for every context:
#        spec/services/file_uploads/batch_spec.rb.
# Why:   An entry that could not be measured would be counted and never weighed here: the
#        check in front of the write would let any size through to the model.
RSpec.describe FileUploads::Batch, :ci_guard do
  include UploadFiles

  let(:max_bytes) { Lalabase::UploadLimits::MAX_FILE_BYTES }

  def entry(bytes, name = 'plan.pdf')
    { io: StringIO.new('x' * bytes), filename: name, content_type: 'application/pdf' }
  end

  # An io that names a size without holding the bytes.
  def entry_claiming(byte_size, name = 'film.mov')
    io = StringIO.new('x')
    io.define_singleton_method(:size) { byte_size }
    { io: io, filename: name, content_type: 'video/quicktime' }
  end

  def refusal
    yield
    raise 'expected a refusal'
  rescue described_class::Refused => e
    e
  end

  def check(files)
    described_class.call(context: :conversation_post, files: files)
  end

  it 'returns the entries to store, in their order and untouched' do
    files = [entry(1, 'eins.pdf'), text_upload(2, 'zwei.txt'), entry(3, 'drei.pdf')]

    expect(check(files)).to eq(files)
    expect(check([])).to eq([])
  end

  it 'takes 20 entries and refuses one more, all of them' do
    expect(check(Array.new(20) { entry(1) }).size).to eq(20)

    error = refusal { check(Array.new(21) { entry(1) }) }

    expect(error.code).to eq(:too_many_files)
    I18n.with_locale(:de) do
      expect(refusal { check(Array.new(21) { entry(1) }) }.message)
        .to eq('Nichts gespeichert: Höchstens 20 Dateien auf einmal, gewählt waren 21.')
    end
  end

  it 'takes an entry exactly at the file limit and refuses one byte more, with its name and size' do
    expect(check([entry_claiming(max_bytes)]).size).to eq(1)

    error = refusal { check([entry(1), entry_claiming(max_bytes + 1, 'riesig.mov')]) }

    expect(error.code).to eq(:file_too_large)
    expect(error.message).to include('riesig.mov').and include('51 MB')
  end

  it 'announces a refused entry with its numbers and never with its name' do
    events = upload_refusals { refusal { check([entry_claiming(max_bytes + 1, 'geheim-zebra.mov')]) } }

    expect(events).to eq([{ layer: :batch, reason: :file_too_large, limit: max_bytes, context: :conversation_post,
                            byte_size: max_bytes + 1 }])
    expect(events.to_s).not_to include('zebra')
  end

  it 'counts an entry whose io names no size and leaves its weight to the model' do
    reader, writer = IO.pipe
    writer.close

    expect(check([{ io: reader, filename: 'strom.bin', content_type: 'application/octet-stream' }]).size).to eq(1)
  ensure
    reader&.close
  end
end
