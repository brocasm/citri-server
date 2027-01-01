---
phase: 16-static-route-docs
plan: 16-01
type: plan
wave: 1
depends_on: []
files_modified:
  - lib/citri/dashboard/rack_support.rb
  - test/static_build_test.rb
  - test/middleware_test.rb
autonomous: true
requirements: [R-68, R-69]
---

# Phase 16 — Static route hardening + docs reconciliation : PLAN

Worktree: `/root/workspace/citri-project/citri-dashboard/.worktrees/phase16-static-route`
Branch: `feat/phase16-static-route` (base `2c090463b98915d4d55abf3fd806c50ff5a8a209` on `dev`).
Sources of truth: `16-CONTEXT.md`, `AGENTS.md`, current source at HEAD.

This plan writes **no production code itself**. It locks the exact file-level
changes, behavior contracts, RED/GREEN tests, docs edits and commands so an
execution child can implement without asking questions.

Frontmatter `files_modified` is narrowed to Task 16-01's scope fence only; it
does not authorize edits outside that task. Task 16-02 is authorized only for
`docs/ARCHITECTURE.md` + `docs/CONFIGURATION.md`; Task 16-03 is authorized only
for `docs/TESTING.md` + `CONTRIBUTING.md` + `docs/DEVELOPMENT.md`.
`docs/GETTING-STARTED.md` is verified read-only (no drift found; no edit
authorized).

## Requirements traceability

The frontmatter `requirements` IDs are defined against the 16-CONTEXT.md
"Scope (locked)" bullets:

| ID | Requirement (16-CONTEXT.md locked scope) | Tasks |
|----|------------------------------------------|-------|
| R-68 | Static route hardening re-implemented with tests — extensionless paths resolve to `#{decoded}.html`, `ArgumentError` rescue for decoded null bytes BEFORE the `contained_in_build_root?` containment check, containment preserved, no path traversal. | 16-01 (genuine RED/GREEN fix: extend the `ArgumentError` rescue to cover decode + segment split + extensionless probe before containment; unit tests in new `test/static_build_test.rb`; end-to-end regression in `test/middleware_test.rb`) |
| R-69 | Docs reconciliation — resolve the six conflicting docs independently of PR #30, honoring the public-docs doctrine (no Gitea/private infra mentions). | 16-02 (`docs/ARCHITECTURE.md` + `docs/CONFIGURATION.md`: settings batch `Config.set_keys` + `StaticBuild` behavior), 16-03 (`docs/TESTING.md` + `CONTRIBUTING.md` + `docs/DEVELOPMENT.md`: stale counts/terminology; doctrine grep verified across all six; `docs/GETTING-STARTED.md` verified clean/read-only) |

## <objective>

Close the remaining static-route hardening gap under R-68 and reconcile the six
public docs under R-69 against current source, without touching PR #30:

1. **R-68 — `ArgumentError` rescue order / coverage in `monitor`** (genuine
   RED/GREEN). At HEAD, `RackSupport::StaticBuild#monitor`
   (`lib/citri/dashboard/rack_support.rb:89-104`) already resolves extensionless
   paths to `#{decoded}.html` and rescues `ArgumentError` for decoded null bytes
   around the extensionless probe (`:96-103`), before the
   `contained_in_build_root?` check (`:104`). However `segments =
   decoded.split('/')` at `:92` runs **outside** that `begin/rescue`; a
   percent-encoded invalid UTF-8 path (`/monitor/%FF`, `/monitor/%C3`, …)
   raises `ArgumentError: invalid byte sequence in UTF-8` from `split`, which
   escapes `monitor`. The fix moves `decoded = Rack::Utils.unescape_path(target)`,
   the segment split, the dot-segment/dotfile rejection and the extensionless
   `.html` probe under one `begin … rescue ArgumentError` that returns
   `not_found` (404) **before** `contained_in_build_root?`. The containment
   check, extensionless resolution and dot-segment defenses stay unchanged.
2. **R-68 tests**: a new focused `test/static_build_test.rb` for the
   `StaticBuild` module (extensionless resolution characterization, invalid
   UTF-8 RED, null-byte/invalid-UTF-8 rejected before containment, symlink +
   traversal containment locks), plus an end-to-end regression test in
   `test/middleware_test.rb` asserting invalid UTF-8 percent-encoded
   `/monitor/*` paths answer `404` instead of raising. TDD RED/GREEN with honest
   characterization notes for assertions that already pass pre-change.
3. **R-69 — docs reconciliation** (review-based, non-TDD):
   - `docs/ARCHITECTURE.md` and `docs/CONFIGURATION.md` still describe
     `/control/settings` persistence through the per-key `Config.set_key`,
     stale after Phase 15's batch `Config.set_keys`; and `ARCHITECTURE.md`'s
     `StaticBuild` description omits the extensionless fallback and
     null-byte/invalid-UTF-8 guard. Correct both against current source.
   - `docs/TESTING.md` says `21 files` for `test/*_test.rb` (actual 22) and
     `17 files` for `frontend/test/*.test.js` (actual 26, two mentions);
     `CONTRIBUTING.md` says "both test suites" (TESTING documents three: Ruby,
     frontend, release scripts); `docs/DEVELOPMENT.md` says "both test suites"
     (clarify Ruby + frontend).
   - Doctrine verification across all six docs: no Gitea/private-infra
     mentions; public URLs point to `https://github.com/brocasm/citri-server`.
