---
phase: 15-settings-atomicity
plan: 15-01
type: plan
wave: 1
depends_on: []
files_modified:
  - lib/citri/dashboard/config.rb
  - test/config_test.rb
autonomous: true
requirements: [R-66, R-67]
---

# Phase 15 — Settings batch atomicity : PLAN

Worktree: `/root/workspace/citri-project/citri-dashboard/.worktrees/phase15-settings`
Branch: `feat/phase15-settings` (base `ad2435759639151faf4babc770af177a149d63a9` on `dev`).
Sources of truth: `15-CONTEXT.md`, `AGENTS.md`, current source at HEAD.

This plan writes **no production code itself**. It locks the exact file-level
changes, behavior contracts, RED/GREEN tests and commands so an execution child
can implement without asking questions.

Frontmatter `files_modified` is narrowed to Task 15-01's scope fence only; it
does not authorize edits outside that task. Task 15-02 and Task 15-03 are
authorized only for the per-task `files_modified` fences listed in their own
sections below (`lib/citri/dashboard/server.rb` + `test/server_test.rb` for
15-02; `test/router_test.rb` for 15-03).

## Requirements traceability

The frontmatter `requirements` IDs are defined against the 15-CONTEXT.md
"Scope (locked)" bullets:

| ID | Requirement (15-CONTEXT.md locked scope) | Tasks |
|----|------------------------------------------|-------|
| R-66 | Batch write path — either (a) stage all keys then commit atomically (single tmp + rename for the whole batch), or (b) explicit reconciliation with a truthful error contract only if (a) is blocked by the `Config` API shape. Prefer (a). | 15-01 (`Config.set_keys` single-tmp batch writer), 15-02 (server persist lambda uses one batch call), 15-03 (router delegates the 3-field batch in one call — contract lock) |
| R-67 | Tests — multi-key failure leaves no partial file and unchanged runtime state; single-key atomicity preserved for the controls path; the loop-guard 3-field PUT covered end to end. | 15-01 (batch write / rename-count / failure-leaves-file-byte-identical / `set_key` unchanged), 15-02 (end-to-end 3-field PUT happy + mid-batch failure leaves file and runtime untouched), 15-03 (router single-callback + error-shape contract lock) |

## <objective>

Make `/control/settings` PUT persistence atomic for the whole submitted batch
instead of per key:

1. **Batch writer in `Config`** (R-66, option (a)). Add
   `Config.set_keys(path, updates)`: validate every key, stage every
   replacement/insertion in memory over one UTF-8 read of the conf, then write
   one tmp file and rename it once over `path`. Any failure raises
   `Config::Error` and leaves the target file byte-identical (tmp removed in
   `ensure`). `Config.set_key` is left untouched (single-key semantics stay).
2. **Server persist lambda** (R-66). `Server.build_router`'s inline `persist`
   lambda collects the submitted changes into an ordered array of
   `[key, value]` pairs and calls `Config.set_keys(conf_path, updates)` once
   instead of six sequential `Config.set_key` calls. The router already calls
   `@settings_persist.call(changes)` once before mutating runtime state
   (`lib/citri/router.rb:239-248`), so the `500 conf_write_failed` contract
   becomes truthful: on any batch failure neither the conf file nor runtime
   state changed.
3. **Tests** (R-67): batch writer happy path + single-rename count + failure
   leaves conf byte-identical and no tmp files; server end-to-end 3-field
   loop-guard PUT happy path, mixed multi-key single-rewrite, and simulated
   mid-batch failure (second `File.rename` fails) leaves no partial file and
   unchanged runtime; router contract lock that the 3-field PUT is delegated as
   one changes hash with exact `500 conf_write_failed` shape.
4. TDD for every task: RED first when RED is genuinely observable, honest
   characterization notes when it is not.

Non-goals (scope fences, must remain untouched): no changes to
`Config.set_key` single-key semantics (still used/tests unchanged; controls
path), no settings UI changes, no new endpoints, no changes to
`lib/citri/router.rb` (its call/persist-before-mutate/500 contract is already
correct), no docs/CHANGELOG edits (outside the CONTEXT expected-files list),
no deploy/live verification/push/PR/merge/tag/release.

## Source re-verification against HEAD (`ad24357`)

Audit claims were re-checked against current source. The Phase 13/14 work is
already merged into this branch.

