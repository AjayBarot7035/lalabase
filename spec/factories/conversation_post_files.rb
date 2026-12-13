# frozen_string_literal: true

FactoryBot.define do
  factory :conversation_post_file do
    conversation_post
    organisation { conversation_post.organisation }
    sequence(:position) { |n| n }

    transient do
      bytes { 'Zeile eins' }
      filename { 'notiz.txt' }
      content_type { 'text/plain' }
    end

    after(:build) do |row, evaluator|
      next if row.file.attached?

      row.file.attach(io: StringIO.new(evaluator.bytes), filename: evaluator.filename, content_type: evaluator.content_type)
    end
  end
end