4. Non-goals (scope fences, must remain untouched): no PR #30 merge/rebase or
   reconciliation of its 107-file scope; no auto-update work (issue #27
   PO-gated); no CHANGELOG/README edits (outside the CONTEXT expected-files
   list); no `Config.set_key` removal; no frontend changes/tests; no
   deploy/live verification/push/PR/merge/tag/release.

## Source re-verification against HEAD (`2c09046`)

Audit claims from `16-CONTEXT.md` were re-checked against current source. Two
claims no longer hold as stated and are corrected here; the remaining scope is
adjusted to the real gap.

| Audit claim | Status at HEAD | Evidence |
|-------------|----------------|----------|
| "PR #30 changes `rack_support.rb`: extensionless paths resolve to `#{decoded}.html`, rescuing `ArgumentError` … it currently exists only inside the unmerged 107-file PR #30 branch" | **No longer holds as stated (already merged); one real gap remains.** | The extensionless block + null-byte rescue are already in HEAD via `7d664de` (`feat(12-08): add settings page and static route fallback`, 2026-12-31): `lib/citri/dashboard/rack_support.rb:96-103`. Embedded coverage exists at `test/middleware_test.rb:222-226` (`settings.html` fallback) and `:262-269` (null bytes). PR #30 head (`2803262`, = `origin/dev` at PR time) is an ancestor of HEAD and `git diff HEAD 2803262 -- lib/citri/dashboard/rack_support.rb` is empty. |
| "Extensionless resolution + null-byte rescue satisfy R-68 completely" | **Genuine gap found: invalid UTF-8 `ArgumentError` escapes `monitor`.** | `decoded.split('/')` at `rack_support.rb:92` runs before the `begin … rescue ArgumentError` at `:96-103`. Docker `ruby:3.3` probe (`StaticBuild#monitor`): `/monitor/%FF`, `/monitor/%C3`, `/monitor/sub%FF` → `RAISED ArgumentError: invalid byte sequence in UTF-8`; `/monitor/%00` → 404; `/monitor/sub/page` → 200. `Middleware#call` does not rescue around `monitor` (`lib/citri/dashboard/middleware.rb:32-55`), so the exception propagates instead of a 404. |
| "Six reproduced doc conflicts: `git merge-tree` shows add/add conflicts in six docs (evidence `/tmp/pr30-merge-tree-check.txt`)" | **No longer holds at HEAD.** | `/tmp/pr30-merge-tree-check.txt` is stale. At HEAD `git merge-tree --write-tree origin/main 2803262` exits 0 (tree `688048a431efc71a85472f065b0a64a478371325`) with no conflicts. All six docs exist on both sides and differ only in `docs/ARCHITECTURE.md`'s phase-14 loop-guard paragraph (8 lines, `72f5837`). Public-orientation commit `9abab3a` ("docs: orient public documentation to GitHub") is an ancestor of HEAD, `origin/main` and PR #30 head. |
| "Docs may mention Gitea/private infra and need orientation to GitHub" | **Already clean at HEAD; doctrine grep passes.** | `grep -rniE "gitea\|grevire\|netbird\|172\.(1[6-9]\|2[0-9]\|3[01])\.\|192\.168\.\|10\.[0-9]+\.[0-9]+\.[0-9]+\|cachyos\|private (repo\|repository\|infra\|host)"` over the six docs exits 1 (no match; only `svelte/internal/client` in `docs/TESTING.md:211` is a library path, not infrastructure). Public links point to `https://github.com/brocasm/citri-server` (`CONTRIBUTING.md:54,63`, `docs/DEVELOPMENT.md:30,174,181`, `docs/GETTING-STARTED.md:37,64`). |
| Residual docs drift against current source | **Concrete drift found (documented below).** | `docs/ARCHITECTURE.md:71,90,92` and `docs/CONFIGURATION.md:84-88,139-141,243,255-256` still document per-key `Config.set_key` and omit `Config.set_keys` (Phase 15, `lib/citri/dashboard/config.rb:144`, `lib/citri/dashboard/server.rb:1052`). `docs/TESTING.md:21` says 21 Ruby test files (actual 22); `:57,119` say 17 frontend files (actual 26). `CONTRIBUTING.md:5` and `docs/DEVELOPMENT.md:69` say "both test suites". |

No audit claim is silently dropped: R-68 is narrowed to the real remaining gap
(plus a full behavior lock in new tests), and R-69 is narrowed from conflict
resolution (no longer reproduces) to doctrine verification + the factual drift
above. PR #30 is **not** merged, rebased or imported.

## Locked design decisions (do not re-open)

- **R-68 fix is the smallest change in `lib/citri/dashboard/rack_support.rb`.**
  In `StaticBuild#monitor` (`:89-104`), move the decode + segments + dot-segment
  guard + extensionless `.html` probe inside one `begin … rescue ArgumentError`
  block, and keep `return not_found unless contained_in_build_root?(decoded)`
  **after** it:

  ```ruby
  def monitor(env, path)
    target = path == '/monitor' || path == '/monitor/' ? '/index.html' : path['/monitor'.length..]
    begin
      decoded = Rack::Utils.unescape_path(target)
      segments = decoded.split('/')
      # Defense in depth over Rack::Files' own validation: never resolve
      # dot segments or dotfiles below the build root.
      return not_found if segments.any? { |segment| segment == '.' || segment == '..' || segment.start_with?('.') }
      if File.extname(decoded).empty? && File.file?(File.join(@build_root, "#{decoded}.html"))
        decoded = "#{decoded}.html"
        target = "#{target}.html"
      end
    rescue ArgumentError # decoded null bytes or invalid UTF-8 (audit F8)
      return not_found
    end
    return not_found unless contained_in_build_root?(decoded)
    # ... unchanged header/body handling (:105-122)
  ```

  Everything after `:104` (`contained_in_build_root?` at `:126-132`, header
  handling, MIME overrides, `not_found` at `:134-136`) stays byte-identical.
  The existing `ArgumentError` rescue inside `contained_in_build_root?` stays as
  defense in depth. No change to `HostGuard`, no new method, no new response
  shape: undecodable paths answer the existing `not_found` 404 plain-text body.