| Audit claim | Status at HEAD | Evidence |
|-------------|----------------|----------|
| "`Server#persist_settings` calls `Config.set_key` sequentially for each submitted key" | **Behavior holds; method name is stale** — there is no `persist_settings` method. The batch write is the inline `persist` lambda inside `Server.build_router`. | `lib/citri/dashboard/server.rb:1041-1054` (`persist = if conf_path ->(changes) { ... }`), sequential calls at `:1047-1052`. `grep -n "persist_settings" lib test` returns nothing. |
| "`Config.set_key` is atomic per key (tmp file + rename)" | **Still holds** | `lib/citri/dashboard/config.rb:112-136`: builds whole body in memory (one key), `File.write(tmp, ...)` at `:130`, `File.rename(tmp, path)` at `:131`, tmp deleted in `ensure` `:134-136`; `rescue SystemCallError, IOError` → `Config::Error` `:132-133`. |
| "The batch is not atomic: a later key failure leaves earlier keys written; runtime state unchanged; response `500 {"error":"conf_write_failed"}`" | **Still holds** | `lib/citri/router.rb:239-248`: `@settings_persist.call(changes)` (`:243`) runs once before any `@busy_strict`/`@auto_switch`/`@default_engine`/`@loop_guard_*` assignment (`:249-259`); `rescue StandardError` returns `json(500, { error: 'conf write failed', code: 'conf_write_failed' })` (`:244-247`). On the server side each `set_key` call renames its own tmp (`server.rb:1047-1052`), so a failure on call N leaves calls 1..N-1 persisted. |
| "The loop-guard settings form saves three fields in a single PUT" | **Still holds** | `frontend/src/lib/settings.js:43-47` sends `{ loop_guard_enabled, loop_guard_threshold, loop_guard_similarity }` in one PUT body; `lib/citri/router.rb:212-214` maps all three into `changes` (validated at `:201-211`); UI untouched (non-goal). |
| "Existing coverage: `config_test.rb` covers single-key writer only; router tests inject a whole-callback failure; no test asserts partial-batch failure semantics" | **Still holds** | Single-key tests `test/config_test.rb:328-384`; callback-failure tests `test/router_test.rb:752-764` (`test_control_settings_put_persist_failure_leaves_all_state_unchanged`), `:789-795`, `:807-815`; `test/server_test.rb:186-195` calls `persist.call(...)` directly on the happy path only; no test stubs a mid-batch write failure or counts file rewrites. |

No audit claim is dropped; all remain and are addressed. Only the stale method
name (`Server#persist_settings` → inline `persist` lambda in
`Server.build_router`) is corrected in this plan.

## Locked design decisions (do not re-open)

- **R-66 option (a) is chosen — batch staging + single tmp/rename.**
  Rationale: `Config` is a plain module of static methods; `set_key` already
  builds the whole file body in memory and commits it with one tmp write +
  rename. Generalizing that to N keys is a purely additive method
  (`Config.set_keys`) — nothing in the `Config` API shape blocks (a). Option
  (b) (reconciliation reporting written keys) is rejected: it would require a
  new error payload contract in the router, leak partial-write semantics to the
  client, and leave the conf disagreeing with runtime on failure. Under (a),
  the existing `500 { error: 'conf write failed', code: 'conf_write_failed' }`
  contract stays unchanged and becomes honest (nothing written, nothing
  mutated).
- **`Config.set_keys(path, updates)` contract** (`lib/citri/dashboard/config.rb`,
  added after `set_key`; `set_key` stays byte-identical):
  - Signature: `def self.set_keys(path, updates)`; `updates` is an ordered
    `Array` of `[key, value]` pairs (Ruby arrays, e.g.
    `[['CITRI_BUSY_STRICT', 'true'], ['CITRI_LOOP_GUARD_THRESHOLD', '42']]`).
  - Guards before any file access beyond validation: every `key` must be in
    `KEYS + OPTIONAL`, else raise
    `Config::Error, "cannot write unknown key #{key} (allowed: ...)"` (same
    message shape as `set_key`); `File.file?(path)` must hold, else raise
    `Config::Error, "cannot write #{path} - missing conf (run: citri-server install)"`.
    A raise leaves the conf untouched.
  - Empty `updates` (`[]`): return `nil` immediately — no read, no tmp, no
    rename, no error (even if `path` is missing? **No**: keep the two guards
    above first, then `return nil if updates.empty?` — validation still runs so
    a bogus call is not silently accepted; router never calls persist with an
    empty changes hash anyway).
  - Staging: read `File.readlines(path, mode: 'r:UTF-8')` once; `body` is a
    mutable copy of the lines. For each `[key, value]` pair in order:
    `line = "#{key}='#{value}'\n"` (value interpolated as-is, matching
    `set_key`; server always passes strings). Replace every line matching
    `/\A#{key}=/` in `body` with `line` (in place, preserving position); if no
    line matched, remember the pair in a `missing` list. After all pairs,
    append each missing pair's line in pair order immediately after the last
    key line: `insert_at = body.rindex { |l| l.match?(/\A[A-Z][A-Z0-9_]*=/) }.to_i + 1`,
    then insert missing lines at `insert_at`, `insert_at + 1`, … (so multiple
    missing keys appear consecutively in the given order, matching `set_key`'s
    insertion point rule; `nil.to_i == 0` keeps parity when no key line exists).
    Other lines are never reordered or re-quoted.
  - Commit: `tmp = "#{path}.#{Process.pid}.tmp"`; `File.write(tmp, body.join, mode: 'w:UTF-8')`
    once; `File.rename(tmp, path)` once.
  - Failure handling: `rescue SystemCallError, IOError => e` → raise
    `Config::Error, "cannot write #{path}: #{e.message}"`; `ensure` deletes
    `tmp` if it still exists. Because the target is only touched by the single
    `File.rename`, a failure in `File.write` or `File.rename` leaves `path`
    byte-identical.
