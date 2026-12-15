# Repository Guidelines

## Project Structure & Module Organization
- app/: Rails code (models, controllers, views, ViewComponents in `app/components`, policies, services, jobs, javascript Stimulus controllers).
- config/: environment, routes, initializers. db/: migrations and seeds. lib/: utilities.
- spec/: RSpec tests (unit, request, system). public/: static assets.
- bin/: entrypoints (`bin/dev`, `bin/rails`, `bin/rubocop`, `bin/setup`).

## Build, Test, and Development Commands
- `bin/setup`: install gems, prepare database, clear tmp/log.
- `bin/dev`: Tailwind watch and Solid Queue via `Procfile.dev`, which has no `web:` entry. The Rails server is a second process: `bin/rails server`.
- `bin/rails db:setup|db:migrate|db:seed`: database lifecycle (PostgreSQL).
- `bin/rails tailwindcss:build`: build the Tailwind CSS. `npm run copy:fonts`: copy the Bootstrap Icons fonts to `public/fonts` (once after `npm install`).
- `bundle exec rspec [path]`: run specs (add a path to scope). `script/guards`: the curated list CI runs (`--jobs 4` for four processes).
- `bin/rubocop`: lint/format Ruby per `.rubocop.yml`. `bundle exec erblint app/views`: lint ERB. `bundle exec brakeman`: security scan (the `bin/brakeman` shim forces `--ensure-latest` and exits without scanning once a newer version exists).

## Coding Style & Naming Conventions
- Ruby: 2-space indent; follow `.rubocop.yml`. Keep methods small and object-oriented (policies/services/components).
- ViewComponents: place in `app/components`, name `something_component.rb` with matching `.html.erb` template; keep inputs explicit.
- Stimulus: controllers in `app/javascript/controllers`, named `thing_controller.js`; data-attributes in kebab-case.
- Tests/files: snake_case for files; classes/modules in CamelCase; controllers plural, models singular.

## Page headers
- Use `NeoOrganisationHeaderComponent` for organisation pages and global lists (`all_*`). Global lists leave the subtitle empty. The shared `settings_subnav` and `times_subnav` partials already use it. Use `NeoProjectLayoutHeaderComponent` with `with_filter_bar` for project lists.
- Supply the title, optional badge and actions (`with_right_content` for tools, `with_title_action` for the primary action). The organisation name and the mobile title come from the shared title box.
- Use medium ghost `Neo::Buttons::IconButtonComponent` controls for header tools (14 px icon, 32 px target), `common/header_menu_trigger` inside native details, and `common/contextual_help_menu` for help. Keep view choices on `NeoViewSwitchComponent`.
- Choose at most one navigation slot. Use `with_area_tabs` for sections, `with_list_tabs` for list views or `with_filter_bar` for saved views and filters. A single area tab is hidden. Render notices below the complete header.
- Leave spacing to the component. Keep the header and content in the same page block without extra margins, padding or gaps. On desktop the tab labels and divider align with the organisation switcher in the sidebar.
- See `app/views/style_guide/headers.html.erb`. The architecture guard in `spec/architecture/organisation_header_guard_spec.rb` checks the templates and `spec/system/page_title_edge_spec.rb` measures the result in a browser.

## List tables
- Use `<table class="list-table ...">` with `column-head` on each column heading. Keep horizontal alignment and column widths in the view. Leave vertical spacing and rules to the shared CSS, including the last row. The linked people directory shares these styles through `people-columns` and `people-row`.
- After a list header, render the results in the adjacent Turbo Frame. The default gap to a table is 14 px. Headers and short rows are 56 px tall. Let long content and phone cards grow as needed.
- Meetings, tickets and knowledge keep their page size with `shared/ruled_rows`. Pass the missing count and the full column count. The decorative lines use the row divider at 50% opacity.
- For a new list, add its populated route to the geometry check in `spec/system/page_title_edge_spec.rb`. The template check in `spec/architecture/column_head_guard_spec.rb` discovers lists by their navigation slots.

## Testing Guidelines
- Frameworks: RSpec + Capybara + Shoulda Matchers + FactoryBot. Prefer fast unit tests; add request/system specs for flows.
- Conventions: `*_spec.rb` under `spec/` (e.g., `spec/models/user_spec.rb`, `spec/system/login_spec.rb`). Component specs in `spec/components/`.
- Running: `bundle exec rspec` for all; use tags like `:system` when needed. Database cleaning is configured via `database_cleaner`.

## Commit & Pull Request Guidelines
- Commits: Conventional style (e.g., `feat(scope): ...`, `fix: ...`, `chore: ...`, `docs: ...`, `refactor: ...`). One logical change per commit.
- PRs: clear description, link issues, note migrations, include screenshots/GIFs for UI/ViewComponent changes, and add/adjust tests.
- Pre-push checks: the specs of what changed and `script/guards` green; `bin/rubocop` and `bundle exec brakeman` with no new offense or finding; `bundle exec erblint` on the changed templates (the full run has known drift); `bin/rails tailwindcss:build`.

## Security & Configuration Tips
- Env: copy `.env.example` to `.env`; never commit secrets. Use Pundit policies and add policy specs for new permissions.

## Documentation location
- The maintainers' internal plans, work logs and reviews live outside this repository. Do not create `doc/` or `docs/` here, and do not recreate a file a comment refers to under those paths.
- Comments that name `doc/...` or `docs/...` point to that internal archive; it is not part of the public repository.
- User help and self-hosting guides are a separate documentation project; this repository holds no copy. `app/services/docs/` and `spec/fixtures/docs_catalogue/` are application code and test data, not part of that archive.