- **R-68 hardening tests live in a new `test/static_build_test.rb`** using a
  small `Harness` class that includes `Citri::Dashboard::RackSupport::StaticBuild`,
  calls `init_static_build(root)` with a `Dir.mktmpdir` tree and counts
  `contained_in_build_root?` calls (`super`), so the
  "reject before containment" ordering is directly observable. The file has no
  dependency on the gitignored dashboard build tree (`lib/citri/dashboard/build`),
  so it runs green without any frontend build/placeholder.
- **`test/middleware_test.rb` gets one new end-to-end test** (do not rewrite
  existing tests; `test_monitor_null_byte_paths_never_raise` at `:262-269` and
  `test_monitor_serves_static_build` at `:186-231` stay unchanged). The new
  test drives the real `Middleware` with its tmpdir `@build_root` and asserts
  404 (not an exception/500) for `/monitor/%FF`, `/monitor/%C3`,
  `/monitor/sub%FF`, `/monitor/foo%FF.html` and no `TOP-SECRET-OUTSIDE-ROOT`
  leak.
- **RED/GREEN honesty**:
  - 16-01 genuine RED: `test_invalid_utf8_percent_encoded_paths_return_404_not_raise`
    and `test_null_byte_and_invalid_utf8_rejected_before_containment_check`
    (`/monitor/%FF` raises `ArgumentError` pre-change) and the new middleware
    test.
  - 16-01 characterization locks (pass pre-change; report honestly, not RED
    signals): extensionless resolution, explicit `.html` still served, missing
    path 404, symlink/traversal containment.
  - 16-02 and 16-03 are **docs review tasks, non-TDD** (no Ruby behavior
    change; verification is doctrine/factual grep + diff review, no test
    claim).
- **Docs wording contracts (16-02)**:
  - `docs/ARCHITECTURE.md:71`: a `PUT /control/settings` validates every field,
    persists the submitted changes in **one batch** through the injected writer
    (`Config.set_keys`), and only **then** mutates runtime state, so a failed
    write leaves both the conf file and the process unchanged.
  - `docs/ARCHITECTURE.md:90`: `Config` row mentions both atomic per-key
    `set_key` and batch `set_keys` (all keys staged in memory, one tmp write +
    rename; failure raises `Config::Error` and leaves the conf byte-identical).
  - `docs/ARCHITECTURE.md:92`: `StaticBuild` sentence documents dot-segment /
    dotfile rejection, extensionless `<path>.html` resolution, the
    `ArgumentError` rescue (decoded null bytes and invalid UTF-8) before the
    containment check, and symlink containment against the build-root realpath.
  - `docs/CONFIGURATION.md:84-88`: document `Config.set_keys(path, updates)` as
    the batch write path used by `/control/settings`: validates every key
    against `KEYS + OPTIONAL` before writing, stages all replacements over one
    UTF-8 read, commits the whole batch with one tmp write + one rename, raises
    `Config::Error` on failure leaving the conf byte-identical; keep
    `Config.set_key(path, key, value)` documented for single-key writes.
  - `docs/CONFIGURATION.md:139-141`: loop-guard keys are persisted in the same
    settings batch via `Config.set_keys`, so saved values survive a restart.
  - `docs/CONFIGURATION.md:243`: `PUT /control/settings` validates every field,
    persists the submitted changes as one batch with `Config.set_keys`, then
    mutates runtime state (remove "applies changes hot, then persists").
  - `docs/CONFIGURATION.md:255-256`: persistence failure answers `500
    {"error":"conf write failed","code":"conf_write_failed"}` and leaves both
    the conf file (byte-identical) and runtime fields unchanged.
- **Docs counts/terminology (16-03)**:
  - `docs/TESTING.md:21`: `test/*_test.rb` `(21 files)` → `(22 files)`.
  - `docs/TESTING.md:57`: `frontend/test/*.test.js` `(17 files)` → `(26 files)`.
  - `docs/TESTING.md:119`: `— all 17 files` → `— all 26 files`.
  - `CONTRIBUTING.md:5`: "keep both test suites green" → "keep all test suites
    green" (TESTING documents Ruby, frontend and release-script suites).
  - `docs/DEVELOPMENT.md:69`: "running both test suites" → "running the Ruby
    and frontend test suites" (the two commands immediately below).
  - Counts are verified by `ls test/*_test.rb | wc -l` → `22` and
    `ls frontend/test/*.test.js | wc -l` → `26`.
- **Doctrine verification command (16-02 and 16-03)**:
  ```bash
  grep -rniE "gitea|grevire|netbird|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|10\.[0-9]+\.[0-9]+\.[0-9]+|cachyos|private (repo|repository|infra|host)" \
    CONTRIBUTING.md docs/ARCHITECTURE.md docs/CONFIGURATION.md docs/DEVELOPMENT.md docs/GETTING-STARTED.md docs/TESTING.md
  ```
  Must produce **no output** (exit 1). Public links must use
  `https://github.com/brocasm/citri-server`.