- **`set_key` unchanged.** Do not rewrite `set_key` to delegate to
  `set_keys`; its single-key semantics and existing tests (`config_test.rb:328-384`)
  must stay valid without edits. Minor staging-duplication between the two
  methods is accepted (see Ponytail notes).
- **Server persist lambda** (`lib/citri/dashboard/server.rb:1041-1054`):
  replace the six sequential `Config.set_key` calls (and the stale `# ponytail:
  ... not per batch` comment `:1043-1046`) with an ordered `updates` array
  built in the same key order and `Config.set_keys(conf_path, updates)`:
  `CITRI_BUSY_STRICT` (`'true'`/`'false'`), `CITRI_AUTO_SWITCH`
  (`'true'`/`'false'`), `CITRI_AUTOUP_BACKENDS` (`changes[:default_engine]`),
  `CITRI_LOOP_GUARD_ENABLED` (`'true'`/`'false'`),
  `CITRI_LOOP_GUARD_THRESHOLD` (`.to_s`), `CITRI_LOOP_GUARD_SIMILARITY`
  (`.to_s`) — each appended only `if changes.key?(...)`, exactly as today. Add
  a one-line comment: batch is staged and committed with a single tmp+rename,
  so a failure leaves the conf and runtime unchanged. No other `server.rb`
  change.
- **Router untouched.** `lib/citri/router.rb` already validates all fields
  before any write (`:181-238`), calls `@settings_persist.call(changes)` once
  (`:243`), maps any exception to `500 { error: 'conf write failed', code:
  'conf_write_failed' }` (`:244-247`) and only then mutates runtime state
  (`:249-259`). No new error payload, no new endpoint, no validation change.
- **`File.stub` mechanics (verified in Docker `ruby:3.3` with minitest 5.25.5).**
  `Object#stub` is available from `minitest/autorun` (no extra require needed).
  Capture the real method first, else the stub recurses:
  ```ruby
  original = File.method(:rename)
  calls = 0
  File.stub(:rename, lambda { |src, dst|
    calls += 1
    raise Errno::ENOSPC, 'simulated write failure' if calls >= 2
    original.call(src, dst)
  }) do
    # ... call code under test ...
  end
  ```
  `Errno::ENOSPC` is a `SystemCallError`, so `Config.set_keys`/`set_key` map it
  to `Config::Error` and the router maps that to the 500 JSON.
- **Scope fences**: only `lib/citri/dashboard/config.rb`,
  `lib/citri/dashboard/server.rb`, `test/config_test.rb`,
  `test/server_test.rb`, `test/router_test.rb` change. `frontend/**` untouched
  (no frontend test run required).

## Verification environment (mandatory)

- No Ruby on this host. Ruby tests run **only** inside Docker `ruby:3.3`.
- Dependency-install failure (rubygems timeout / no network / no IPv4 egress),
  missing Docker daemon, or a container error is a **blocker**: stop, report it,
  never fall back to host Ruby, never claim a test passed without observed
  output.
- Baseline observed by the planner at HEAD (`ad24357`):
  `test/config_test.rb` → `25 runs, 172 assertions, 0 failures, 0 errors`
  via the primary command below (Docker `ruby:3.3`, `minitest:5.25.5`).
- Primary commands (mirror Phase 13/14: `gem install` only, no bundler, so the
  gemspec is not evaluated):

```bash
# Config batch writer tests (15-01)
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase15-settings:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/config_test.rb"

# Server persist / end-to-end settings tests (15-02)
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase15-settings:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/server_test.rb"

# Router settings contract tests (15-03)
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase15-settings:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/router_test.rb"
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
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase15-settings:/w \
  -w /w ruby:3.3 bash -lc \
  "bundle install --quiet && bundle exec ruby -Ilib -Itest test/config_test.rb"
rm -rf lib/citri/dashboard/build
```

- Full Ruby suite (final gate):

