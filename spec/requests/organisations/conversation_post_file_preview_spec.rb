# frozen_string_literal: true

require 'rails_helper'
require 'rake'

# What:  the small picture of an image sent in a conversation: which files have one, its
#        size, what an image that is not decoded is answered with, and what a deleted
#        conversation leaves behind of it.
# Why:   * a picture is made from bytes somebody sent, so only the fixed size and only the
#          images the ceilings of MediaLimits admit are made, whatever a request names;
#        * a made picture is a file of its own with an entry of its own in the register of
#          deletions. Rails names it after its original, and the register is read in the
#          admin area: the name of a conversation's file must not reach it that way.
# How:   real pictures through the actors of the web and the address a page asks; the
#        delete through its actor, and every job it enqueues run to the end.
RSpec.describe 'The preview of a file of a conversation', :ci_guard, type: :request do
  include ActiveJob::TestHelper
  include ConversationFiles
  include_context 'with conversations over a token'

  let(:eight_by_eight) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png').binread }
  let(:wide) { Vips::Image.black(900, 600).write_to_buffer('.png') }
  let(:conversation) { start_conversation(north) }
  let(:placeholder) { %r{/assets/media/preview_unavailable-\h+\.svg\z} }

  before { Prosopite.pause } # every example sends the same request several times

  after { Prosopite.resume }

  def send_file(bytes, name, type, to: conversation)
    post = in_org(to.organisation) do
      Actors::PostToConversation.call(conversation: Conversation.find(to.id), params: { body: '' }, current_user: author,
                                      files: [io_file(bytes, name, type)])
                                .then { |result| result.success? ? result.resource : raise(result.errors.to_s) }
    end
    in_org(to.organisation) { ConversationPostFile.find_by!(conversation_post_id: post.id) }
  end

  def address(file, door = :preview_organisation_conversation_post_file_path, **query)
    post = in_org(file.organisation) { ConversationPost.find(file.conversation_post_id) }
    public_send(door, file.organisation_id, post.conversation_id, post.id, file.id, **query)
  end

  def original(file) = address(file, :organisation_conversation_post_file_path)

  # What the report for a letter prints of the register (lib/tasks/deletion_register.rake).
  def register_report
    Rails.application.load_tasks unless Rake::Task.task_defined?('deletion_register:report')
    Rake::Task['deletion_register:report'].reenable
    printed = StringIO.new
    before = $stdout
    $stdout = printed
    Rake::Task['deletion_register:report'].invoke
    printed.string
  ensure
    $stdout = before
  end

  # With a page first, as in a browser: a picture writes no session (a login included).
  def enter(person)
    sign_in person
    get organisation_conversations_path(north)
  end

  def made_of(file) = ActiveStorage::VariantRecord.where(blob_id: file.file.blob.id)

  describe 'an image' do
    before { enter reader }

    it 'is answered as a picture of at most 400 by 400, made once' do
      file = send_file(wide, 'plan.png', 'image/png')

      get address(file)
      expect([response.status, response.media_type]).to eq([200, 'image/png'])
      picture = Vips::Image.new_from_buffer(response.body, '')
      expect([picture.width, picture.height]).to eq([400, 267])

      first = [response.body, response.headers['ETag'], made_of(file).ids]
      get address(file)
      expect([response.body, response.headers['ETag'], made_of(file).ids]).to eq(first)
      expect(first.last.size).to eq(1)
    end

    it 'takes no size and no operation from the request' do
      file = send_file(wide, 'plan.png', 'image/png')

      get address(file, resize_to_limit: [4, 4], variation_key: 'x', size: 4, format: 'png')
      picture = Vips::Image.new_from_buffer(response.body, '')
      expect(picture.width).to eq(400)
      expect(made_of(file).count).to eq(1)
    end

    it 'never carries the name of its original' do
      file = send_file(wide, 'zebra-angebot.png', 'image/png')
      get address(file)

      expect(response.headers['Content-Disposition']).to include('preview.png')
      expect(response.headers.to_h.to_s).not_to include('zebra')
      expect(made_of(file).first.image.blob.filename.to_s).to eq('preview.png')
    end
  end

  it 'is not there for a file that is no raster image, and makes nothing' do
    enter reader
    svg = Rails.root.join('spec/fixtures/files/avatar_bomb.svg').binread
    pdf = Rails.root.join('spec/fixtures/files/test_document.pdf').binread
    files = [send_file('Zeile', 'notiz.txt', 'text/plain'), send_file(svg, 'bild.svg', 'image/svg+xml'),
             send_file(pdf, 'blatt.pdf', 'application/pdf'), send_file("\x00\x00\x00\x18ftypmp42".b, 'film.mp4', 'video/mp4')]

    files.each do |file|
      expect(file).not_to be_picture
      get address(file)
      expect([response.status, response.body]).to eq([404, '']), file.file.filename.to_s
      expect(file.file.blob.reload.preview_image).not_to be_attached
    end
    expect(ActiveStorage::VariantRecord.count).to eq(0)
  end

  describe 'an image that is not decoded' do
    before { enter reader }

    def expect_placeholder(file)
      get address(file)
      expect(response).to have_http_status(:found)
      expect(response.location).to match(placeholder)
      expect(response.headers['Cache-Control']).to eq('no-store')
      expect(response.headers).not_to have_key('ETag')
    end

    it 'shows the placeholder, again and again, and the original stays open' do
      file = send_file(eight_by_eight, 'bild.png', 'image/png')
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)

      expect_placeholder(file)
      expect(file.file.blob.reload.metadata['lalabase_media']).to include('reason' => 'too_many_pixels')
      downloads = []
      ActiveSupport::Notifications.subscribed(->(*args) { downloads << args.first }, /service_(streaming_)?download/) do
        expect_placeholder(file)
      end
      expect(downloads).to be_empty
      expect(made_of(file)).to be_empty

      get original(file)
      expect([response.status, response.body.b]).to eq([200, eight_by_eight.b])
    end

    it 'shows no placeholder to somebody who does not read the conversation' do
      file = send_file(eight_by_eight, 'bild.png', 'image/png')
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)
      enter third
      get address(file)

      expect([response.status, response.headers['Location']]).to eq([404, nil])
    end

    # A picture refused now keeps no validator: a browser that holds the picture of before
    # is not told it still stands.
    it 'is no 304 for the picture a browser kept from before the refusal' do
      file = send_file(eight_by_eight, 'bild.png', 'image/png')
      get address(file)
      etag = response.headers['ETag']
      stub_const('MediaLimits::MAX_PIXELS', (8 * 8) - 1)
      MediaLimits::RefusalNote.keep(file.file.blob, MediaLimits::Refused.new(
                                                      reason: 'too_many_pixels',
                                                      measurement: MediaLimits::Measurement.new(width: 8, height: 8, bands: 3, bytes_per_sample: 1)
                                                    ))

      get address(file), headers: { 'If-None-Match' => etag }
      expect(response).to have_http_status(:found)
      expect(response.location).to match(placeholder)
    end

    # A header that reads well and a body that does not: the ceilings admit the file and the
    # decoder stops in the middle of it.
    # Not every libvips writes AVIF (no encoder on the CI runner): the AVIF is a
    # fixture whose picture data is overwritten behind its boxes.
    it 'answers a picture damaged behind its header with the placeholder' do
      gif = Vips::Image.gaussnoise(500, 400).cast(:uchar).bandjoin([128, 40]).copy(interpretation: :srgb).write_to_buffer('.gif')
      gif[gif.bytesize / 2, 400] = "\xFF".b * 400
      avif = Rails.root.join('spec/fixtures/files/media_cropped.avif').binread
      data = avif.index('mdat') + 4
      avif[data..] = "\xFF".b * (avif.bytesize - data)
      { '.gif' => ['image/gif', gif], '.avif' => ['image/avif', avif] }.each do |ending, (type, bytes)|
        file = send_file(bytes, "bild#{ending}", type)
        expect_placeholder(file)
        get original(file)
        expect([response.status, response.body.b]).to eq([200, bytes.b])
      end
    end

    # The row of a picture is committed before its bytes are stored.
    it 'keeps an error of the storage an error, and makes the picture again at the next request' do
      file = send_file(eight_by_eight, 'bild.png', 'image/png')
      path = address(file)
      allow(ActiveStorage::Blob.service).to receive(:upload).and_raise(Errno::ENOSPC)
      expect { get path }.to raise_error(Errno::ENOSPC)
      expect([made_of(file).count, AttachmentDeletionRecord.count]).to eq([0, 0])

      allow(ActiveStorage::Blob.service).to receive(:upload).and_call_original
      enter reader
      get path
      expect([response.status, response.media_type, made_of(file).count]).to eq([200, 'image/png', 1])
    end

    # What the disk service does on a full disk: a part of the picture is written,
    # then the copy raises, and nothing takes the part away. The disk is full for
    # every writer from then on, a temp file included: storage and temp files often
    # share one.
    it 'makes the picture again after the storage took only a part of it' do
      file = send_file(Vips::Image.gaussnoise(900, 600).cast(:uchar).write_to_buffer('.png'), 'bild.png', 'image/png')
      path = address(file)
      full = false
      allow(IO).to receive(:copy_stream).and_wrap_original do |copy, from, to, *rest|
        next copy.call(from, to, *rest) unless to.to_s.start_with?(ActiveStorage::Blob.service.root.to_s)

        File.binwrite(to, from.read(2_000))
        full = true
        raise Errno::ENOSPC
      end
      %i[new open create].each do |way|
        allow(Tempfile).to receive(way).and_wrap_original do |make, *args, **options, &block|
          full ? raise(Errno::ENOSPC) : make.call(*args, **options, &block)
        end
      end
      expect { get path }.to raise_error(Errno::ENOSPC)
      expect([made_of(file).count, ActiveStorage::Attachment.where(record_type: 'ActiveStorage::VariantRecord').count,
              AttachmentDeletionRecord.count]).to eq([0, 0, 0])

      RSpec::Mocks.space.proxy_for(IO).reset
      RSpec::Mocks.space.proxy_for(Tempfile).reset
      enter reader
      get path
      blob = made_of(file).sole.image.blob
      expect([response.status, response.body.bytesize]).to eq([200, blob.byte_size])
      expect(ActiveStorage::Blob.service.download(blob.key).bytesize).to eq(blob.byte_size)
    end

    # An error that is no error of the storage, after the picture was made.
    it 'forgets a picture whose bytes were never stored, whatever stopped them' do
      file = send_file(eight_by_eight, 'bild.png', 'image/png')
      path = address(file)
      allow(ActiveStorage::Blob.service).to receive(:upload).and_raise('broken')
      expect { get path }.to raise_error('broken')
      expect([made_of(file).count, ActiveStorage::Attachment.where(record_type: 'ActiveStorage::VariantRecord').count])
        .to eq([0, 0])
    end

    it 'keeps an error before the picture is made an error, when it is none of the picture' do
      file = send_file(eight_by_eight, 'bild.png', 'image/png')
      path = address(file)
      [ActiveStorage::IntegrityError, ActiveRecord::ConnectionNotEstablished, Errno::ENOSPC, IOError].each do |error|
        allow_any_instance_of(ActiveStorage::Blob).to receive(:open).and_raise(error)
        expect { get path }.to raise_error(error)
        enter reader
      end
    end

    # A queue that takes nothing, after the bytes were stored: the picture is there.
    it 'keeps a picture whose bytes are stored, whatever fails behind it' do
      file = send_file(eight_by_eight, 'bild.png', 'image/png')
      path = address(file)
      allow_any_instance_of(ActiveStorage::Attachment).to receive(:analyze_blob_later).and_raise('no queue')
      expect { get path }.to raise_error('no queue')

      enter reader
      get path
      expect([response.status, made_of(file).count, AttachmentDeletionRecord.count]).to eq([200, 1, 0])
    end

    it 'answers a damaged picture with the placeholder' do
      webp = Rails.root.join('spec/fixtures/files/landscape.webp').binread
      { 'bild.png' => ['image/png', eight_by_eight.byteslice(0, 20)], 'bild.webp' => ['image/webp', webp.byteslice(0, 22)],
        'bild.jpg' => ['image/jpeg', "\xFF\xD8\xFF\xE0".b + ("\0" * 60)] }.each do |name, (type, bytes)|
        file = send_file(bytes, name, type)
        expect(file).to be_picture, name
        expect_placeholder(file)
        get original(file)
        expect([response.status, response.body.b]).to eq([200, bytes.b])
      end
    end
  end

  describe 'once the conversation is deleted' do
    around { |example| with_test_queue_adapter { example.run } }

    it 'is gone with the original, and the register names neither' do
      file = send_file(wide, 'zebra-angebot.png', 'image/png')
      elsewhere = send_file(wide, 'anderswo.png', 'image/png', to: start_conversation(north, title: 'Zweite'))
      enter reader
      get address(file)
      get address(elsewhere)
      keys = [file.file.blob.key, made_of(file).first.image.blob.key]
      kept = [elsewhere.file.blob.key, made_of(elsewhere).first.image.blob.key]
      clear_enqueued_jobs

      in_org(north) do
        result = Actors::DestroyConversation.call(conversation: Conversation.find(conversation.id), current_user: author)
        expect(result).to be_success
      end
      ActsAsTenant.current_tenant = nil
      drain_enqueued_jobs

      entries = AttachmentDeletionRecord.all.to_a
      expect(entries.map { |entry| [entry.storage_key, entry.record_type, entry.filename] })
        .to contain_exactly([keys.first, 'ConversationPostFile', ''], [keys.second, 'ActiveStorage::VariantRecord', 'preview.png'])
      expect(entries.map(&:attributes).to_s).not_to match(/zebra|angebot/i)
      report = register_report
      expect(report).to include('Eintraege gesamt:            2', 'nicht erfasst', 'preview.png')
      expect(report).not_to match(/zebra|angebot/i)
      expect(keys.map { |key| on_storage?(key) }).to eq([false, false])
      expect(kept.map { |key| on_storage?(key) }).to eq([true, true])
    end
  end

  it 'answers a conversation deleted while its picture is made like one that is not there' do
    file = send_file(wide, 'plan.png', 'image/png')
    enter reader
    path = address(file)
    allow_any_instance_of(ConversationPostFile).to receive(:preview_blob).and_raise(ActiveRecord::InvalidForeignKey, 'gone')

    get path
    expect([response.status, response.body, response.headers['ETag']]).to eq([404, '', nil])
  end
end
