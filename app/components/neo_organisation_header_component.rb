# frozen_string_literal: true

# One header for global and organisation pages. The title and its optional navigation
# stay together even inside a layout that adds a gap between its children.
class NeoOrganisationHeaderComponent < ViewComponent::Base
  renders_one :title_action
  renders_one :right_content
  renders_one :area_tabs, NeoAreaTabsComponent
  renders_one :filter_bar, NeoFilterBarComponent
  renders_one :list_tabs, lambda { |search: false, name: nil, data: {}, &block|
    classes = class_names('people-tools list-tab-bar page-tabs', ("#{name}-tools" if name), 'filter-bar' => search)
    tag.div(class: classes, data: data, &block)
  }

  def initialize(title:, subtitle: nil, badge: nil)
    super()
    @title = title
    @subtitle = subtitle
    @badge = badge
  end

  def before_render
    raise ArgumentError, 'Choose only one of area_tabs, list_tabs or filter_bar' if [area_tabs?, list_tabs?, filter_bar?].count(true) > 1

    @navigation = list_tabs || filter_bar
    @navigation = area_tabs if area_tabs? && area_tabs.render?
  end

  private

  def header_classes
    organisation = helpers.current_organisation.present?
    class_names('page-header' => organisation || list_tabs?, 'organisation-header' => organisation,
                'global-header' => list_tabs? && !organisation, 'list-header' => list_tabs?, 'area-header' => area_tabs?)
  end

  def title_margin
    return if list_tabs?
    return 'mb-6' unless @navigation

    # Account pages reuse the area tabs without an organisation sidebar.
    class_names(area_tabs? ? 'mb-3.5' : 'mb-6', 'lg:mb-0' => helpers.current_organisation.present?)
  end
end