```bash
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase15-settings:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

  Note: `rake test` includes `test/dashboard_build_test.rb` and related tests
  that require the real built dashboard at `lib/citri/dashboard/build`
  (gitignored, absent here). A placeholder `index.html` is **not** sufficient
  for the full suite. If the frontend build is unavailable in the container,
  run the full suite, confirm any failures are only the known missing-build
  tests, and report that honestly as an environment blocker — never claim a
  green full suite without observed output. At minimum all three targeted files
  above must be fully green.
- Frontend tests: not required (no frontend files are touched). If a frontend
  file were touched, the scope fence is violated — revert and report.
- Executor must commit each task atomically with explicit pathspecs inside the
  worktree, and must not commit `.planning/` files (planner-only).

## <tasks>

### Task 15-01 — `Config.set_keys` atomic multi-key batch writer

- **id**: 15-01
- **type**: tdd
- **requirements**: R-66, R-67 (config-level atomicity + single-key preservation)
- **files_modified** (scope fence): `lib/citri/dashboard/config.rb`,
  `test/config_test.rb`

**RED (tests first, in `test/config_test.rb`, class `ConfigReaderTest`):**

Add after `test_set_key_refuses_cleanly_when_the_conf_cannot_be_written`:

1. `test_set_keys_replaces_and_inserts_multiple_keys_in_one_batch`:
   - `conf = write_conf(full_conf + "CITRI_LOOP_GUARD_THRESHOLD='15'\n")`
   - `Citri::Dashboard::Config.set_keys(conf, [['CITRI_BUSY_STRICT', 'true'], ['CITRI_LOOP_GUARD_ENABLED', 'false'], ['CITRI_LOOP_GUARD_THRESHOLD', '42'], ['CITRI_LOOP_GUARD_SIMILARITY', '0.95']])`
   - Assert `Config.load(conf)` values: `'true'`, `'false'`, `'42'`, `'0.95'`.
   - Assert `CITRI_LOOP_GUARD_THRESHOLD` replaced in place (exactly one line, same index as before, `CITRI_LOOP_GUARD_THRESHOLD='42'`), `CITRI_BUSY_STRICT` inserted once, and other lines (`CITRI_USER`, `CITRI_DIR`, …) unchanged/not reordered.
   - Assert `Dir.glob(File.join(@dir, '*.tmp*'))` empty.
   - RED on current code: `NoMethodError` (`Config.set_keys` does not exist).
2. `test_set_keys_commits_all_keys_with_a_single_rename`:
   - `conf = write_conf(full_conf)`
   - Capture `original = File.method(:rename)`, `renames = []`;
     `File.stub(:rename, lambda { |src, dst| renames << [src, dst]; original.call(src, dst) }) { Config.set_keys(conf, [['CITRI_BUSY_STRICT', 'true'], ['CITRI_AUTO_SWITCH', 'true'], ['CITRI_LOOP_GUARD_ENABLED', 'false'], ['CITRI_LOOP_GUARD_THRESHOLD', '42']]) }`
   - Assert `renames.size == 1` (whole batch committed by one tmp+rename), all four values load, `Dir.glob(File.join(@dir, '*.tmp*'))` empty.
   - RED on current code: `NoMethodError`.
3. `test_set_keys_write_or_rename_failure_leaves_conf_byte_identical_and_no_tmp`:
   - `conf = write_conf(full_conf + "CITRI_LOOP_GUARD_THRESHOLD='15'\n")`; `original_body = File.read(conf)`.
   - Loop `%i[write rename]`: for `:write` stub `File.write` to raise `Errno::ENOSPC, 'No space left on device'`; for `:rename` stub `File.rename` to raise the same. In each case:
     `err = assert_raises(Citri::Dashboard::Config::Error) { Config.set_keys(conf, [['CITRI_BUSY_STRICT', 'true'], ['CITRI_LOOP_GUARD_THRESHOLD', '42']]) }`
     `assert_match(/cannot write/, err.message)`;
     `assert_equal original_body, File.read(conf)` (no key applied — not even the first);
     `assert_empty Dir.glob(File.join(@dir, '*.tmp*'))` (tmp cleaned up in `ensure`).
   - RED on current code: `NoMethodError`.
4. `test_set_keys_refuses_unknown_key_missing_conf_and_empty_batch`:
   - Unknown key: `assert_raises(Config::Error) { Config.set_keys(conf, [['CITRI_BUSY_STRICT', 'true'], ['CITRI_NOPE', 'x']]) }`, `/unknown key CITRI_NOPE/`; file byte-identical; no tmp. (Validation happens before any write for the WHOLE batch: the valid first pair must NOT be applied.)
   - Missing conf: `set_keys(File.join(@dir, 'no-dir', 'server.conf'), [['CITRI_BUSY_STRICT', 'true']])` raises `Config::Error` matching `/cannot write|missing/i`; no tmp.
   - Empty batch: `assert_nil Config.set_keys(conf, [])`; file byte-identical; count renames with the `File.stub(:rename, ...)` pattern and assert `0`.
   - RED on current code: `NoMethodError`.
5. `test_set_key_single_key_uses_one_rename_and_leaves_other_keys_untouched`
   (**characterization / contract lock — RED not observable**, passes on
   unmodified code):
   - `conf = write_conf(full_conf + "CITRI_BUSY_STRICT='false'\nCITRI_AUTO_SWITCH=''\n")`;
     `before = File.read(conf)`.
   - Count renames around `Config.set_key(conf, 'CITRI_BUSY_STRICT', 'true')`;
     assert `renames.size == 1`; `Config.load(conf)['CITRI_BUSY_STRICT'] == 'true'`;
     `CITRI_AUTO_SWITCH=''` line still present; `CITRI_DIR` line unchanged.
   - Records the R-67 "single-key atomicity preserved for the controls path"
     guard: `set_key` is not modified by this phase. Report honestly in GREEN
     notes that this test also passed pre-change (not a RED signal).

**GREEN (implementation, `lib/citri/dashboard/config.rb`):**

Add `Config.set_keys(path, updates)` immediately after `set_key` per the locked
contract ("Locked design decisions" above):

1. Validate each pair's key against `KEYS + OPTIONAL` (raise `Config::Error`
   with the `set_key` message shape), then `File.file?(path)` (raise the
   `set_key` missing-conf message), then `return nil if updates.empty?`.
2. Read `body = File.readlines(path, mode: 'r:UTF-8')` (mutable copy via
   `.dup` or map).
3. Apply each `[key, value]` in order: replace all lines matching
   `/\A#{key}=/` in place with `"#{key}='#{value}'\n"`; collect unmatched
   pairs in a `missing` array.
