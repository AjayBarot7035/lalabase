# frozen_string_literal: true

require 'rails_helper'

# What:  ConversationsHelper#message_files_key and #message_files_reselect?, which the
#        "+" button of both forms of a conversation reads.
# Why:   the key of a refused form belongs to the form that was refused (`scope`): the
#        reply (:post) and the form that starts a conversation (:conversation) can stand
#        on one page, and a key kept for one must never name the field of the other, or
#        that field would take the files of the other form. The line that asks to choose
#        the files again stands only for the form whose files were refused.
# How:   Current.kept_message_files set as ConversationMessageFiles#keep_message_files
#        sets it, the helper asked for each scope.
RSpec.describe ConversationsHelper, type: :helper do
  let(:key) { SecureRandom.hex(16) }

  after { Current.reset }

  def keep(scope:, key: self.key, reselect: false)
    Current.kept_message_files = { scope: scope, key: key, reselect: reselect }
  end

  describe '#message_files_key' do
    it 'names the kept key for the form that was refused' do
      keep(scope: :post)

      expect(helper.message_files_key(:post)).to eq(key)
    end

    it 'draws a new key for the other form, and for a page where nothing was kept' do
      keep(scope: :post)
      other = helper.message_files_key(:conversation)

      expect(other).to match(/\A\h{32}\z/)
      expect(other).not_to eq(key)

      Current.reset
      expect(helper.message_files_key(:post)).to match(/\A\h{32}\z/)
    end

    it 'draws a new key where the refused form sent no key it could keep' do
      keep(scope: :post, key: nil)

      expect(helper.message_files_key(:post)).to match(/\A\h{32}\z/)
    end
  end

  describe '#message_files_reselect?' do
    it 'asks to choose again only for the form whose files were refused' do
      keep(scope: :conversation, reselect: true)

      expect(helper.message_files_reselect?(:conversation)).to be(true)
      expect(helper.message_files_reselect?(:post)).to be(false)
    end

    it 'asks nothing where the refused form carried no files, or nothing was kept' do
      keep(scope: :post, reselect: false)
      expect(helper.message_files_reselect?(:post)).to be(false)

      Current.reset
      expect(helper.message_files_reselect?(:post)).to be(false)
    end
  end
end
