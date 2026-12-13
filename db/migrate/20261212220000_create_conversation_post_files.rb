# frozen_string_literal: true

# The files of a message of a conversation: one row per file, in the order of
# the message (position 1, 2, 3 inside each message). The file itself hangs at
# the row as an Active Storage attachment. Purely additive.
#
# ⚠️ Neither foreign key cascades, unlike every other table of the
# conversations. The database would remove the row and leave the attachment and
# the stored file behind. A path that deletes messages (or an organisation)
# without destroying their file rows through the model first fails loudly.
#
# Two counters on the message: files_count, the number of rows written with it,
# and withdrawn_files_count, the number of files taken back since (a file taken
# back leaves no row). Both with a constant default, which PostgreSQL stores
# without rewriting the table.
class CreateConversationPostFiles < ActiveRecord::Migration[8.1]
  def change
    create_table :conversation_post_files, id: :uuid do |t|
      t.references :organisation, type: :uuid, null: false, index: true, foreign_key: true
      t.references :conversation_post, type: :uuid, null: false, index: false, foreign_key: true
      t.integer :position, null: false
      t.timestamps
      t.index %i[conversation_post_id position], unique: true,
                                                 name: 'index_conversation_post_files_on_post_and_position'
      t.check_constraint 'position > 0', name: 'conversation_post_files_position_positive'
    end

    change_table :conversation_posts, bulk: true do |t|
      t.integer :files_count, null: false, default: 0
      t.integer :withdrawn_files_count, null: false, default: 0
      t.check_constraint 'files_count >= 0', name: 'conversation_posts_files_count_not_negative'
      t.check_constraint 'withdrawn_files_count >= 0', name: 'conversation_posts_withdrawn_files_count_not_negative'
    end
  end
end