4. Insert missing lines consecutively after the last key line
   (`body.rindex { |l| l.match?(/\A[A-Z][A-Z0-9_]*=/) }.to_i + 1`).
5. `tmp = "#{path}.#{Process.pid}.tmp"`; single `File.write(tmp, body.join, mode: 'w:UTF-8')`; single `File.rename(tmp, path)`.
6. `rescue SystemCallError, IOError => e` → `raise Error, "cannot write #{path}: #{e.message}"`;
   `ensure File.delete(tmp) if tmp && File.exist?(tmp)`.
7. Do **not** touch `set_key` or its comment block (`:105-136`).
8. Add a short comment above `set_keys` stating: batch write — all keys staged
   in memory, single tmp+rename, failure raises `Config::Error` and leaves the
   conf untouched.

**Verify**: run `test/config_test.rb` in Docker before the change (RED: new
batch tests fail with `NoMethodError` / `Config.set_keys` undefined; existing
25 tests still pass) and after implementation (GREEN: all tests 0 failures,
including the pre-existing single-key tests unchanged). Do not modify
`Config.set_key`.

**Acceptance criteria**:
- `Config.set_keys` applies N pairs with one `File.write` + one `File.rename`;
  replacements stay in place, missing keys inserted consecutively after the
  last key line in pair order.
- Any validation error, write error or rename error raises `Config::Error` and
  leaves the conf byte-identical with no leftover tmp file.
- `Config.set_key` and its existing tests are unchanged and green.

**Commit**:
`git add lib/citri/dashboard/config.rb test/config_test.rb && git commit -m "feat(config): add atomic multi-key batch writer"`

---

### Task 15-02 — Server persist lambda uses one batch write; end-to-end 3-field PUT

- **id**: 15-02
- **type**: tdd
- **requirements**: R-66, R-67 (multi-key failure = no partial file + unchanged
  runtime; loop-guard 3-field PUT end to end)
- **depends_on**: 15-01
- **files_modified** (scope fence): `lib/citri/dashboard/server.rb`,
  `test/server_test.rb`

**RED (tests first, in `test/server_test.rb`, class `BuildRouterDefaultEngineTest`):**

The class already defines `build_router_app`, `env_for`, `get_settings`, and
`@router_conf` (`test/server_test.rb:99-222`). Add:

1. `test_build_router_put_multi_key_batch_rewrites_conf_once`:
   - `app = build_router_app`; `before = File.read(@router_conf)`.
   - Count renames with the captured-method stub pattern around the PUT:
     `original = File.method(:rename); renames = []`
     `File.stub(:rename, lambda { |src, dst| renames << dst; original.call(src, dst) }) do ... end`
   - Inside the stub: PUT `/control/settings` with
     `body: JSON.generate(busy_strict: true, loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95)`;
     assert `status == 200`.
   - After the stub: `assert_equal 1, renames.size` (whole batch committed in
     one rewrite, previously 4 renames); `conf = Config.load(@router_conf)`
     has `'true'`, `'false'`, `'42'`, `'0.95'`; `refute conf.key?('CITRI_AUTO_SWITCH')`
     (unsubmitted key still not written); conf differs from `before`.
   - RED on current code: four sequential `set_key` calls → `renames.size == 4`.
