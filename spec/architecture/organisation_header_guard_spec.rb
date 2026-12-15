# frozen_string_literal: true

require 'rails_helper'

# Project pages have a separate layout. The projects index and new form,
# however, belong to the organisation that contains the projects.
RSpec.describe 'Organisation page headers', :ci_guard do
  let(:root) { Rails.root.join('app/views/organisations') }
  let(:project_sections) do
    %w[dashboard_configurations documentation documentation_sets documents knowledge meetings project_permissions
       project_repositories ticket_attribute_definitions tickets]
  end

  let(:views) do
    files = root.glob('**/*.html.erb') + root.parent.glob('all_*/index.html.erb')
    files.to_h do |file|
      path = file.relative_path_from(root).to_s.delete_suffix('.html.erb')
      # A space, not nothing: removing a comment could join its neighbours into a new one.
      [path, file.read.gsub(/<%#.*?%>|<!--.*?-->/m, ' ')]
    end
  end

  def project_view?(path)
    project_sections.include?(path.split('/').first) ||
      path.start_with?('projects/activities/') || %w[projects/show projects/edit projects/details].include?(path)
  end

  # Follow the same header partials as Rails, including the times area's
  # title_box -> times_subnav -> subnav. A partial's name alone proves nothing.
  def uses_header?(path, seen = [])
    return false if seen.include?(path)

    source = views.fetch(path, '')
    return true if source.match?(/\brender[\s(]+NeoOrganisationHeaderComponent\.new\b/)

    partials = source.scan(%r{\brender[\s(]+(?:partial:\s*)?['"]((?:organisations/[\w/]+/)?(?:\w*subnav|title_box|list_head))['"]})
    partials.flatten.any? do |partial|
      target = partial.delete_prefix('organisations/')
      folder = target.include?('/') ? File.dirname(target) : File.dirname(path)
      uses_header?("#{folder}/_#{File.basename(target)}", seen + [path])
    end
  end

  it 'requires a common header on every global and organisation index, including new ones' do
    expect(uses_header?('select')).to be(true)
    # Mentions supplies prompt items and personal tasks is a drawer frame.
    pages = views.keys.grep(%r{/index\z}).reject { |path| project_view?(path) || %w[mentions/index personal_tasks/index].include?(path) }
    missing = pages.reject { |path| uses_header?(path) }

    expect(missing).to be_empty, "Render NeoOrganisationHeaderComponent or a shared subnav in #{missing.join(', ')}"
  end

  it 'keeps title boxes, tab containers and filter bars inside the header' do
    offenders = views.filter_map do |path, source|
      next if project_view?(path) || path.start_with?('mobile_navigation/')

      path if source.match?(/\bNeo(?:TitleBox|AreaTabs|FilterBar)Component\.new\b/) ||
              source.match?(/(?<![\w-])(?:people-head|people-tools|list-tab-bar|page-tabs)(?![\w-])/)
    end

    expect(offenders).to be_empty, "Use the navigation slots of NeoOrganisationHeaderComponent in #{offenders.join(', ')}"
  end

  it 'keeps the project filter bar in the header slot, above notices and descriptions' do
    heads = views.select { |path, source| path.end_with?('/_list_head') && source.include?('NeoProjectLayoutHeaderComponent.new') }
    expect(heads.keys).to include('meetings/_list_head', 'tickets/_list_head', 'knowledge/_list_head')
    heads.each do |path, source|
      expect(source).to include('.with_filter_bar'), path
      expect(source).not_to include('NeoFilterBarComponent.new'), path
    end
  end

  it 'keeps hand-written h1s out of organisation page headers' do
    # Sign-in/selection screens and headings inside a billing or time frame.
    other_headings = %w[accept_invitations/show accept_invitations/success time_session_groups/_header
                        time_session_groups/edit time_sessions/_time_session_content_for_frame]
    offenders = views.filter_map do |path, source|
      next if project_view?(path) || other_headings.include?(path)

      path if source.match?(/<h1\b|\btag\.h1\b|\bcontent_tag[\s(]+:h1\b/i)
    end

    expect(offenders).to be_empty, "Use NeoOrganisationHeaderComponent for the page title in #{offenders.join(', ')}"
  end
end
