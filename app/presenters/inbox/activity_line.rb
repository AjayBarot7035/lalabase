# frozen_string_literal: true

# Derives the display building blocks of an activity line from a notification:
# event icon, event label, actor name, relative time.
#
# The single source of this derivation — shared between the inbox master line
# (NeoInboxMasterItemComponent), the "What was new" block in the pane
# (_pane_new_activity) and the event card (_pane_event_card). No clone of the
# logic in two places.
#
# A notification about a PROJECT reports one of its events (a new note, a new
# member), and what the event is about stands in the payload the fanout wrote
# (payload['action'], payload['parameters']). Everything here reads the
# notification alone: the list has no tenant above the organisations, and a
# row must not load its activity.
module Inbox
  class ActivityLine
    include Notifications::Constants
    include ActionView::Helpers::DateHelper

    # The parameters that carry the TITLE of the event's object (ProjectTrackable): a
    # note, a document, a meeting, a ticket created in or moved into or out of the project.
    # A row that stands for one such event shows it instead of the project's name.
    OBJECT_TITLE_KEYS = %w[note_title document_title meeting_title ticket_title].freeze
    # Every parameter that names what an event on a project is about, titles first.
    OBJECT_NAME_KEYS = (OBJECT_TITLE_KEYS + %w[user_name chat_title folder_name view_name]).freeze
    # A project's events about one of its tickets (ProjectTrackable). Their event
    # types are coarse buckets (ticket_created falls back to ticket_assigned), so
    # the list words them by action, with the words of a ticket's own row.
    PROJECT_TICKET_ACTIONS = { 'ticket_created' => 'created', 'ticket_moved_in' => 'moved',
                               'ticket_moved_out' => 'moved' }.freeze

    def initialize(notification)
      @notification = notification
    end

    def icon
      EVENT_TYPE_ICONS.fetch(@notification.event_type, DEFAULT_ICON)
    end

    # The words of the event. A request to hand over is worded as one
    # (Conversations::HandoverRequest).
    def label
      return I18n.t('views.organisations.notifications.handover_request') if Conversations::HandoverRequest.row?(@notification)

      I18n.t("views.organisations.notifications.event_short.#{@notification.event_type}",
             default: @notification.event_type.to_s.humanize)
    end

    # The event in words. A project's event is worded by its action where the
    # event card has a text for it: the event type of such a row is a coarse
    # bucket ("document added" for a note, "announcement" for a new member).
    def event_words
      return label unless worded_project_event?

      I18n.t("views.organisations.notifications.pane.event_card.#{@notification.payload['action']}.what")
    end

    # Who did what: a notification without an actor (a system message) names
    # the event alone.
    def who_did_what
      @notification.actor ? "#{actor_name} #{event_words}" : event_words
    end

    # Only the list uses these short words. The pane, REST and MCP keep their
    # sentences. A status belongs to one change, never to an entire bundle.
    def short_label(single:)
      return event_words if Conversations::HandoverRequest.row?(@notification)

      if worded_project_event?
        return I18n.t('views.organisations.notifications.event_short_row.document_added') if @notification.payload['action'] == 'document_created'

        return event_words
      end
      return I18n.t("views.organisations.notifications.event_short_row.#{project_ticket_key}") if project_ticket_key

      if (status = single_status(single))
        return I18n.t('views.organisations.notifications.event_short_row.status', status: status)
      end

      I18n.t("views.organisations.notifications.event_short_row.#{row_key}", default: event_words)
    end

    # Keep the actor and a complete sentence in the accessible name, including
    # the distinction between an assignment to the reader and one they watched.
    def row_sentence(single:)
      return I18n.t("notifications.line.#{project_ticket_key}", actor: actor_name) if project_ticket_key

      if assignment_action
        audience = for_recipient? ? 'you' : 'unnamed'
        return I18n.t("notifications.line.#{assignment_action}.#{audience}", actor: actor_name)
      end

      return Notifications::RowLine.new(@notification, viewer: nil).text if ticket_edit? || Notifications::RowLine::EVENT_WORDS.include?(row_key)
      if (status = single_status(single))
        return "#{who_did_what}: #{status}"
      end

      who_did_what
    end

    # The title of the object a project's event is about, or nil.
    def object_title
      project_parameters&.values_at(*OBJECT_TITLE_KEYS)&.find(&:present?)
    end

    # The name of what a project's event is about (a title, a member, a ticket), or nil.
    def object_name
      project_parameters&.values_at(*OBJECT_NAME_KEYS)&.find(&:present?)
    end

    def actor_name
      actor = @notification.actor
      return I18n.t('views.organisations.notifications.item.system_actor', default: 'System') unless actor

      # The one name rule (User#display_name): a member without a name is named
      # by the email they show to others, never by a hidden login address.
      actor.display_name
    end

    # How long ago the row's latest event happened (Notification#happened_at): a
    # row created days ago with an event a moment ago says so, and a row the
    # fanout wrote late names its event's time, though it stands on top.
    def time_ago
      return '' unless @notification.happened_at

      # Shared, localized relative-time key (de: "vor X", en: "X ago").
      I18n.t('views.common.relative_time_ago',
             time: time_ago_in_words(@notification.happened_at))
    end

    private

    def worded_project_event?
      project_parameters && Inbox::LaneKind::WORDED_CARDS.include?(@notification.payload['action'])
    end

    def project_ticket_key
      PROJECT_TICKET_ACTIONS[@notification.payload['action']] if project_parameters
    end

    # Only a ticket's own row is an assignment: a project's ticket_created shares
    # the event type through the legacy fallback.
    def assignment_action
      return unless Notifications::RowLine.ticket_row?(@notification)

      case @notification.event_type
      when EVENT_TYPE_TICKET_ASSIGNED then 'assigned'
      when EVENT_TYPE_TICKET_UNASSIGNED then 'unassigned'
      end
    end

    def for_recipient?
      @notification.payload['assignment_for_recipient'] == true
    end

    # Older event types cover several actions. The action names the actual edit.
    def ticket_edit?
      return false unless Notifications::RowLine.ticket_row?(@notification)

      action = @notification.payload['action']
      case @notification.event_type
      when EVENT_TYPE_TICKET_STATUS_CHANGED then action == 'updated'
      when EVENT_TYPE_TICKET_BLOCKER then action == 'priority_changed'
      when EVENT_TYPE_SYSTEM_MESSAGE
        @notification.actor && (Notifications::RowLine::QUIET_ACTIONS.include?(action) || %w[created moved].include?(action))
      end
    end

    # The key of the short words. It does not depend on the locale, so it is kept.
    def row_key
      return @row_key if defined?(@row_key)

      @row_key = if ticket_edit?
                   action = @notification.payload['action']
                   %w[custom_attributes_changed subscriber_added subscriber_removed].include?(action) ? 'updated' : action
                 elsif assignment_action && !for_recipient?
                   "#{assignment_action}_other"
                 else
                   @notification.event_type
                 end
    end

    # The status of a single change, or nil. Read per call: it follows I18n.locale.
    def single_status(single)
      status_label if single && row_key == EVENT_TYPE_TICKET_STATUS_CHANGED
    end

    def status_label
      params = @notification.payload['parameters']
      return unless params.is_a?(Hash)

      label = params['to_status_label']
      label = label[I18n.locale.to_s].presence || label[I18n.default_locale.to_s] if label.is_a?(Hash)
      label.presence if label.is_a?(String)
    end

    # The parameters of the event, for a notification about a project only.
    def project_parameters
      return unless @notification.notifiable_type == Notification::PROJECT_EVENT_TYPE

      parameters = @notification.payload['parameters']
      parameters if parameters.is_a?(Hash)
    end
  end
end