2. `test_build_router_put_loop_guard_three_fields_end_to_end`:
   - `app = build_router_app` (defaults: enabled true, threshold 15,
     similarity 0.9).
   - PUT `/control/settings` with `JSON.generate(loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95)`.
   - Assert `status == 200`; response JSON has `loop_guard_enabled == false`,
     `loop_guard_threshold == 42`, `loop_guard_similarity == 0.95`; a follow-up
     `get_settings(app)` reflects all three; `Config.load(@router_conf)` has
     `'false'`, `'42'`, `'0.95'` for the three `CITRI_LOOP_GUARD_*` keys and
     still the original `CITRI_AUTOUP_BACKENDS='qwen4,muse'`.
   - **RED status: characterization / contract lock** — passes on unmodified
     code (happy path already wrote all three keys sequentially). Report
     honestly in RED notes; it is NOT a required RED signal. The RED evidence
     for R-66/R-67 comes from tests 1 and 3.
3. `test_build_router_put_three_field_failure_leaves_conf_and_runtime_unchanged`:
   - `app = build_router_app`; `before = File.read(@router_conf)`;
     `before_settings = get_settings(app)`.
   - Stub `File.rename` to fail on its **second** call (`calls >= 2` →
     `raise Errno::ENOSPC, 'simulated mid-batch failure'`, otherwise delegate to
     the captured original). Inside the stub:
     PUT `/control/settings` with the three loop-guard fields
     (`false`, `42`, `0.95`).
     Assert `status == 500`; body parses to
     `{ 'error' => 'conf write failed', 'code' => 'conf_write_failed' }`.
   - After the stub:
     - `assert_equal before, File.read(@router_conf)` — **no partial file**
       (no loop-guard key written at all). RED on current code: the first
       `set_key` (`CITRI_LOOP_GUARD_ENABLED='false'`) succeeded and was renamed
       (rename call 1), the second failed → file contains the enabled change
       while runtime is unchanged → assertion fails.
     - `assert_empty Dir.glob(File.join(@dir, '*.tmp*'))` (tmp cleaned up).
     - `assert_equal before_settings, get_settings(app)` — runtime unchanged
       for all three fields (and everything else).
   - This is the primary genuine RED test for R-66/R-67 at server level.

Existing tests that must stay green unchanged:
`test_build_router_boot_default_engine_is_first_autoup_entry`,
`test_build_router_put_default_engine_persists_only_autoup_key`,
`test_build_router_put_default_engine_null_clears_conf`,
`test_build_router_persist_writes_loop_guard_keys`,
`test_build_router_reads_loop_guard_conf_with_defaults`,
`test_build_router_put_toggle_only_keeps_autoup_backends`.

**GREEN (implementation, `lib/citri/dashboard/server.rb`):**

In `Server.build_router`, replace the `persist` lambda body
(`lib/citri/dashboard/server.rb:1042-1053`):

1. Remove the `# ponytail: Config.set_key is atomic per key, not per batch ...`
   comment block (`:1043-1046`).
2. Build `updates = []` and append pairs in this exact order, each behind the
   same `if changes.key?(...)` guard:
   - `['CITRI_BUSY_STRICT', changes[:busy_strict] ? 'true' : 'false']`
   - `['CITRI_AUTO_SWITCH', changes[:auto_switch] ? 'true' : 'false']`
   - `['CITRI_AUTOUP_BACKENDS', changes[:default_engine]]`
   - `['CITRI_LOOP_GUARD_ENABLED', changes[:loop_guard_enabled] ? 'true' : 'false']`
   - `['CITRI_LOOP_GUARD_THRESHOLD', changes[:loop_guard_threshold].to_s]`
   - `['CITRI_LOOP_GUARD_SIMILARITY', changes[:loop_guard_similarity].to_s]`
3. Call `Config.set_keys(conf_path, updates)` once.
4. Add a one-line comment: whole batch staged and committed with a single
   tmp+rename, so a failure leaves the conf and runtime state untouched.
5. No other change in `server.rb` (no router changes; `settings_persist`
   wiring, timeouts, daemon untouched).

**Verify**: run `test/server_test.rb` in Docker before the change (RED: test 1
`renames.size` 4 vs 1 and test 3 partial-file assertion fail; existing tests
pass), then after implementation (GREEN: `test/server_test.rb` 0 failures; also
re-run `test/config_test.rb` to confirm 15-01 stays green).

**Acceptance criteria**:
- `build_router`'s persist lambda performs exactly one `Config.set_keys` call
  per PUT changes hash; a multi-key PUT rewrites the conf once (one rename).
- A simulated mid-batch failure (second rename would have been the failure
  point in the old code) leaves `server.conf` byte-identical, no tmp leftovers,
  response `500 { error: 'conf write failed', code: 'conf_write_failed' }`, and
  every runtime field unchanged.
- The loop-guard 3-field PUT is covered end to end through the real router app
  and real conf file (happy path + failure path).
- Unsubmitted keys are still never written.

