# frozen_string_literal: true

module Api
  module V1
    # The same files[] on a first message, a reply and a ticket comment. Only
    # bytes in this request, never a signed blob id or an object supplied by JSON.
    module PostUploads
      private

      # No files (absent, null, empty) is a write without files, as before 1.30.
      def post_uploads
        files = params[:files]
        return [] if files.blank?
        return files if uploads?(files)

        raise ActionController::ParameterMissing, :files
      end

      def uploads?(files)
        files.is_a?(Array) && files.all?(ActionDispatch::Http::UploadedFile)
      end

      # The temporary path changes on every retry. Keep order, name, declared
      # type and bytes. A separate top-level key keeps this distinct from any
      # possible JSON parameters and leaves earlier text fingerprints intact.
      def idempotency_fingerprint_args
        args = super
        # Invalid input is refused inside the action, behind its access check.
        files = params[:files]
        return args unless action_name == 'create' && uploads?(files) && files.any?

        args['params'] = args['params'].except('files')
        args['uploads'] = files.map do |file|
          [file.original_filename, file.content_type, file.size, Digest::SHA256.file(file.path).hexdigest]
        end
        args
      end
    end
  end
end