- **Scope fences**: only `lib/citri/dashboard/rack_support.rb`,
  `test/static_build_test.rb` (new), `test/middleware_test.rb`,
  `docs/ARCHITECTURE.md`, `docs/CONFIGURATION.md`, `docs/TESTING.md`,
  `CONTRIBUTING.md`, `docs/DEVELOPMENT.md` change. `frontend/**`, `README.md`,
  `CHANGELOG.md` and `.planning/**` untouched by the executor.

## Verification environment (mandatory)

- No Ruby on this host. Ruby tests run **only** inside Docker `ruby:3.3`.
- Dependency-install failure (rubygems timeout / no network / no IPv4 egress),
  missing Docker daemon, or a container error is a **blocker**: stop, report it,
  never fall back to host Ruby, never claim a test passed without observed
  output.
- Baseline observed by the planner at HEAD (`2c09046`):
  `test/middleware_test.rb` in Docker `ruby:3.3` (`minitest:5.25.5`) →
  `25 runs, 284 assertions, 0 failures, 1 errors, 0 skips`; the single error is
  `MiddlewareTest#test_default_build_root_is_lib_citri_dashboard_build`
  (`Errno::ENOENT` on `lib/citri/dashboard/build/index.html`, the gitignored
  frontend build tree), unrelated to this phase. With the placeholder build
  `index.html` (procedure below) that test passes.
- Primary commands (mirror Phase 13/14/15: `gem install` only, no bundler, so
  the gemspec is not evaluated):

```bash
# 16-01 new StaticBuild unit tests (no build tree needed)
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase16-static-route:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/static_build_test.rb"

# 16-01 end-to-end middleware regression + existing monitor tests
# (placeholder build index satisfies test_default_build_root_is_lib_citri_dashboard_build;
#  build/ is gitignored — create before, remove after, never commit)
mkdir -p lib/citri/dashboard/build && printf '<!doctype html>\n' > lib/citri/dashboard/build/index.html
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase16-static-route:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/middleware_test.rb"
rm -rf lib/citri/dashboard/build
```

- Single test name: append `-n '/pattern/'` to the `ruby` invocation.
- **Bundler alternative** (only if an executor uses `bundle install` /
  `bundle exec`): `citri-server.gemspec` hard-gates on
  `lib/citri/dashboard/build/index.html` (`citri-server.gemspec:7-9`). Create a
  placeholder before `bundle install` and remove it after (the build tree is
  gitignored; never commit it):

```bash
mkdir -p lib/citri/dashboard/build && printf '<!doctype html>\n' > lib/citri/dashboard/build/index.html
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase16-static-route:/w \
  -w /w ruby:3.3 bash -lc \
  "bundle install --quiet && bundle exec ruby -Ilib -Itest test/static_build_test.rb"
rm -rf lib/citri/dashboard/build
```

- Full Ruby suite (final gate, optional for this phase):

```bash
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase16-static-route:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

  Note: `rake test` includes `test/dashboard_build_test.rb` which requires the
  real built dashboard at `lib/citri/dashboard/build` (gitignored, absent
  here). A placeholder `index.html` is **not** sufficient for the full suite.
  If the frontend build is unavailable in the container, run the full suite,
  confirm any failures are only the known missing-build tests, and report that
  honestly as an environment blocker — never claim a green full suite without
  observed output. At minimum `test/static_build_test.rb` and
  `test/middleware_test.rb` must be fully green.
- Docs tasks (16-02, 16-03): no Ruby test execution required; verification is
  the doctrine grep above, factual greps (`grep -n "Config.set_keys" …`, counts
  `ls … | wc -l`) and `git diff` review. Executor must not claim a test passed
  for a docs task.
- Frontend tests: not required (no frontend files are touched). If a frontend
  file were touched, the scope fence is violated — revert and report.
- Executor must commit each task atomically with explicit pathspecs inside the
  worktree, and must not commit `.planning/` files (planner-only).

## <tasks>

### Task 16-01 — R-68: `monitor` rescues `ArgumentError` before containment; static route tests

- **id**: 16-01
- **type**: tdd (genuine RED for invalid UTF-8; characterization locks for
  already-working extensionless/containment behavior)
- **requirements**: R-68
- **files_modified** (scope fence): `lib/citri/dashboard/rack_support.rb`,
  `test/static_build_test.rb` (new), `test/middleware_test.rb`

**RED (tests first):**

A. Create `test/static_build_test.rb`:

```ruby
# frozen_string_literal: true

require_relative 'test_helper'

class StaticBuildTest < Minitest::Test
  # Harness includes the module under test and records containment checks so
  # the ArgumentError rescue ordering is directly observable.
  class Harness
    include Citri::Dashboard::RackSupport::StaticBuild

    attr_reader :containment_calls

    def initialize(root)
      @containment_calls = 0
      init_static_build(root)
    end

    def contained_in_build_root?(decoded_path)
      @containment_calls += 1
      super
    end
  end
  # tests below ...
