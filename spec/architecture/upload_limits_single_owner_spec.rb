# frozen_string_literal: true

require 'rails_helper'

# What:  The upload limits of tickets, comments, documents and the messages of a
#        conversation have ONE owner, Lalabase::UploadLimits (lib/lalabase/upload_limits.rb).
#        No other file under app/, lib/ or config/ spells one of its byte numbers, and no
#        file of the four carriers writes a byte size or a limit constant of its own.
# Type:  Static guard without an allow list. A tripwire, not a proof.
# Why:   Three layers read the same numbers (the body limit, the check of a request's files,
#        the validator of each file). A number written a second time is a second limit, and
#        the looser one is the limit; the twin of media_limits_single_owner_spec.rb.
#
# How:   1. Every .rb, .rake, .erb and .js file under app/, lib/ and config/ is read for the
#           digits of the three byte numbers of the owner, an underscore allowed between any
#           two. The digits are read from the owner, so the guard follows a changed number.
#        2. The files of the four carriers are found by the names of their attachments and
#           the fields of their forms (ticket_document_file(s), post_document_file(s),
#           document_version_file) and, for a message of a conversation, by the name of its
#           file rows (conversation_post_file(s): its attachment is called `file`, a word
#           that stands everywhere). They may write no byte size (`20.megabytes`,
#           `5 * 1024`, a number of seven digits) and define no constant that names bytes,
#           files or uploads (MAX_FILES, UPLOAD_LIMIT, MAX_BYTE_SIZE). Other limits of those
#           files (a page size, a number of characters) are other rules.
#           A unit of one (`1.megabyte`) is a unit, not a limit, and stays allowed.
#
# Not seen (the person who reads the diff):
#   * a limit put together (`50 * 1_000_000`), read from the environment or in a file that
#     names none of the four carriers;
#   * a count of files written as a bare number (`files.size > 20`): a small number is
#     everywhere in code, so only the constant names are read for counts.
module UploadLimitsSingleOwnerGuard
  OWNER = 'lib/lalabase/upload_limits.rb'

  CARRIER_NAMES = /\b(?:ticket_document_files?|post_document_files?|document_version_file|conversation_post_files?)\b/

  # `20.megabytes`, `2.5.gigabytes`, `20 * 1024`, `20*1024`, a number of seven or more digits.
  # Not `1.megabyte(s)`: one unit converts, it bounds nothing.
  BYTE_SIZE = /
    (?<![\w.])(?!1\.(?:kilo|mega|giga)bytes?\b)\d+(?:\.\d+)?\.(?:kilo|mega|giga)bytes?\b
    | \b\d+\s*\*\s*1024\b
    | (?<![\w.])\d(?:_?\d){6,}(?![\w.])
  /x

  # A constant whose name speaks of bytes, files or uploads: MAX_FILES, UPLOAD_LIMIT,
  # MAX_BYTE_SIZE. Not MAX_PER_PAGE or MAX_TEXT_CHARS, which bound something else.
  LIMIT_CONSTANT = /^\s*(?:[A-Z]\w*::)*(?=[A-Z0-9_]*(?:BYTE|UPLOAD|FILE))[A-Z][A-Z0-9_]*\s*(?:\|\|)?=(?![=~>])/

  module_function

  def numbers
    [Lalabase::UploadLimits::MAX_FILE_BYTES, Lalabase::UploadLimits::MAX_REQUEST_BYTES,
     Lalabase::UploadLimits::NON_FILE_ALLOWANCE_BYTES]
  end

  def carrier_files
    (SourceScan.files - [OWNER]).select { |file| Rails.root.join(file).read.scrub.match?(CARRIER_NAMES) }
  end
end

RSpec.describe 'The upload limits have one owner' do
  let(:guard) { UploadLimitsSingleOwnerGuard }

  it 'reads the files it promises to read: the owner, and the carriers with their doors' do
    expect(SourceScan.files).to include(guard::OWNER)
    expect(SourceScan.files.size).to be > 1000
    expect(guard.carrier_files).to include(
      'app/models/ticket_document.rb', 'app/models/post_document.rb', 'app/models/document_version.rb',
      'app/services/actors/save_ticket.rb', 'app/services/actors/save_post_documents.rb',
      'app/services/actors/save_document.rb', 'app/services/actors/save_document_version.rb',
      'app/controllers/organisations/tickets_controller.rb', 'app/controllers/organisations/posts_controller.rb',
      'app/controllers/organisations/documents_controller.rb',
      'app/models/conversation_post_file.rb', 'app/models/conversation_post.rb',
      'app/services/actors/post_to_conversation.rb', 'app/services/actors/start_conversation.rb',
      'app/services/conversations/message_files.rb'
    )
  end

  it 'spells none of its byte numbers anywhere but in the owner' do
    guard.numbers.each do |number|
      expect(SourceScan.findings(SourceScan.literal(number), SourceScan.files - [guard::OWNER]))
        .to be_empty, "#{number} is a number of Lalabase::UploadLimits (#{guard::OWNER}): read it from there"
    end
  end

  it 'writes no byte size and no limit constant in a file of the four carriers' do
    advice = 'A limit of the upload doors belongs to Lalabase::UploadLimits (' \
             "#{guard::OWNER}); ask it (max_file_bytes, MAX_FILES_PER_REQUEST) instead"

    expect(SourceScan.findings(guard::BYTE_SIZE, guard.carrier_files)).to be_empty, advice
    expect(SourceScan.findings(guard::LIMIT_CONSTANT, guard.carrier_files)).to be_empty, advice
  end

  describe 'its patterns' do
    it 'finds a byte size in each of its forms and leaves a unit and small numbers alone' do
      ['20.megabytes', 'x = 2.5.gigabytes', '20 * 1024', 'size > 52_428_800', '121634816', '16.kilobytes'].each do |line|
        expect(line).to match(guard::BYTE_SIZE), line
      end
      ['chunk = io.read(1.megabyte)', 'bytes / 1.megabytes', 'limit: 20', 'id 123456', 'v1.2.3'].each do |line|
        expect(line).not_to match(guard::BYTE_SIZE), line
      end
    end

    it 'finds a constant named like a limit and leaves a comparison alone' do
      ['MAX_FILES = 5', '  UPLOAD_LIMIT = 3', 'Foo::MAX_BYTE_SIZE ||= 1'].each do |line|
        expect(line).to match(guard::LIMIT_CONSTANT), line
      end
      ['x == MAX_FILES', 'MAX_PER_PAGE = 100', 'MAX_TEXT_CHARS = 8_000', '# MAX_FILES = 5'].each do |line|
        expect(line).not_to match(guard::LIMIT_CONSTANT), line
      end
    end

    it 'follows the owner: the digits come from its numbers, underscores or not' do
      expect('52_428_800').to match(SourceScan.literal(52_428_800))
      expect('52428800').to match(SourceScan.literal(52_428_800))
      expect('152428800').not_to match(SourceScan.literal(52_428_800))
    end
  end
end