**Commit**:
`git add lib/citri/dashboard/server.rb test/server_test.rb && git commit -m "fix(server): persist settings batch atomically"`

---

### Task 15-03 — Router contract lock for the 3-field loop-guard PUT

- **id**: 15-03
- **type**: characterization (test-only; no production change)
- **requirements**: R-67 (loop-guard 3-field PUT covered through the router's
  delegate contract; R-66 truthful error contract)
- **depends_on**: 15-02
- **files_modified** (scope fence): `test/router_test.rb`

**Rationale**: `lib/citri/router.rb` is already correct — it validates all
fields, calls `@settings_persist.call(changes)` once, maps any exception to
`500 { error: 'conf write failed', code: 'conf_write_failed' }`, and mutates
runtime only after the call returns (`:181-259`). This task adds explicit
contract locks so the router's single-callback + error-shape promises are
pinned while the persist implementation moves to batch atomicity. **RED is not
observable** (all assertions pass on unmodified code); report this honestly in
the execution notes.

**Action (tests only, in `test/router_test.rb`, HF14 settings section after
`test_control_settings_loop_guard_round_trip_validation_and_persistence`):**

1. Add `test_control_settings_put_loop_guard_three_fields_persists_in_one_call`:
   - **Expected overlap**: this test deliberately duplicates the assertions
     of the existing `test_control_settings_loop_guard_round_trip_validation_and_persistence`
     (`test/router_test.rb:766-787`, which already asserts `persisted.length == 1`
     at `:786` and the exact changes hash at `:776`). This is an intentional
     contract lock, not a copy-paste error — do NOT delete or merge the
     existing test.
   - `persisted = []`; `server = build_server(settings_persist: ->(changes) { persisted << changes })`.
   - PUT `/control/settings` with
     `JSON.generate(loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95)`.
   - Assert `status == 200`; `persisted.length == 1` (single callback for the
     whole batch — this is what makes server-side batch atomicity meaningful);
     `persisted.first == { loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95 }`;
     GET reflects `false / 42 / 0.95`.
2. Strengthen existing
   `test_control_settings_loop_guard_persistence_failure_does_not_mutate`
   (`test/router_test.rb:789-795`):
   - Make the injected persist lambda raise
     `Citri::Dashboard::Config::Error, 'read-only'` (mirrors the real writer
     refusal after the batch change).
   - Assert `status == 500` and body equals
     `{ 'error' => 'conf write failed', 'code' => 'conf_write_failed' }`.
   - Keep/strengthen GET assertions: `loop_guard_enabled == true`,
     `loop_guard_threshold == 15`, `loop_guard_similarity == 0.9` (all three
     unchanged; previously only threshold was checked).
   - No change to `test_control_settings_put_persist_failure_leaves_all_state_unchanged`
     (`:752-764`) or `test_control_settings_persistence_refusal_maps_to_500`
     (`:807-815`); their exact-hash assertions already cover the error shape.

**GREEN**: nothing to implement in `lib/`. `git diff lib/citri/router.rb` must
be empty. The task passes as soon as the two test changes are in.

**Verify**: run `test/router_test.rb` in Docker (0 failures; all existing
settings tests green, including exact error-shape tests). Record in notes that
RED was not observable (characterization task, Phase 13/14 precedent).

**Acceptance criteria**:
- Router passes the three loop-guard fields to `settings_persist` in exactly
  one call, with the exact changes hash.
- Persistence refusal returns the exact `500 { error: 'conf write failed', code:
  'conf_write_failed' }` body and leaves all three loop-guard runtime fields
  unchanged.
- No production change in this task; `lib/citri/router.rb` diff empty.

**Commit**:
`git add test/router_test.rb && git commit -m "test(router): lock loop-guard batch settings contract"`

## <verification>

Execution order: 15-01 → 15-02 → 15-03 (serial). Each task commits atomically
with the explicit pathspecs listed above; never `git add -A`; never commit
`.planning/` files (planner-only), never touch `frontend/**` files, never
push/PR/merge/tag/release.

1. RED evidence: for each `type: tdd` task run the Docker command before the
   implementation change and record the failing test names/assertions. A test
   failing for the wrong reason (LoadError, typo, missing helper) is not RED;
   fix the test first.
   - 15-01 RED: genuine (`NoMethodError` for `Config.set_keys` in tests 1-4);
     test 5 (`set_key` single-rename) is explicitly **characterization** (passes
     pre-change) — record it honestly, do not block on it as a RED signal.
   - 15-02 RED: genuine for test 1 (`renames.size == 4` before vs 1 after) and
     test 3 (conf file partially written before vs byte-identical after); test 2
     (3-field happy path) is explicitly **characterization** (passes pre-change).
   - 15-03: explicitly **characterization** (no production change, RED not
     observable).
