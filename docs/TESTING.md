<!-- generated-by: gsd-doc-writer -->
# Testing

The repository has three independent test suites, one per runtime:

- **Ruby** Minitest suite under `test/` — covers the control daemon, metrics
  recorder, router, proxy, middleware, config reader and updater.
- **Frontend** Node test suite under `frontend/test/` — covers SvelteKit
  derivation logic, control state machines and view contracts.
- **Release script** Node test suite under `scripts/` — covers the release
  notes, publish and workflow scripts.

## Test framework and setup

### Ruby suite

| Item | Value |
| --- | --- |
| Framework | Minitest 5.25.5 (`minitest/autorun` is required by `test/test_helper.rb`) |
| Runner | Rake `Rake::TestTask` in `Rakefile` (default task `test`) |
| Test files | `test/*_test.rb` (22 files) |
| Runtime | Ruby `>= 3.2` (`citri-server.gemspec` `required_ruby_version`); CI and the Docker recipes use `ruby:3.3` |

The dev dependencies are declared in `citri-server.gemspec` and pinned in
`Gemfile.lock`: `minitest` 5.25.5, `rake`, plus the runtime gems `rack`
(`~> 3.0`), `rackup` and `webrick`. Install them before running anything:

```bash
gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q
```

The repository does not assume Ruby is installed on the host; the supported way
to run the suite is the Docker command in [Running tests](#running-tests).

**Build tree prerequisite.** `test/dashboard_build_test.rb` and
`test/proxy_test.rb` read the built static dashboard at
`lib/citri/dashboard/build/`, which is gitignored. Build the frontend and copy
its output into the gem tree first (see `README.md`):

```bash
cd frontend
npm ci
npm run build
rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
cp -R build/. ../lib/citri/dashboard/build/
```

Where `/root/.npm` is not writable, prefix the npm commands with
`NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache`.

### Frontend suite

| Item | Value |
| --- | --- |
| Framework | Node.js built-in test runner (`node:test` + `node:assert/strict`) |
| Runner | `npm test` in `frontend/`, which runs `node --test "test/*.test.js"` |
| Test files | `frontend/test/*.test.js` (23 files) |
| Node version | Node 22 (pinned by `actions/setup-node` in CI) |

No test framework is installed: `frontend/package.json` has no jest, vitest or
mocha dependency. Setup is an install, then a build:

```bash
cd frontend
npm ci
npm run build
npm test
```

`npm run build` must precede `npm test`: `frontend/test/login.test.js` asserts
that `build/login.html` exists.

### Release script suite

The scripts under `scripts/` have their own tests (`*.test.mjs`), also written
against `node:test` and `node:assert/strict`, and run with `node --test` on
Node 22.

## Running tests

### Full Ruby suite

```bash
rake test
```

`Rakefile` adds `lib` and `test` to the load path and runs every
`test/*_test.rb`. The default Rake task is `test`.

Without Ruby on the host, run the same suite in Docker:

```bash
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

### A single Ruby test file or test

The `rake` task always runs the whole `test/*_test.rb` file list, so target a
file by invoking it directly with the same load paths (`lib` and `test`):

```bash
ruby -Ilib:test test/config_test.rb
```

Filter by test method name with Minitest's `-n` option (a regex):

```bash
ruby -Ilib:test test/gemspec_test.rb -n /accepts/
```

To run these inside the `ruby:3.3` container, reuse the Docker command above and
swap its trailing `rake test` for the `ruby -Ilib:test ...` command you want.

### Frontend tests

```bash
cd frontend
npm test          # node --test "test/*.test.js" — all 23 files
```

One file at a time by invoking the runner directly:

```bash
cd frontend
node --test test/derive-cold.test.js
```

### Release script tests

```bash
node --test scripts/release-notes.test.mjs scripts/publish-release.test.mjs scripts/release-workflow.test.mjs
```

### Watch mode

No watch-mode script or Rake task is configured. `frontend/package.json`
defines only `test`, `build` and `dev`; `Rakefile` defines only `test` (the
default task).

### Visual verification harness

`test/support/visual_harness.rb` is a test-only Rack harness (never packaged —
the gemspec only ships `lib/**/*`, `exe/*`, `LICENSE`, `README.md` and
`CHANGELOG.md`). It serves the real `Citri::Dashboard::Middleware` with a
synthetic engine on port 18080 for browser captures:

```bash
docker run --rm -p 127.0.0.1:18080:18080 -v "$PWD":/repo -w /repo \
  ruby:3.3 sh -c "gem install --no-document rack rackup webrick >/dev/null && \
                  ruby -Ilib test/support/visual_harness.rb"
```

Open `http://127.0.0.1:18080/monitor`. The harness rewrites `HTTP_HOST` to
loopback for requests it delegates to the Middleware; production Host
validation is unchanged. Control routes:

- `GET /__harness/reset` — reset engine and middleware state
- `GET /__harness/state?name=idle|populate|prefill|thinking|writing|tool_call|error`
- `GET /__harness/mode?stream=live|delayed|closed&metrics=ok|fail`

## Writing new tests

### Ruby tests

- Name new files `test/<topic>_test.rb`. `Rakefile` globs `test/*_test.rb`, so
  new files are picked up without editing the Rakefile.
- Start files with `# frozen_string_literal: true` and
  `require_relative 'test_helper'`; define one or more classes subclassing
  `Minitest::Test` with `test_` methods.
- `test/test_helper.rb` loads `minitest/autorun`, `json`, `stringio`, `tmpdir`,
  `fileutils` and `citri/dashboard`, and provides shared helpers:
  - `FakeEngine` — duck-typed engine stand-in exposing `model_id`,
    `context_size`, `properties`, `observe(&block)` and `emit(event, fields)`;
    pass `observe: false` to make `respond_to?(:observe)` false.
  - `FakeClock` — deterministic clock (`#call`, `#advance(seconds)`) for
    injecting monotonic and wall time.
  - `build_recording_app(calls)` — inner Rack app lambda that records the
    request envs it receives.
  - `quiet { ... }` — silences `$stderr` around expected warnings.
  - Schema key sets `ENTRY_KEYS`, `LIVE_KEYS`, `TOTALS_KEYS`, `STATS_KEYS`,
    `TOP_LEVEL_KEYS` — sorted, for exact-key assertions on `/metrics`
    snapshots.
- Isolation patterns in use: `Dir.mktmpdir` for temporary trees, `Open3` for
  spawned shell (`test/launchers_test.rb`), `load` for `.ru` files
  (`test/mock_engine_test.rb` loads `examples/config_mock.ru`), and
  `Dir.stub`/`File.stub` for filesystem-free cases (`test/gemspec_test.rb`).
- `test/no_env_test.rb` is a regression guard for the configuration contract
  (see [CONFIGURATION.md](CONFIGURATION.md)): `lib/**/*.rb` may only read
  `ENV['SUDO_USER'|'USER']` in `server.rb`, `examples/*.{ru,sh}` must contain
  no `ENV[`/`ENV.fetch`, and `lib/citri/dashboard/templates/*.service` may only
  carry an `Environment=` line for `GEM_HOME=`. Adding an environment read
  breaks that test.

### Frontend tests

- Name new files `frontend/test/<name>.test.js` and use
  `import test from 'node:test'` plus `import assert from 'node:assert/strict'`.
- Two styles are in use:
  - Pure unit tests against modules in `frontend/src/lib/` (`derive.js`,
    `controls.js`, ...). The package.json `imports` map resolves `#lib/*` to
    `./src/lib/*`.
  - Source-contract tests that read a component or stylesheet with
    `readFileSync` and assert on its text with `assert.match` — for example
    `frontend/test/cold-cache.test.js` checks `src/lib/LiveView.svelte` and
    `src/app.css`. Paths are resolved with `new URL('../src/...',
    import.meta.url)`.
- `.svelte.js` rune modules are not plain JS. `frontend/test/live.svelte.test.js`
  compiles the module with `compileModule` from `svelte/compiler`, writes the
  output to a temp `.mjs` file next to the source so bare specifiers like
  `svelte/internal/client` resolve, imports it, then deletes the temp file —
  follow that pattern for rune state modules.

### Release script tests

Name files `scripts/<name>.test.mjs`, use `import { test } from 'node:test'`
and `node:assert/strict`, and drive the scripts through
`child_process.spawnSync` (see `scripts/release-notes.test.mjs`).

## Coverage requirements

No coverage threshold configured. There is no SimpleCov setup, no coverage
configuration in `frontend/package.json`, and no coverage collection or
enforcement step in CI.

## CI integration

CI runs on Gitea Actions in `.gitea/workflows/ci.yml`: workflow name `ci`,
single job `gate`, triggered on `pull_request` targeting `dev` or `main`. Steps
in order:

1. **frontend tests + build** — `working-directory: frontend` with Node 22
   (`actions/setup-node@v4`, `node-version: '22'`): `npm ci`, `npm run build`,
   `npm test`.
2. **copy build into gem tree** — wipes and recreates
   `lib/citri/dashboard/build`, then copies `frontend/build/.` into it.
3. **ruby tests (docker ruby:3.3)** — streams the working tree (excluding
   `.git`, `frontend/node_modules`, `frontend/build`) into a `ruby:3.3`
   container, installs `minitest:5.25.5 rake rack rackup webrick`, and runs
   `rake test`.
4. **build must stay untracked** — fails if `git ls-files
   lib/citri/dashboard/build` prints anything.
5. **release script tests (docker node:22)** — `node --test
   scripts/release-notes.test.mjs scripts/publish-release.test.mjs
   scripts/release-workflow.test.mjs`.

`.gitea/workflows/release.yml` is the release path on pushes to `main`. Its
**frontend tests + build (docker node:22)** step runs `npm ci`, `npm run build`
and `npm test` inside `frontend/` before the gem is built; it does not run
`rake test`.
