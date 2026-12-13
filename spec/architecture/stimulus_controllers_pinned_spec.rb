# frozen_string_literal: true

require 'rails_helper'

# What: every Stimulus controller file is pinned in the importmap outside development.
# Why: development pins the directory (`pin_all_from`), every other environment names each
#   controller (the AUTO PINS block of config/importmap.rb), and controllers/index.js
#   registers only what the importmap names. A controller without its line works in
#   development and is missing in test, staging and production, without an error: the
#   element it should drive stays as the markup drew it. The link that takes a file of a
#   message back lost its guard against a second DELETE that way before it was published.
# How: the importmap as this (non-development) environment builds it, against the files.
RSpec.describe 'Stimulus controllers outside development' do
  it 'pins every controller file' do
    files = Rails.root.glob('app/javascript/controllers/**/*_controller.js').map do |path|
      "controllers/#{path.relative_path_from(Rails.root.join('app/javascript/controllers')).sub_ext('')}"
    end
    pinned = Rails.application.importmap.packages.keys

    expect(files).not_to be_empty
    expect(files - pinned).to be_empty
  end
end
