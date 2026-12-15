# frozen_string_literal: true

# A page below a tab names itself in the breadcrumb. The tab remains
# marked as its parent, leaving aria-current="page" to the breadcrumb.
class NeoAreaTabsComponent < ViewComponent::Base
  def initialize(tabs:, active:, aria_label:, below_tab: false)
    super()
    @tabs = tabs
    @active = active
    @aria_label = aria_label
    @active_tab_current = below_tab ? 'true' : 'page'
  end

  def render?
    @tabs.many?
  end
end
