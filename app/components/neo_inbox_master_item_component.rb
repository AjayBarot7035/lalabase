# frozen_string_literal: true

# Compact list-row representation of a Notification, used in the Inbox
# master list (see doc/inbox_feature_spec.md chapter 4.1).
#
# DELIBERATELY NOT a clone of NeoNotificationCardComponent — the card component
# renders a full-width card look (briefing lane, dropdown). The
# inbox master needs a compact list look (~60px height). The
# data source is shared (Notification model + Notifications::Constants),
# only the display markup differs.
class NeoInboxMasterItemComponent < ViewComponent::Base
  include Notifications::Constants

  def initialize(notification:, selected: false, group_count: 1, group_unread: nil, query_context: nil,
                 organisation_name: nil, time_zone: Time.zone)
    @notification = notification
    @time_zone = time_zone
    # Given on the inbox above the organisations (AllInboxesController), where a
    # row names its organisation and leaves for that organisation's inbox. Its
    # "···" menu and its bulk checkbox act in place there, on addresses of that
    # page (InboxHelper#inbox_row_action_path, #inbox_bulk_action_path).
    @organisation_name = organisation_name
    @selected = selected
    # Bundle counts (grouped view): how many notifications belong to the
    # same ticket, of which unread. group_unread: nil → single mode
    # (chronological), unread state then comes from the individual notification.
    @group_count = group_count
    @group_unread = group_unread
    # Optional: explicit query params for link_url. Needed on turbo_stream
    # re-renders, because request.query_parameters there mirrors the action
    # URL (e.g. ?items=20 instead of the master filter).
    @query_context = query_context
  end

  def render?
    @notification.present?
  end

  private

  attr_reader :notification, :selected, :group_count

  def activity_line
    @activity_line ||= Inbox::ActivityLine.new(notification)
  end

  # "3 neu": how many notifications of a bundled row are unread, shown from
  # two on (one unread is the dot and the bold title already). Chronological
  # rows (group_unread nil) are single notifications and never show it.
  def new_count
    count = @group_unread.to_i
    count > 1 ? count : 0
  end

  # The title of "n neu": the updates the list bundles into the row.
  def new_count_title
    t('views.organisations.notifications.item.bundle_badge_title', count: group_count)
  end

  # In place of the avatar when there is no actor.
  def kind_icon
    Inbox::RowKind.icon(notification, single: single_event?)
  end

  def row_title
    notifiable_title.presence || short_label
  end

  def short_label
    @short_label ||= activity_line.short_label(single: single_event?)
  end

  # Don't repeat a project (or a handover request's organisation) that
  # already serves as the subject of the row.
  def places
    @places ||= begin
      project = project_name unless subject_named?(Notification::PROJECT_EVENT_TYPE, project_name)
      organisation = @organisation_name unless subject_named?('Organisation', @organisation_name)
      [project, organisation].compact_blank
    end
  end

  def subject_named?(type, name)
    notification.notifiable_type == type && notifiable_title == name
  end

  def meta_line
    action = tag.span(short_label, class: 'inbox-row__action') if notifiable_title.present?
    safe_join([action, *places].compact, ' · ')
  end

  def badge_label
    return t('views.organisations.notifications.item.archived_badge') if archived?

    t('views.organisations.notifications.item.new_count', count: new_count) if new_count.positive?
  end

  def link_label
    [notifiable_title, activity_line.row_sentence(single: single_event?), *places, time_ago, badge_label].compact_blank.join(', ')
  end

  def above_organisations?
    @organisation_name.present?
  end

  # What the bulk checkbox says about the row's organisation, above the
  # organisations only: the bulk bar counts the organisations of a selection by
  # id and names them.
  def organisation_data
    return {} unless above_organisations?

    { organisation_id: notification.organisation_id, organisation_name: @organisation_name }
  end

  # In bundled mode the row counts as unread as soon as ANY
  # of its notifications is unread (group_unread). In single mode
  # (group_unread nil) the state of the individual notification counts.
  def unread?
    return false if archived?

    if @group_unread.nil?
      !notification.state_read?
    else
      @group_unread.to_i.positive?
    end
  end

  def archived?
    notification.respond_to?(:state_archived?) && notification.state_archived?
  end

  def time_ago
    @time_ago ||= activity_line.time_ago
  end

  # In a narrow list, use the reader's clock for today and the date otherwise.
  # Use the event time even when the notification arrived a day later.
  def local_time
    @local_time ||= notification.happened_at&.in_time_zone(@time_zone)
  end

  def compact_time
    today = Time.current.in_time_zone(@time_zone).to_date
    return local_time.strftime('%H:%M') if local_time.to_date == today

    l(local_time.to_date, format: local_time.year == today.year ? :short : :default)
  end

  # What the row is titled with: the subject's own name (the ticket's title, the
  # project's name). A row that stands for ONE event on a project whose object
  # has a title (a new note, a new document, a meeting, a ticket created in the
  # project or moved in or out) shows that title, from the payload; a bundle of
  # events keeps the project's name, it is about several things.
  def notifiable_title
    return @notifiable_title if defined?(@notifiable_title)

    @notifiable_title = (activity_line.object_title.presence if single_event?) || subject_title
  end

  def subject_title
    # A conversation's title is for the people in it: the row is titled by its
    # event instead.
    return if notification.notifiable_type == 'Conversation'

    notifiable = notification.notifiable
    return nil unless notifiable

    notifiable.try(:title).presence ||
      notifiable.try(:name).presence ||
      notifiable.try(:subject).presence
  end

  # One notification that reports one event: no bundle in the list, no group of
  # events merged into the notification (Notifications::GroupKeyBuilder).
  def single_event?
    group_count.to_i <= 1 && notification.group_count.to_i <= 1
  end

  # The row's own project (Notification#label_project), none for a conversation.
  def project_name
    notification.label_project&.name
  end

  # What the lane shows for this row (Inbox::LaneKind), or nil: asked once, and
  # nothing is loaded for it. A row with a kind opens the inbox pane (same URL,
  # just with ?notification=:id, click loads the pane via Turbo frame).
  # Otherwise → deep link as before (full view).
  def lane_kind
    return @lane_kind if defined?(@lane_kind)

    @lane_kind = Inbox::LaneKind.for(notification)
  end

  def link_url
    if lane_kind
      # One builder for every address of the list (InboxHelper): only the
      # dimensions of the list travel, never a stray key of the address.
      helpers.inbox_notification_url(notification, query: @query_context.presence)
    else
      helpers.notification_deeplink_path(notification, source: 'inbox')
    end
  end

  # On mobile (no pane visible) the Stimulus controller navigates
  # to the full view instead — for that it needs the direct ticket URL.
  def fullview_url
    helpers.notification_deeplink_path(notification, source: 'inbox')
  end

  # On desktop (lg+): load the pane. On mobile (< lg): full view (the pane
  # is not visible). Tailwind cannot toggle this directly, so on desktop we
  # provide data-turbo-frame, and Stimulus overrides it on mobile in a
  # follow-up commit if needed. V1: a frame click falls back to
  # _top when the frame does not exist (mobile).
  #
  # turbo-action="advance" provides URL sync: after the frame loads the
  # browser URL is pushed to the link's href → back, reload, share
  # work. See doc/inbox_feature_spec.md chapter 4.8.
  def link_data
    if lane_kind
      # NO turbo_action: 'advance' — that promotes the frame load to a
      # drive visit, which right after loading overwrites the freshly filled pane
      # with the placeholder (visible flicker). URL sync is instead done
      # by the Stimulus controller via history.pushState.
      {
        turbo_frame: 'ticket_pane',
        controller: 'inbox-master-item',
        action: 'click->inbox-master-item#handleClick',
        inbox_master_item_fullview_url_value: fullview_url
      }
    else
      { turbo_frame: '_top' }
    end
  end

  # The name of the row's "···": which notification its actions act on.
  def menu_label
    t('views.organisations.notifications.item.actions_for', title: row_title)
  end

  # The look lives in the inbox block of application.tailwind.css, the row
  # only names its state: unread (bold title), archived (muted), selected
  # (the shared selected-row tint).
  def row_classes
    ['people-row inbox-row',
     ('inbox-row--unread' if unread?),
     ('inbox-row--archived' if archived?),
     ('selected-row' if selected)].compact.join(' ')
  end
end
