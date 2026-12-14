# frozen_string_literal: true

require_relative 'body_limit'
require_relative 'upload_limits'

module Lalabase
  # Refuses, at the regular upload doors, a body larger than
  # UploadLimits::MAX_REQUEST_BYTES before anything parses it. Why this is a
  # middleware and where it sits: Lalabase::BodyLimit. The numbers:
  # Lalabase::UploadLimits.
  #
  # What it saves: Rack writes every file part of a multipart body to a temporary
  # file of its own, and Active Storage copies each file onto the disk of the
  # database. Puma has read the body once before this runs (into one temporary
  # file, removed after the request), so the hard limit for that first copy stays
  # with the web server (client_max_body_size).
  #
  # Only the doors in DOORS, found in the routes when they are loaded (a renamed
  # action raises instead of slipping out of the limit). Every method counts: a
  # form that updates posts POST with `_method=patch`, which Rack::MethodOverride,
  # behind this, turns into the PATCH the route names.
  #
  # A body without a length (Transfer-Encoding: chunked, no Content-Length) is
  # refused on these doors: its size is not known before it is read. Browsers send
  # a length with every form; under Puma this never happens, because Puma reads a
  # chunked body itself and hands it on with its length.
  #
  # The answer names the limits in German and in English: this runs before the
  # session, so the language of the person is not known yet. A Turbo form gets a
  # flash as a Turbo Stream (the form and its text stay), the API gets JSON, the rest the
  # static page public/413.html (Lalabase::ErrorPages).
  class UploadBodyLimit < BodyLimit
    # controller => actions that take files in their body.
    DOORS = {
      'organisations/tickets' => %w[create update],
      'organisations/posts' => %w[create update],
      'organisations/documents' => %w[create update create_version],
      # A message of a conversation: the reply, and the first message of a new one.
      'organisations/conversation_posts' => %w[create],
      'organisations/conversations' => %w[create],
      'api/v1/conversations' => %w[create],
      'api/v1/conversation_posts' => %w[create],
      'api/v1/posts' => %w[create]
    }.freeze

    TURBO_STREAM = 'text/vnd.turbo-stream.html'

    class << self
      # One pattern for the paths of every door, built from the routes the first
      # time it is asked for (asking loads them where they load lazily) and again
      # after they are reloaded (config/initializers/upload_body_limit.rb).
      def door_pattern
        @door_pattern ||= build_door_pattern(Rails.application.routes.routes)
      end

      def forget_doors!
        @door_pattern = nil
      end

      def build_door_pattern(routes)
        found = routes.select { |route| DOORS[route.defaults[:controller]]&.include?(route.defaults[:action]) }
        missing = DOORS.flat_map { |controller, actions| actions.map { |action| "#{controller}##{action}" } } -
                  found.map { |route| "#{route.defaults[:controller]}##{route.defaults[:action]}" }
        raise ArgumentError, "#{name}: no route for #{missing.join(', ')}" if missing.any?

        Regexp.union(found.map { |route| route.path.to_regexp }.uniq)
      end
    end

    def initialize(app)
      super(app, path_prefix: nil, limit: UploadLimits::MAX_REQUEST_BYTES)
    end

    def call(env)
      reason = refusal_reason(env)
      return @app.call(env) unless reason && upload_door?(env)

      announce(env, reason)
      return api_error(reason) if normalized_path(env).start_with?('/api/v1/')

      reason == :length_unknown ? length_required : too_large(env)
    end

    private

    # Read from the headers alone, so the pattern is matched only for a body that
    # would be refused.
    def refusal_reason(env)
      if env['CONTENT_LENGTH'].to_s.empty?
        :length_unknown if env.key?('HTTP_TRANSFER_ENCODING')
      elsif env['CONTENT_LENGTH'].to_i > @limit
        :body_too_large
      end
    end

    def upload_door?(env)
      self.class.door_pattern.match?(normalized_path(env))
    end

    def announce(env, reason)
      UploadLimits.announce_refusal(
        layer: :body, reason: reason, limit: @limit,
        declared: env['CONTENT_LENGTH'].presence || 'none',
        method: env['REQUEST_METHOD'], path: normalized_path(env)
      )
    end

    def api_error(reason)
      body = Api::V1::ErrorBody.build(error: reason, code: 'invalid_input').to_json
      [reason == :length_unknown ? 411 : 413, { 'content-type' => 'application/json', 'content-length' => body.bytesize.to_s }, [body]]
    end

    def length_required
      body = "Length Required\n"
      [411, { 'content-type' => 'text/plain', 'content-length' => body.bytesize.to_s }, [body]]
    end

    def too_large(env)
      content_type, body = turbo_stream?(env) ? turbo_flash : page
      [413, { 'content-type' => content_type, 'content-length' => body.bytesize.to_s }, [body]]
    end

    def turbo_stream?(env)
      env['HTTP_ACCEPT'].to_s.include?(TURBO_STREAM)
    end

    # The flash every form of these doors shows its refusals in, staying until it
    # is closed: the person has to read which limit to keep.
    def turbo_flash
      message = ErrorPages::LOCALES.map do |locale|
        I18n.t('services.file_uploads.refusals.body_too_large', locale: locale, **UploadLimits.request_numbers)
      end.join(' / ')
      flash = ApplicationController.render(NeoFlashComponent.new(type: :alert, message: message, auto_hide: false), layout: false)
      stream = ApplicationController.helpers.turbo_stream_action_tag(:prepend, target: 'flash', template: flash)
      ["#{TURBO_STREAM}; charset=utf-8", stream]
    end

    def page
      path = ErrorPages.path('413')
      return ['text/plain', "Request Entity Too Large\n"] unless path.exist?

      ['text/html; charset=utf-8', path.read]
    end
  end
end
