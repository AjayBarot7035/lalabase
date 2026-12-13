# frozen_string_literal: true

# One entry in a conversation: a message somebody wrote, or a system entry
# ("somebody was added").
#
# * A message has a text (the rich text `content`) or at least one file, or
#   both, and no system_event. A text of blanks alone is no text.
# * A system entry has a system_event, no text and no file. It holds a key and ids
#   (subject_user, second_user, invitation), never a name and never a
#   sentence: the names are read when the entry is shown, so an erased account
#   reads as anonymous there too. The keys that are written stand in
#   SystemEvents; the model validates the shape of a key, not the list.
#
# The author is always a person (user). origin says through which door the
# post came; only `web` is written so far.
#
# ⚠️ For whoever writes the first one: the model holds the conversation and the
# invitation to the row's organisation. It does not check that the author, or
# the people a system entry is about (subject_user, second_user), belong to
# it: users carry no organisation. The writer takes the author from the
# signed-in participant and the others from the members it may pick from.
#
# On purpose this model has no embeddings (no fragments) and no activity trail
# (not Trackable): a conversation is not searched, not read by the assistant
# and not listed in a feed.
#
# THE FILES of a message are rows of their own (conversation_post_files, one
# ConversationPostFile per file, in the order they were handed over), written
# with the message by its writers (Actors::PostToConversation; the bytes are
# stored before the write, Conversations::MessageFiles). A message of files
# alone has no rich text record and no plain text mirror, as a system entry
# has none. files_count is how many files the message has: the rows written
# with it, less those taken back since. withdrawn_files_count is how many were
# taken back (Actors::WithdrawConversationPostFile). A page says both and subtracts
# neither from the other. Whoever reads the message reads its files: they are
# read through it (.with_files behind .visible_to), never by a reader of
# their own, and fetched one by one through the door that asks the same rule
# (Organisations::ConversationPostFilesController). The posts of a conversation
# are deleted in one statement (Conversation#delete_posts), which destroys the
# file rows first.
#
# Who reads a post is the rule of its conversation: .visible_to joins the
# conversation and merges Conversation.visible_to.
#
# THE ORDER of the posts of a conversation is `position` (1, 2, 3 in each
# conversation), taken when the post is created
# (Conversation.take_post_position!, which says why it is no time). One order
# for writing, listing, paging and reading up to a post: .in_order,
# .after_position and .before_position are its only spellings. created_at is
# the time a post shows and orders nothing.
#
# A message keeps the TRANSLATIONS its readers asked for (translations: one
# text per language, plain text). A post is never changed after it was written,
# so a translation never goes stale; the first one of a language is kept and
# shown to every reader who asks for that language (#keep_translation!).
# Whoever reads the message reads its translations: they are a column of this
# row and have no reader of their own. Who makes one, and when a provider is
# asked: Conversations::PostTranslation.
class ConversationPost < ApplicationRecord
  MESSAGE = 'message'
  SYSTEM = 'system'
  KINDS = [MESSAGE, SYSTEM].freeze
  ORIGINS = %w[web token assistant].freeze
  # A key, never a sentence: lower case, digits and underscores.
  SYSTEM_EVENT_FORMAT = /\A[a-z0-9_]{1,64}\z/

  # The keys of the system entries and the groups a reader asks by. ONE list: a
  # reader names the event, not the class that writes it. Until 2026-12-12 each
  # writer held its own key, and Conversations::Timeline put the groups together
  # from two actors, a service and a concern of the models.
  # A new key gets its sentence in both languages
  # (views.organisations.conversations.show.system_entries) and its place in the
  # groups; guard: "the keys of the system entries" in the model's spec.
  module SystemEvents
    # "+ Person": somebody added somebody (Actors::AddConversationParticipant).
    PARTICIPANT_ADDED = 'participant_added'
    # "+ Person": somebody removed somebody (Actors::RemoveConversationParticipant).
    PARTICIPANT_REMOVED = 'participant_removed'
    # Somebody accepted an invitation sent for the conversation
    # (Conversations::JoinByInvitation).
    INVITATION_ACCEPTED = 'invitation_accepted'
    # A membership ended, and the participation with it
    # (ConversationParticipationRelease).
    MEMBERSHIP_ENDED = 'membership_ended'
    # A proposed successor joined, agreed to by the person left alone
    # (Actors::DecideConversationSuccessor).
    SUCCESSOR_JOINED = 'successor_joined'

    ALL = [PARTICIPANT_ADDED, PARTICIPANT_REMOVED, INVITATION_ACCEPTED, MEMBERSHIP_ENDED, SUCCESSOR_JOINED].freeze

    # The entries of "+ Person", whose sentence names who did it and whom.
    PEOPLE = [PARTICIPANT_ADDED, PARTICIPANT_REMOVED].freeze
    # The entries after which the people of a conversation are not the ones a
    # page drew: an answer that brings one draws the people again. The end of a
    # membership is one of them; its sentence names one person, so it is no
    # entry of "+ Person". So is a successor who joined, whose sentence names
    # three.
    AUDIENCE = [INVITATION_ACCEPTED, MEMBERSHIP_ENDED, *PEOPLE, SUCCESSOR_JOINED].freeze
    # The entries of somebody leaving: removed by a participant, or the end of
    # their membership. The newest of AUDIENCE being one of them may name who
    # left in the notice of somebody left alone (_alone) and in its mail
    # (Conversation#departure_that_left_alone).
    LEAVING = [PARTICIPANT_REMOVED, MEMBERSHIP_ENDED].freeze
  end

  # Declared BEFORE acts_as_tenant, and held to the row's organisation by
  # same_organisation_references (see Conversation).
  TENANT_REFERENCES = %i[conversation invitation].freeze

  belongs_to :conversation
  belongs_to :invitation, optional: true

  acts_as_tenant(:organisation)

  has_rich_text :content
  include RichTextEmbedGuard
  include RichTextBody

  # The files of a message, in their order (ConversationPostFile). Written with
  # the message and read through it: whoever reads the message reads its files.
  has_many :conversation_post_files, -> { order(:position) }, inverse_of: :conversation_post, dependent: :destroy

  # A text of blanks alone is no text: the record a writer built for it is
  # dropped before the rules ask, so it is never stored.
  before_validation :drop_blank_text, if: :message?
  # A system entry and a message of files alone have no text. The mirror would
  # ask for `content` and so build an empty rich text record for them.
  skip_callback :save, :before, :extract_plain_text_content, if: :without_text?
  before_save :clear_mirror, if: :without_text?
  # The number of file rows written with the message.
  before_create :count_files
  # Last before the INSERT: the counter moves only for a post that is valid.
  before_create :take_position

  # A post keeps its place.
  attr_readonly :position

  belongs_to :user
  belongs_to :subject_user, class_name: 'User', optional: true
  belongs_to :second_user, class_name: 'User', optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :origin, inclusion: { in: ORIGINS }
  validate :message_has_text_or_file
  validate :system_entry_has_no_file
  validates :system_event, presence: true, format: { with: SYSTEM_EVENT_FORMAT, allow_blank: true }, if: :system?
  validate :message_has_no_system_event
  validate :system_entry_has_no_text
  validate :same_organisation_references

  scope :visible_to, ->(user) { joins(:conversation).merge(Conversation.visible_to(user)) }

  # The newest MESSAGE of each of the conversations `conversation_ids`, one row per
  # conversation: conversation_id, user_id, position, its two counters of files and
  # last_line, its text cut by the
  # database to one character more than LAST_LINE_LENGTH (the plain mirror, never the rich
  # body), so the reader can tell a cut line from a line of exactly that length. A system
  # entry is no line. Only behind the rule, for a list that names a conversation's last
  # message (Conversations::LastMessages): ConversationPost.visible_to(user).newest_messages(ids).
  #
  # The posts it reads are one row of the index of the positions per conversation (newest
  # first, LIMIT 1, a LATERAL join from the conversations), however long the history: the
  # list asks this on every draw, and the DISTINCT ON it replaces read and sorted every
  # message of every listed conversation. Those rows stand in for the table
  # (FROM (...) conversation_posts), so the relation it is called on (the rule, the tenant)
  # applies to them and nothing else is read from the posts.
  #
  # The inner read is Arel and names no tenant, on purpose: the conversations it starts
  # from are read under the tenant (Conversation.where, default scope), and every row it
  # hands out passes the tenant and the rule of the relation outside. With the tenant
  # inside as well, the planner took the organisation for a rare value among the posts of
  # a conversation and read and sorted all of them instead of one row of the index.
  LAST_LINE_LENGTH = 120
  NEWEST_MESSAGE_COLUMNS = %i[id organisation_id conversation_id user_id position created_at files_count withdrawn_files_count].freeze
  scope :newest_messages, lambda { |conversation_ids|
    posts = arel_table
    newest = Arel::Table.new(:newest)
    last_line = Arel::Nodes::NamedFunction.new('LEFT', [posts[:plain_text_version], Arel::Nodes.build_quoted(LAST_LINE_LENGTH + 1)])
    latest = posts.project(*NEWEST_MESSAGE_COLUMNS.map { |column| posts[column] }, last_line.as('last_line'))
                  .where(posts[:conversation_id].eq(Conversation.arel_table[:id]).and(posts[:kind].eq('message')))
                  .order(posts[:position].desc).take(1)
    lateral = Arel::Nodes::InnerJoin.new(latest.lateral(newest.name), Arel::Nodes::On.new(Arel::Nodes::True.new))
    rows = Conversation.where(id: conversation_ids).joins(lateral)
                       .select(*NEWEST_MESSAGE_COLUMNS.map { |column| newest[column] }, newest[:last_line])
    from(rows, table_name).select(*(NEWEST_MESSAGE_COLUMNS - [:organisation_id] + [:last_line]).map { |column| posts[column] })
  }

  # The posts with their files, each file with its attachment and its blob, in a
  # fixed number of queries however many posts there are.
  # ⚠️ Only behind the rule (ConversationPost.visible_to(user).with_files): a
  # reader outside the models may not preload conversation_post_files itself,
  # as it may not preload the posts or the participants of a conversation.
  scope :with_files, -> { includes(conversation_post_files: { file_attachment: :blob }) }

  # The order of a conversation's posts, oldest first, and its two cuts.
  scope :in_order, -> { order(position: :asc) }
  scope :after_position, ->(position) { where(arel_table[:position].gt(position)) }
  scope :before_position, ->(position) { where(arel_table[:position].lt(position)) }

  # The files a reader is told about, in their order: the rows with their file,
  # out of what with_files loaded. A message without files reads nothing. One
  # with files whose rows were not loaded raises: a list that read them one
  # message at a time would cost a query per message, and no reader outside the
  # models may load them itself (spec/architecture/conversation_visibility_guard_spec.rb).
  # Read by the mail about new messages and by the posts of the token API.
  def shown_files
    return [] if files_count.zero?
    raise ArgumentError, 'files of a post read without with_files' unless association(:conversation_post_files).loaded?

    conversation_post_files.select { |file| file.file.attached? }
  end

  def message?
    kind == 'message'
  end

  def system?
    kind == 'system'
  end

  # The stored translation into `language` (a code of Translations::Languages),
  # nil while nobody asked for one.
  def translation_into(language)
    (translations || {})[language.to_s].presence
  end

  # Serialize provider calls for a single post and language across Rails workers.
  # A session lock leaves the provider call outside a database transaction.
  def with_translation_lock(language)
    key = ["conversation_post_translation:#{id}:#{language}"]
    self.class.with_connection do |connection|
      connection.exec_query('SELECT 1 FROM pg_advisory_lock(hashtextextended($1, 0))', 'Lock translation', key)
      begin
        yield
      ensure
        connection.exec_query('SELECT pg_advisory_unlock(hashtextextended($1, 0))', 'Unlock translation', key)
      end
    end
  end

  # Merge only a missing language. The named JSON bind is redacted by Rails
  # even at debug log level. Other languages and updated_at keep their values.
  def keep_translation!(language:, text:)
    patch = ActiveRecord::Relation::QueryAttribute.new('translations', { language.to_s => text },
                                                       self.class.type_for_attribute('translations'))
    sql = <<~SQL
      UPDATE conversation_posts SET translations = COALESCE(translations, '{}'::jsonb) || $1::jsonb
      WHERE id = $2 AND organisation_id = $3 AND (translations ->> $4) IS NULL
    SQL
    self.class.connection.exec_update(sql, 'Keep translation', [patch, id, organisation_id, language.to_s])
    self.translations = self.class.select(:translations).find(id).translations
    clear_attribute_change(:translations)
    translation_into(language)
  end

  private

  def take_position
    self.position = Conversation.take_post_position!(conversation_id)
  end

  # Asks the association, not `content`: the reader would build the record.
  def text?
    rich_text_content.present?
  end

  # A message with neither is refused by the rules below; saved past them it is
  # mirrored as every carrier of a text is.
  def without_text?
    system? || (conversation_post_files.any? && !text?)
  end

  def drop_blank_text
    text = rich_text_content
    association(:rich_text_content).reset if text&.new_record? && text.blank?
  end

  def clear_mirror
    self.plain_text_version = nil
    self.plain_text_word_count = nil
  end

  def count_files
    self.files_count = conversation_post_files.size
  end

  # A message has a text or at least one file. The text is asked first: a
  # message with a text never reads its files for this.
  def message_has_text_or_file
    errors.add(:content, :blank) if message? && !text? && conversation_post_files.empty?
  end

  def system_entry_has_no_file
    errors.add(:conversation_post_files, :not_for_a_system_entry) if system? && conversation_post_files.any?
  end

  def message_has_no_system_event
    errors.add(:system_event, :not_for_a_message) if message? && !system_event.nil?
  end

  # Asks the association, not `content`: the reader would build the record.
  def system_entry_has_no_text
    errors.add(:content, :not_for_a_system_entry) if system? && rich_text_content&.body.present?
  end

  # The same check as in Conversation and the glossary, a copy on purpose.
  # Read without the tenant's scope: a conversation or an invitation of
  # another organisation must fail, not read as "no row".
  def same_organisation_references
    TENANT_REFERENCES.each do |name|
      reflection = self.class.reflect_on_association(name)
      reference = association(name)
      target = reference.target
      owner = if target&.new_record? && !reference.stale_target?
                target.organisation_id
              else
                id = public_send(reflection.foreign_key)
                next if id.blank? || !will_save_change_to_attribute?(reflection.foreign_key)

                ActsAsTenant.without_tenant { reflection.klass.unscoped.where(id: id).pick(:organisation_id) }
              end
      errors.add(name, :invalid) unless owner && owner == organisation_id
    end
  end
end
