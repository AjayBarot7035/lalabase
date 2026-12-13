# frozen_string_literal: true

require 'rails_helper'

# What:  A page that shows a picture names a variant and makes none. The decode happens
#        when the browser asks for the picture, in a request of its own.
# Type:  View spec over the places that draw a variant: the attachment tile, a picture in
#        a rich text, the profile picture and a file of a message of a conversation.
# Why:   MediaLimits::DecodeGate refuses an image over a ceiling by raising. That is the
#        answer of ONE picture, a placeholder, only while the variant is made in the
#        picture's own request. A template that made its variant while the page is built
#        (`.processed`, `.url` of a variant on a service that needs the file) would hand
#        the refusal to the page: one refused picture in a ticket, and the ticket is an
#        error page for everybody.
#
# The storage is closed here: fetching a file raises, by whichever method. A variant and
# a preview are both made from the bytes of the file, so a page that renders has made
# neither.
RSpec.describe 'A page that names a variant decodes nothing', type: :view do
  let(:organisation) { create(:organisation) }
  let(:ticket) do
    project = create(:project, organisation: organisation)
    create(:ticket, project: project, organisation: organisation)
  end
  let(:picture) { Rails.root.join('spec/fixtures/files/avatar_quadrants.png') }
  let(:representation_link) { %r{/rails/active_storage/representations/(?:redirect|proxy)/} }

  before do
    ActsAsTenant.current_tenant = organisation
    %i[open download download_chunk].each do |fetch|
      allow(ActiveStorage::Blob.service).to receive(fetch).and_raise('file fetched while the page was built')
    end
  end

  after { ActsAsTenant.current_tenant = nil }

  def image_sources(html)
    Nokogiri::HTML.fragment(html).css('img').pluck('src')
  end

  describe 'the attachment tile' do
    def tile(document)
      render partial: 'shared/attachment', locals: { document: document, file_accessor: :ticket_document_file }
      rendered
    end

    it 'links the variant of an image' do
      document = create(:ticket_document, :with_png, ticket: ticket, organisation: organisation)
      expect(document.ticket_document_file).to be_variable

      expect(image_sources(tile(document))).to include(match(representation_link))
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end

    it 'links the preview of a PDF and runs no previewer' do
      document = create(:ticket_document, :with_png, ticket: ticket, organisation: organisation)
      document.ticket_document_file.attach(io: StringIO.new("%PDF-1.4\n%page\n"), filename: 'paper.pdf',
                                           content_type: 'application/pdf')
      # No previewer program is installed where the guards run; the tile asks only this.
      allow(ActiveStorage::Previewer::PopplerPDFPreviewer).to receive(:accept?) { |blob| blob.content_type == 'application/pdf' }
      expect(document.ticket_document_file).to be_previewable

      expect(image_sources(tile(document))).to include(match(representation_link))
      expect(document.ticket_document_file.blob.preview_image).not_to be_attached
    end

    it 'links an image a refusal already stands at: the tile does not read the note' do
      document = create(:ticket_document, :with_png, ticket: ticket, organisation: organisation)
      blob = document.ticket_document_file.blob
      blob.update_columns(metadata: blob.metadata.merge(
        MediaLimits::RefusalNote::KEY => { 'rule' => MediaLimits::RefusalNote::RULE, 'reason' => 'too_many_pixels',
                                           'width' => 100_000, 'height' => 100_000, 'bands' => 3, 'bytes_per_sample' => 1 }
      ))

      expect(image_sources(tile(document.reload))).to include(match(representation_link))
    end
  end

  describe 'a picture in a rich text' do
    let(:blob) do
      ActiveStorage::Blob.create_and_upload!(io: picture.open, filename: 'screenshot.png', content_type: 'image/png')
    end

    it 'uses a custom caption as the original download link' do
      captioned = ActionText::Attachment.from_attachable(blob, caption: 'Original screenshot')
      render partial: 'active_storage/blobs/blob', locals: { blob: captioned }
      link = Nokogiri::HTML.fragment(rendered).at_css('figcaption a')

      expect(link.text).to eq('Original screenshot')
      expect(link['href']).to include('/rails/active_storage/blobs/', 'disposition=attachment')
    end

    it 'links the display variant and the zoom variant' do
      render partial: 'active_storage/blobs/blob', locals: { blob: blob }
      fragment = Nokogiri::HTML.fragment(rendered)

      expect(fragment.at_css('img')['src']).to match(representation_link)
      expect(fragment.at_css('a.attachment__zoom')['href']).to match(representation_link)
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end
  end

  describe 'the profile picture' do
    it 'links the thumb variant' do
      user = create(:user)
      user.avatar.attach(io: picture.open, filename: 'avatar.png', content_type: 'image/png')

      html = render(Neo::Users::AvatarComponent.new(user: user.reload))

      expect(image_sources(html)).to include(match(representation_link))
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end
  end

  describe 'a file of a message of a conversation' do
    let(:door) { %r{\A/org/[\h-]+/conversations/[\h-]+/posts/[\h-]+/files/[\h-]+(/preview|\?conversation_view=\h{32})?\z} }

    # An image, a PDF and a file nobody previews, on rows whose bytes cannot be read. Read by
    # their sender, so the links that take a file back are drawn as well.
    it 'names the two addresses of the conversation, and reads no file' do
      post = create(:conversation_post)
      pdf = Rails.root.join('spec/fixtures/files/test_document.pdf').binread
      files = [[picture.binread, 'bild.png', 'image/png'], [pdf, 'blatt.pdf', 'application/pdf'], ['x', 'notiz.txt', 'text/plain']]
      Prosopite.pause do # storing a file asks per file, drawing one must not
        files.each.with_index(1) do |(bytes, filename, type), position|
          create(:conversation_post_file, conversation_post: post, position: position, bytes: bytes, filename: filename, content_type: type)
        end
      end
      post.update_columns(files_count: 3)
      allow(ActiveStorage::Previewer::PopplerPDFPreviewer).to receive(:accept?).and_return(true)
      allow(view).to receive(:current_user).and_return(post.user)

      render partial: 'organisations/conversations/files', locals: { post: ConversationPost.with_files.find(post.id) }

      expect(image_sources(rendered)).to contain_exactly(match(door).and(end_with('/preview')))
      expect(Nokogiri::HTML.fragment(rendered).css('a').pluck('href')).to all(match(door))
      expect(Nokogiri::HTML.fragment(rendered).css('a[data-conversation-file-withdraw]').size).to eq(3)
      expect(rendered).not_to include('active_storage')
      expect(ActiveStorage::VariantRecord.count).to eq(0)
    end
  end

  # The closed storage is the way a picture is made: asked for outside a page, the same
  # variant and the same preview raise.
  describe 'the closed storage' do
    it 'stops a variant' do
      blob = ActiveStorage::Blob.create_and_upload!(io: picture.open, filename: 'picture.png', content_type: 'image/png')

      expect { blob.variant(resize_to_limit: [4, 4]).processed }.to raise_error('file fetched while the page was built')
    end

    it 'stops a preview' do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("%PDF-1.4\n%page\n"), filename: 'paper.pdf',
                                                    content_type: 'application/pdf', identify: false)
      allow(ActiveStorage::Previewer::PopplerPDFPreviewer).to receive(:accept?) { |candidate| candidate.content_type == 'application/pdf' }

      expect { blob.preview(resize_to_limit: [4, 4]).processed }.to raise_error('file fetched while the page was built')
    end
  end
end