end
```

Add these tests (with the exact assertions):

1. `test_invalid_utf8_percent_encoded_paths_return_404_not_raise` — **genuine
   RED**:
   - `['/monitor/%FF', '/monitor/%C3', '/monitor/sub%FF', '/monitor/foo%FF.html'].each`
     call `@static.monitor(env_for(path), path)`.
   - Assert `status == 404`, `headers['content-type'] == 'text/plain'`, body
     exactly `"File not found\n"`.
   - Pre-change RED: `decoded.split('/')` at `rack_support.rb:92` raises
     `ArgumentError: invalid byte sequence in UTF-8`, so the call errors
     (verified by planner in Docker `ruby:3.3` for `/monitor/%FF`,
     `/monitor/%C3`, `/monitor/sub%FF`).
2. `test_null_byte_and_invalid_utf8_rejected_before_containment_check` —
   **genuine RED** (via `/monitor/%FF`):
   - `['/monitor/%00', '/monitor/sub%00.txt', '/monitor/x%00y', '/monitor/%FF'].each`
     call `@static.monitor(env_for(path), path)`; assert `status == 404`.
   - `assert_equal 0, @static.containment_calls` — rescuing `ArgumentError`
     (decoded null bytes and invalid UTF-8) happens **before**
     `contained_in_build_root?`.
   - Pre-change RED: `/monitor/%00` passes (404, no containment call), but
     `/monitor/%FF` raises before the assertions complete.
3. `test_extensionless_path_resolves_to_html_when_present` —
   **characterization lock (passes pre-change; report honestly, not RED)**:
   - `/monitor/settings` → 200, `content-type == 'text/html; charset=utf-8'`,
     body includes `<title>Settings</title>`, `cache-control == 'no-cache'`,
     `x-content-type-options == 'nosniff'`.
   - `/monitor/sub/page` → 200, body includes `<title>Page</title>`.
   - `/monitor/settings.html` → 200 (explicit `.html` still served).
   - `/monitor/plain` → 200, body `plain-file` (real extensionless file served
     as-is when `<path>.html` does not exist).
   - `/monitor/missing` → 404, body `File not found\n`.
   - `/monitor/settings/` → 404 (directory-like path is not resolved to
     `settings/.html`; no traversal/alias).
4. `test_traversal_and_symlink_containment_preserved` —
   **characterization lock (passes pre-change)**:
   - Setup `@outside = Dir.mktmpdir('citri-static-outside')` with
     `secret.html` and `secret.txt` containing `TOP-SECRET-OUTSIDE-ROOT`;
     `File.symlink(@outside, File.join(@build_root, 'escape'))` and
     `File.symlink(File.join(@outside, 'secret.txt'), File.join(@build_root, 'outside.html'))`.
   - `['/monitor/../secret.html', '/monitor/%2e%2e/secret.html', '/monitor/.hidden', '/monitor/sub/../../secret.html', '/monitor/escape/secret.html', '/monitor/escape/secret', '/monitor/outside.html', '/monitor/outside']`
     each → 404 and body excludes `TOP-SECRET-OUTSIDE-ROOT`.
   - Normal `/monitor/settings` still 200 after the guards.
   - Teardown removes `@build_root`, `@outside`, both symlinks.
   - Note: `/monitor/escape/secret` exercises the extensionless probe
     (`File.file?` follows the symlink) followed by the realpath containment
     rejection; `/monitor/outside` does the same through an `.html` symlink.

Helpers in the test file: `env_for(path)` returning `'REQUEST_METHOD' => 'GET'`,
`'PATH_INFO' => path`, `'rack.input' => StringIO.new('')`; `read_body(body)`
concatenating chunks and closing the body when it responds to `close`.

B. Extend `test/middleware_test.rb`: add a new test method after
`test_monitor_null_byte_paths_never_raise` (do not alter the existing tests):

```ruby
def test_monitor_invalid_utf8_percent_encoded_paths_return_404_not_raise
  # Audit F8: an invalid UTF-8 decode must be rejected as 404, never raise.
  ['/monitor/%FF', '/monitor/%C3', '/monitor/sub%FF', '/monitor/foo%FF.html'].each do |path|
    status, headers, body = @middleware.call(env_for(path))
    raw = read_body(body)
    assert_equal 404, status, "path #{path} did not return 404"
    assert_equal 'text/plain', headers['content-type']
    assert_equal "File not found\n", raw
    refute_includes raw, 'TOP-SECRET-OUTSIDE-ROOT'
  end