2. GREEN evidence per task: same command, 0 failures. After 15-02 re-run
   `test/config_test.rb`; after 15-03 re-run `test/server_test.rb` too.
3. Full Ruby suite (final gate) via the Docker `rake test` command in
   "Verification environment"; note the missing-built-frontend caveat honestly
   if the build tree cannot be produced. Never claim an unrun test passed.
4. Static scope checks (git worktree):
   - `git diff --stat ad24357` lists only:
     `lib/citri/dashboard/config.rb`, `lib/citri/dashboard/server.rb`,
     `test/config_test.rb`, `test/server_test.rb`, `test/router_test.rb`
     (plus `.planning/phases/15-settings-atomicity/` artefacts).
   - `grep -n "def self.set_keys\|File.rename" lib/citri/dashboard/config.rb`
     shows the new batch method and its single rename; `set_key` unchanged
     (`git diff ad24357 -- lib/citri/dashboard/config.rb` shows only additions
     around `set_key`'s end).
   - `grep -n "Config.set_key" lib/citri/dashboard/server.rb` returns nothing
     (all six sequential calls replaced by `Config.set_keys`).
   - `grep -n "Config.set_keys" lib/citri/dashboard/server.rb` shows exactly
     one call in the `persist` lambda.
   - `git diff ad24357 -- lib/citri/router.rb frontend/` is empty.
   - `grep -n "ponytail" lib/citri/dashboard/server.rb` no longer matches the
     per-key atomicity comment at the old `:1043-1046`.
5. Dependency-install failure (rubygems timeout / no network / no IPv4 egress),
   missing Docker daemon, or missing Node/build for the full suite is a
   **blocker**: stop and report it; never run host Ruby; never claim green
   without observed output.

## <success_criteria>

1. `Config.set_keys(path, updates)` stages all pairs in memory and commits them
   with one tmp write + one rename; a failure at write or rename raises
   `Config::Error`, leaves the conf byte-identical and removes the tmp file; an
   unknown key or missing conf is refused before any write; empty updates is a
   no-op.
2. `Server.build_router`'s persist lambda makes exactly one `Config.set_keys`
   call per settings change; a multi-key PUT rewrites the conf once; a mid-batch
   failure (second rename point in the old code) leaves no partial file,
   unchanged runtime state, and `500 { error: 'conf write failed', code:
   'conf_write_failed' }`.
3. `Config.set_key` single-key semantics and its existing tests are unchanged
   (single rename, one key replaced in place, other keys untouched) — the
   controls path stays intact.
4. The loop-guard 3-field PUT is covered end to end through the real router app
   + real conf file (happy path persists all three and updates runtime; failure
   path persists nothing and updates nothing), and through the router-only
   contract lock (one `settings_persist` call with the exact changes hash; exact
   500 error body).
5. TDD evidence: genuine RED then GREEN observed in Docker `ruby:3.3` for
   15-01 and 15-02; characterization tasks (15-01 test 5, 15-02 test 2, 15-03)
   reported honestly as RED-not-observable; final targeted tests green and full
   suite status reported honestly (built-frontend caveat if applicable).
6. Scope fences respected: only the five listed files change; no router,
   frontend, docs/CHANGELOG, new endpoint, deploy/push/PR/merge/tag/release
   changes; commits use explicit pathspecs inside the worktree.

## Ponytail scope notes (deliberately skipped)

- No option (b) reconciliation protocol: not needed, the `Config` API shape
  does not block (a), and (a) keeps the existing truthful 500 contract without
  exposing partial-write reports to clients.
- No rewrite of `Config.set_key` to delegate to `set_keys`: single-key semantics
  and its tests stay literally untouched (non-goal), at the cost of ~15 lines of
  duplicated staging logic between `set_key` and `set_keys`.
- No file lock / cross-process mutex around `set_keys`: out of scope; the
  tmp+rename already gives readers (and bash `source` consumers) an all-or-
  nothing view of the file, which is the atomicity requirement.
- No escaping/quoting change for values containing single quotes/newlines:
  server-side validation already rejects those for `default_engine`
  (`router.rb:208-235`) and the other persisted values are booleans/integers/
  floats; parity with `set_key` is kept.
- No router error-payload change (`written`/`failed_keys` etc.): the truthful
  contract under (a) is the existing `500 conf_write_failed` with nothing
  written and nothing mutated.
- No settings UI changes and no frontend tests: frontend untouched (non-goal).
- No `docs/` or `CHANGELOG.md` edit: outside the CONTEXT expected-files list;
  flag for the PO/PM in the execution summary if a CHANGELOG entry is desired
  separately.
- No changes to `Config.load`, `truthy?`, installer, or key ordering; no new
  config key or endpoint.
- No full-suite build of the SvelteKit dashboard: targeted Ruby tests are the
  gate for this phase; the full-suite missing-build caveat is reported honestly
  if the frontend build is unavailable in Docker.
