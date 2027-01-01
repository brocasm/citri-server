<!-- generated-by: gsd-doc-writer -->
# Development

How to set up a working checkout of `citri-server`, build it, run it by hand,
and land changes. For the configuration surface see
[CONFIGURATION.md](CONFIGURATION.md); for the component layout see
[ARCHITECTURE.md](ARCHITECTURE.md).

The repository is a Ruby gem (`citri-server`) plus a SvelteKit app in
`frontend/`. The frontend is built into `lib/citri/dashboard/build/`, which is
gitignored and packaged into the gem at release time — so no committed build
tree exists and you produce it yourself.

## Local setup

Prerequisites:

- Ruby `>= 3.2` (declared as `required_ruby_version` in `citri-server.gemspec`;
  CI and the documented test command use `ruby:3.3`).
- Node 22 for the frontend (the CI workflow pins `node-version: '22'`); the
  frontend build needs Node `>= 20.19` or newer.
- Docker, if you do not want a Ruby toolchain on the host — no Ruby on the host
  is required to run the Ruby test suite.

Steps:

1. Clone the public repository.

   ```bash
   git clone https://github.com/brocasm/citri-server.git
   cd citri-server
   ```

2. Install the Ruby dependencies. The `Gemfile` is just `gemspec`, so the
   development dependencies come from `citri-server.gemspec` (`minitest`
   5.25.5, `rake`, `rackup`, `webrick`), and the runtime dependencies are
   `rack ~> 3.0`, `rackup` and `webrick`.

   ```bash
   bundle install
   ```

   Without Ruby on the host, skip this and run every Ruby command inside
   `ruby:3.3` (see [Build commands](#build-commands)).

3. Install the frontend dependencies. `frontend/package-lock.json` is
   committed, so use `npm ci`. Where `/root/.npm` or the default npm cache is
   read-only, point `NPM_CONFIG_CACHE` at a writable directory.

   ```bash
   cd frontend
   npm ci
   ```

4. Build the frontend and copy the output into the gem tree. The Ruby contract
   tests (`test/dashboard_build_test.rb`, `test/proxy_test.rb`) and the visual
   harness read `lib/citri/dashboard/build/`, so this step comes before the Ruby
   suite.

   ```bash
   cd frontend && npm run build
   rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
   cp -R build/. ../lib/citri/dashboard/build/
   ```

   `lib/citri/dashboard/build/` must stay untracked; the CI workflow fails the
   build if `git ls-files lib/citri/dashboard/build` returns anything.

5. Confirm the checkout works by running the Ruby and frontend test suites:

   ```bash
   rake test                      # Ruby, from the repository root
   cd frontend && npm test        # Node test runner, frontend only
   ```

### Running it locally

Three entry points, in increasing order of setup cost:

- Mock engine, no GPU: `examples/config_mock.ru` answers `/v1/models`,
  `/v1/chat/completions` and `/metrics` with pure rack + stdlib.

  ```bash
  rackup -o 127.0.0.1 -p 9090 examples/config_mock.ru
  ```

- Visual harness for browser work: `test/support/visual_harness.rb` (test-only,
  never packaged) mounts the real `Citri::Dashboard::Middleware` with a
  synthetic engine on port 18080.

  ```bash
  docker run --rm -p 127.0.0.1:18080:18080 -v "$PWD":/repo -w /repo \
    ruby:3.3 sh -c "gem install --no-document rack rackup webrick >/dev/null && \
                    ruby -Ilib test/support/visual_harness.rb"
  ```

  Open `http://127.0.0.1:18080/monitor`. The harness rewrites `Host` to loopback
  for delegated requests only. Its control routes are
  `GET /__harness/reset`,
  `GET /__harness/state?name=idle|populate|prefill|thinking|writing|tool_call|error`,
  and `GET /__harness/mode?stream=live|delayed|closed&metrics=ok|fail`.

- Full monolith: `citri-server serve` runs the unified router and control daemon
  on one port. Paths come from a conf file written by `citri-server install`,
  so this path needs that file first.

  ```bash
  citri-server serve --help              # serve [--conf PATH] [--port N] [--set KEY=VALUE]
  citri-server serve --conf "$HOME/.config/citri-server/server.conf"
  ```

  The single-engine launchers are for running one engine outside the monolith:

  ```bash
  examples/run_citri.sh qwen4 production    # gem install of the engine gem
  examples/run_citri.sh muse development    # build the local engine repo, gem install --local
  ```

  Both launchers require a readable `~/.config/citri-server/server.conf` and
  abort with the remedy (`run: citri-server install --allowed-host <hosts>`)
  when it is missing.

## Build commands

Every script and task defined in the repository:

| Command | Description |
| --- | --- |
| `rake test` | Rake test task (`Rakefile`): loads `lib` and `test`, runs `test/*_test.rb`. Also the default task. |
| `rake` | Same as `rake test` (`task default: :test`). |
| `bundle install` | Installs the gemspec dependencies (`Gemfile` is `gemspec`). |
| `gem build citri-server.gemspec` | Builds the gem. Aborts unless `lib/citri/dashboard/build/index.html` exists, with a message telling you to run `cd frontend && npm ci && npm run build` and copy `frontend/build/.` into `lib/citri/dashboard/build/`. |
| `cd frontend && npm ci` | Installs frontend dependencies from `package-lock.json`. |
| `cd frontend && npm run build` | `vite build` — emits the static dashboard into `frontend/build/` (base path `/monitor`, `strict: true`, no SPA fallback). |
| `cd frontend && npm test` | `node --test "test/*.test.js"` against `frontend/test/`. |
| `cd frontend && npm run dev` | `vite dev` for frontend iteration. |
| `node --test scripts/release-notes.test.mjs scripts/publish-release.test.mjs scripts/release-workflow.test.mjs` | Tests for the release tooling scripts. |

Docker equivalents for a host without Ruby, matching the CI workflow:

```bash
# Ruby suite
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"

# Release script tests
docker run --rm -v "$PWD":/src -w /src node:22 bash -lc \
  "node --test scripts/release-notes.test.mjs scripts/publish-release.test.mjs scripts/release-workflow.test.mjs"
```

## Code style

No linter or formatter is configured in this repository: there is no
`.rubocop.yml`, `.editorconfig`, ESLint, Prettier or Biome config, and no CI
lint step. Style is held by convention, so match the surrounding file:

- Ruby files under `lib/`, `test/` and `exe/`, plus `Rakefile` and the gemspec,
  start with `# frozen_string_literal: true`. Two-space indentation.
- The frontend is ESM (`"type": "module"` in `frontend/package.json`) with
  two-space indentation. Components live in `frontend/src/lib/*.svelte`; rune
  modules use the `.svelte.js` suffix (`controls.svelte.js`, `live.svelte.js`),
  plain helper modules use `.js` (`derive.js`, `prefs.js`, `settings.js`).
- Routes are `frontend/src/routes/+page.svelte`, `+layout.svelte`,
  `+layout.js`, `login/+page.svelte` and `settings/+page.svelte`. The
  SvelteKit adapter and paths are configured inside `frontend/vite.config.js`
  (`sveltekit({...})` plugin options) — there is no `svelte.config.js`.
- Tailwind CSS 4 is wired through `@tailwindcss/vite`; theme tokens live in
  `frontend/src/app.css`.
- Svelte 5, `@sveltejs/kit` 3.6, `vite` 8 and `tailwindcss` 4 are pinned to
  exact versions in `frontend/package.json` devDependencies.

## Public contribution workflow

Use the public GitHub repository (<https://github.com/brocasm/citri-server>) for
issues and pull requests. Create a feature branch from `main`, run the frontend
and Ruby test suites locally before opening the PR, and open the PR against
`main`. Do not push directly to `main` or create tags.

## PR process

- Open the pull request on GitHub (<https://github.com/brocasm/citri-server>)
  against `main`. Run the frontend and Ruby test suites locally before opening
  the PR. The repository's CI workflow runs, in order:
  1. frontend `npm ci`, `npm run build`, `npm test` on Node 22;
  2. copy `frontend/build/.` into `lib/citri/dashboard/build/`;
  3. `rake test` inside `docker run ruby:3.3` with
     `gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q`;
  4. check that `lib/citri/dashboard/build` is not tracked by git;
  5. `node --test` over the three release script test files on Node 22.
- Add an entry under `## Unreleased` in `CHANGELOG.md` (Keep a Changelog
  format); every PR does. Released sections are written only by the release
  workflow.
- `lib/citri/dashboard/build/`, `frontend/build/` and `frontend/.svelte-kit/`
  are gitignored — do not commit a build tree.
- There is no pull request template or issue template in the repository, so
  nothing else is required by file convention; `CONTRIBUTING.md` documents the
  contribution conventions.
- Release publication and branch protection are handled by the maintainer;
  contributors must not create tags or publish releases.