end
```

**RED verification** before the production change:

```bash
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase16-static-route:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/static_build_test.rb"
mkdir -p lib/citri/dashboard/build && printf '<!doctype html>\n' > lib/citri/dashboard/build/index.html
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase16-static-route:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/middleware_test.rb -n '/invalid_utf8/'"
rm -rf lib/citri/dashboard/build
```

Record: new invalid-UTF-8 tests fail with `ArgumentError: invalid byte
sequence in UTF-8` (not LoadError/typo); characterization tests in
`test/static_build_test.rb` pass pre-change unless the file fails on the RED
tests. A failure for the wrong reason is not RED — fix the test first.

**GREEN (implementation, `lib/citri/dashboard/rack_support.rb`):**

Apply the locked `monitor` change: wrap `Rack::Utils.unescape_path(target)`
through the extensionless `.html` probe in `begin … rescue ArgumentError =>
return not_found`, keeping `contained_in_build_root?` after the rescue block
(exact snippet in "Locked design decisions"). Do not change any other line of
`rack_support.rb` (`HostGuard`, MIME overrides, cache headers, `not_found`,
`contained_in_build_root?`). Update the comment on the rescue to cite both
decoded null bytes and invalid UTF-8. Update the `contained_in_build_root?`
rescue comment only if needed (the `ArgumentError` there stays as defense in
depth; optional, no behavior change).

**GREEN verification**: re-run both commands above:
- `test/static_build_test.rb` → 0 failures, 0 errors (RED tests now green,
  characterization locks green).
- `test/middleware_test.rb` (without `-n` filter, with the placeholder build
  index) → 0 failures, 0 errors (baseline error resolved by placeholder;
  existing 25 tests plus the new one).

**Acceptance criteria**:
- Invalid UTF-8 percent-encoded `/monitor/*` paths (`%FF`, `%C3`, embedded in a
  segment or before `.html`) return the plain-text 404 `File not found\n` from
  `monitor` and never raise `ArgumentError` (unit and middleware level).
- Decoded null bytes and invalid UTF-8 are rejected before
  `contained_in_build_root?` is invoked (`containment_calls == 0` in the
  harness test).
- Extensionless paths resolve to `#{decoded}.html` when that file exists;
  missing files 404; explicit `.html` and real extensionless files still serve.
- Traversal, dot-segment, dotfile and symlink escape (including `.html`
  symlinks) remain 404 with no content leak; normal serving stays 200.
- `git diff 2c09046 -- lib/citri/dashboard/rack_support.rb` shows only the
  `monitor` rescue restructuring; `lib/citri/dashboard/middleware.rb`,
  `lib/citri/dashboard/proxy.rb` and `frontend/` untouched.

**Commit**:
`git add lib/citri/dashboard/rack_support.rb test/static_build_test.rb test/middleware_test.rb && git commit -m "fix(static): reject undecodable monitor paths before containment"`

---

### Task 16-02 — R-69: reconcile ARCHITECTURE + CONFIGURATION with current source

- **id**: 16-02
- **type**: docs (review-based; non-TDD — no runtime behavior change)
- **requirements**: R-69
- **depends_on**: 16-01 (documents the final static-route behavior)
- **files_modified** (scope fence): `docs/ARCHITECTURE.md`,
  `docs/CONFIGURATION.md`

**Actions:**

1. `docs/ARCHITECTURE.md`:
   - Line 71 replace the `/control/settings` sentence so it states: a `PUT`
     validates every field, persists the submitted changes in **one batch**
     through the injected writer (`Config.set_keys`), and only then mutates
     runtime state, so a failed write leaves both the conf file and the process
     unchanged.
   - Line 90 (`Citri::Dashboard::Config` row): "strict conf reader/writer (regex
     over known keys, no eval), plus atomic per-key `set_key` and batch
     `set_keys` (all keys staged in memory, single tmp write + rename; a
     failure raises `Config::Error` and leaves the conf byte-identical)."
   - Line 92 (`Shared Rack helpers` paragraph): describe `StaticBuild` as
     rejecting dot segments/dotfiles, resolving extensionless paths to
     `<path>.html` when that file exists, rescuing `ArgumentError` from decoded
     null bytes or invalid UTF-8 **before** the `contained_in_build_root?`
     check, and enforcing symlink containment against the realpath of the build
     root.
2. `docs/CONFIGURATION.md`:
   - Lines 84-88 ("Parser rules"): keep `Config.set_key(path, key, value)` as
     the single-key atomic writer, then add the batch writer contract used by
     `/control/settings`: `Config.set_keys(path, updates)` takes an ordered
     array of `[key, value]` pairs, validates every key against `KEYS +
     OPTIONAL` before writing, stages all replacements over one UTF-8 read of
     the conf, and commits the whole batch with a single tmp write + single
     rename; any failure raises `Config::Error` and leaves the conf
     byte-identical (tmp removed in `ensure`); an empty batch is a no-op after
     validation; only allowlisted keys are accepted.
   - Lines 139-141 (loop-guard note): replace `by Config.set_key` with the
     batch writer: the settings batch persists all submitted keys via
     `Config.set_keys`, so the saved values survive a restart.
   - Line 243 (Runtime settings intro): replace "applies changes hot, then
     persists them with `Config.set_key`" with: validates every field, persists
     the submitted changes as one batch with `Config.set_keys`, then mutates
     runtime state.
   - Lines 255-256: persistence failure answers `500 {"error":"conf write
     failed","code":"conf_write_failed"}` and leaves both the conf file
     (byte-identical) and the runtime fields unchanged.
   - Keep the table of JSON fields / conf keys unchanged.

**Verification** (docs, no Ruby tests):

```bash
grep -n "Config.set_keys" docs/ARCHITECTURE.md docs/CONFIGURATION.md   # both files reference it
grep -n "Config.set_key\b" docs/ARCHITECTURE.md docs/CONFIGURATION.md  # only intentional single-key mentions remain
grep -n "set_key" docs/ARCHITECTURE.md docs/CONFIGURATION.md           # review each match by eye
grep -rniE "gitea|grevire|netbird|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|10\.[0-9]+\.[0-9]+\.[0-9]+|cachyos|private (repo|repository|infra|host)" \
  CONTRIBUTING.md docs/ARCHITECTURE.md docs/CONFIGURATION.md docs/DEVELOPMENT.md docs/GETTING-STARTED.md docs/TESTING.md
# expected: empty output (exit 1)
git diff -- docs/ARCHITECTURE.md docs/CONFIGURATION.md
```

Also verify each updated statement against source lines: `config.rb:112`
(`set_key`), `config.rb:144-183` (`set_keys` batch staging + single tmp/rename),
`server.rb:1042-1053` (batch persist lambda calling `Config.set_keys`),
`router.rb` persist-before-mutate (around `:239-259`), `rack_support.rb:89-132`
(after 16-01). Report that this is a review-based docs task (no TDD, no test
claims).

**Acceptance criteria**:
- No remaining statement in `docs/ARCHITECTURE.md` or `docs/CONFIGURATION.md`
  says `/control/settings` persists per-key with `Config.set_key` or that it
  mutates runtime before persisting; both document the batch `Config.set_keys`
  contract and truthful failure semantics.
- `docs/ARCHITECTURE.md` documents the extensionless `.html` fallback and the
  `ArgumentError` (null byte / invalid UTF-8) rejection before containment, and
  symlink containment.
- Doctrine grep produces no output; public links unchanged (GitHub
  `brocasm/citri-server`).
- Only `docs/ARCHITECTURE.md` and `docs/CONFIGURATION.md` modified.

**Commit**:
`git add docs/ARCHITECTURE.md docs/CONFIGURATION.md && git commit -m "docs: reconcile settings batch and static route contracts"`

---

### Task 16-03 — R-69: reconcile test counts + suite terminology; doctrine sweep

- **id**: 16-03
- **type**: docs (review-based; non-TDD — no runtime behavior change)
- **requirements**: R-69
- **depends_on**: []
- **files_modified** (scope fence): `docs/TESTING.md`, `CONTRIBUTING.md`,
  `docs/DEVELOPMENT.md`

**Actions:**

1. `docs/TESTING.md`:
   - Line 21: `| Test files | \`test/*_test.rb\` (21 files) |` →
     `| Test files | \`test/*_test.rb\` (22 files) |`.
   - Line 57: `| Test files | \`frontend/test/*.test.js\` (17 files) |` →
     `| Test files | \`frontend/test/*.test.js\` (26 files) |`.
   - Line 119: `npm test          # node --test "test/*.test.js" — all 17 files`
     → `... — all 26 files`.
   - Leave all other content unchanged (commands, CI steps, harness docs were
     checked against `.gitea/workflows/ci.yml` and source: commands and
     `node-version: '22'` / `actions/setup-node@v4` are accurate; do not
     mention private infrastructure in public docs).
2. `CONTRIBUTING.md`:
   - Line 5: "keep both test suites green" → "keep all test suites green"
     (TESTING.md documents three suites: Ruby, frontend, release scripts).
3. `docs/DEVELOPMENT.md`:
   - Line 69: "Confirm the checkout works by running both test suites:" →
     "Confirm the checkout works by running the Ruby and frontend test suites:"
     (the two commands directly below).
4. `docs/GETTING-STARTED.md`: **verified read-only — no edit**. Check its
   commands, error strings (`invalid CITRI_PORT ...: must be an integer 1-65535
   (0 = ephemeral)`, `gem build aborted: lib/citri/dashboard/build/index.html is
   missing`), and public links exist and match source
   (`server.rb:907`, `citri-server.gemspec:9`, GitHub links). Do not edit it;
   report the verification in execution notes.

**Verification** (docs, no Ruby tests):

```bash
ls test/*_test.rb | wc -l          # expected: 22
ls frontend/test/*.test.js | wc -l # expected: 26
grep -n "21 files\|17 files" docs/TESTING.md CONTRIBUTING.md docs/DEVELOPMENT.md docs/GETTING-STARTED.md docs/ARCHITECTURE.md docs/CONFIGURATION.md
# expected: no output
grep -n "22 files\|26 files" docs/TESTING.md
# expected: lines 21 (22 files), 57 (26 files), 119 (all 26 files)
grep -n "both test suites" CONTRIBUTING.md docs/DEVELOPMENT.md
# expected: no output
grep -rniE "gitea|grevire|netbird|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|10\.[0-9]+\.[0-9]+\.[0-9]+|cachyos|private (repo|repository|infra|host)" \
  CONTRIBUTING.md docs/ARCHITECTURE.md docs/CONFIGURATION.md docs/DEVELOPMENT.md docs/GETTING-STARTED.md docs/TESTING.md
# expected: empty output (exit 1)
grep -rn "https://github.com/brocasm/citri-server" CONTRIBUTING.md docs/*.md
# expected: public links present in CONTRIBUTING, DEVELOPMENT, GETTING-STARTED
git diff -- docs/TESTING.md CONTRIBUTING.md docs/DEVELOPMENT.md docs/GETTING-STARTED.md
```

Report the doctrine sweep output and that `docs/GETTING-STARTED.md` required no
edit (non-TDD docs task; no test claims).

**Acceptance criteria**:
- `docs/TESTING.md` states 22 Ruby test files and 26 frontend test files at
  lines 21, 57 and 119.
- `CONTRIBUTING.md` and `docs/DEVELOPMENT.md` no longer say "both test suites".
- `docs/GETTING-STARTED.md` unchanged and verified consistent with source;
  doctrine grep clean across all six docs; no private-infrastructure or Gitea
  mention added anywhere.
- Only `docs/TESTING.md`, `CONTRIBUTING.md`, `docs/DEVELOPMENT.md` modified.

**Commit**:
`git add docs/TESTING.md CONTRIBUTING.md docs/DEVELOPMENT.md && git commit -m "docs: reconcile test counts and suite references"`

## <verification>

Execution order: 16-01 → 16-02 → 16-03 (serial; 16-02 documents 16-01's final
behavior). Each task commits atomically with the explicit pathspecs listed
above; never `git add -A`; never commit `.planning/` files (planner-only),
never touch `frontend/**`, `README.md` or `CHANGELOG.md`, never
push/PR/merge/tag/release.

1. RED evidence (16-01): run the `test/static_build_test.rb` and filtered
   `test/middleware_test.rb` Docker commands **before** the `rack_support.rb`
   change; record the failing test names and the observed
   `ArgumentError: invalid byte sequence in UTF-8`. A failure for the wrong
   reason (LoadError, typo, missing helper) is not RED — fix the test first.
   Report the characterization tests (extensionless, containment) honestly as
   passing pre-change (RED not observable for those).
2. GREEN evidence (16-01): same commands after the implementation change;
   `test/static_build_test.rb` 0 failures/0 errors; `test/middleware_test.rb`
   with the placeholder build index 0 failures/0 errors. Remove
   `lib/citri/dashboard/build` afterwards (`rm -rf`), verify `git status` clean
   of build artifacts.
3. Docs verification (16-02, 16-03): run the doctrine grep and factual greps
   above; record exact outputs. No Ruby test claims for docs tasks.
4. Full Ruby suite (final gate) via the Docker `rake test` command in
   "Verification environment"; note the missing-built-frontend caveat honestly
   if the real frontend build cannot be produced (placeholder not sufficient).
   Never claim an unrun test passed.
5. Static scope checks (git worktree):
   - `git diff --stat 2c09046` lists only:
     `lib/citri/dashboard/rack_support.rb`, `test/static_build_test.rb`,
     `test/middleware_test.rb`, `docs/ARCHITECTURE.md`,
     `docs/CONFIGURATION.md`, `docs/TESTING.md`, `CONTRIBUTING.md`,
     `docs/DEVELOPMENT.md` (plus `.planning/phases/16-static-route-docs/`
     artefacts).
   - `git diff 2c09046 -- lib/citri/dashboard/rack_support.rb` shows only the
     `monitor` begin/rescue restructure; `contained_in_build_root?` unchanged.
   - `git diff 2c09046 -- frontend/ README.md CHANGELOG.md` is empty.
   - `grep -n "Config.set_keys" lib/citri/dashboard/server.rb` shows the single
     batch call at `:1052`; docs reference it (16-02).
   - `git merge-tree --write-tree origin/main 2803262` still exits 0 (no PR
     #30 conflicts reintroduced; PR #30 untouched, no merge commit).
6. Dependency-install failure (rubygems timeout / no network / no IPv4 egress),
   missing Docker daemon, or missing Node/build for the full suite is a
   **blocker**: stop and report it; never run host Ruby; never claim green
   without observed output.

## <success_criteria>

1. `RackSupport::StaticBuild#monitor` returns the existing plain-text 404 for
   `ArgumentError` from path decoding (decoded null bytes **and** invalid UTF-8)
   and rejects those paths **before** `contained_in_build_root?`; extensionless
   paths still resolve to `#{decoded}.html` when present; traversal, dot-segment,
   dotfile and symlink escape remain 404 with no leak.
2. `test/static_build_test.rb` covers invalid-UTF-8 RED/GREEN at unit level
   (including containment-call ordering), extensionless resolution, explicit
   `.html`, real extensionless file, missing path, traversal and symlink
   containment; `test/middleware_test.rb` covers invalid UTF-8 end to end
   (404, no exception). Genuine RED observed in Docker `ruby:3.3` for 16-01;
   characterization locks reported honestly.
3. `docs/ARCHITECTURE.md` and `docs/CONFIGURATION.md` describe the Phase 15
   batch `Config.set_keys` persistence (persist-before-mutate, truthful 500
   leaving conf byte-identical + runtime unchanged) and the static route
   extensionless/null-byte/invalid-UTF-8 guard + symlink containment.
4. `docs/TESTING.md` counts match HEAD (22 Ruby test files, 26 frontend test
   files); `CONTRIBUTING.md` and `docs/DEVELOPMENT.md` no longer say "both test
   suites"; `docs/GETTING-STARTED.md` verified consistent, unchanged.
5. Doctrine sweep clean across all six docs: no Gitea/private-infra mentions;
   public links point to `https://github.com/brocasm/citri-server`.
6. Scope fences respected: only the eight listed files change; PR #30 not
   merged/reconciled; no auto-update, frontend, README, CHANGELOG,
   deploy/push/PR/merge/tag/release changes; commits use explicit pathspecs.
7. Final message reports: the correction that F8 already landed via
   `7d664de` (plus the remaining invalid-UTF-8 gap fixed here) and that the six
   doc add/add conflicts no longer reproduce (`git merge-tree` exit 0), and
   honest verification results (with any full-suite build caveat).

## Ponytail scope notes (deliberately skipped)

- No from-scratch rewrite of `rack_support.rb`'s static serving: extensionless
  `.html` resolution, dot-segment defense and symlink containment already exist
  at HEAD (`7d664de`); only the `ArgumentError` rescue ordering/coverage gap is
  fixed (smallest change that satisfies R-68).
- No PR #30 merge, rebase, cherry-pick or 107-file reconciliation; PR #30's
  `rack_support.rb` was only compared read-only (`git diff HEAD 2803262` empty)
  and its branch stays unmerged for the PO.
- No 400/Bad Request contract for malformed percent-encoding: reuse the existing
  plain-text 404 `not_found` response (consistent with current null-byte
  handling; no new error page or JSON shape).
- No new middleware/proxy behavior or tests for `Proxy`: both delegate to the
  same `RackSupport::StaticBuild#monitor`, covered by the unit tests.
- No `Config.set_key` removal/deprecation or config refactor: keep the single-key
  API documented and untouched.
- No regeneration of the six docs with `gsd-doc-writer` (preserve the existing
  `<!-- generated-by: gsd-doc-writer -->` headers and structure); only targeted
  factual corrections. No README edit (outside the CONTEXT six-doc list).
- No CHANGELOG.md entry: outside the CONTEXT expected-files list; flag for the
  PO/PM in the execution summary if a changelog entry is required separately.
- No auto-update work (issue #27 PO-gated), no frontend changes or frontend
  tests, no deploy/live verification/push/PR/merge/tag/release.
- No full SvelteKit dashboard build for the targeted gate: `test/static_build_test.rb`
  is build-tree-free; `test/middleware_test.rb` uses a placeholder
  `lib/citri/dashboard/build/index.html` only while running and removes it
  after; full-suite missing-build caveat reported honestly if applicable.
