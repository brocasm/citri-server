---
phase: 17-autoupdate-logs-resilience
plan: 17-01
type: plan
wave: 1
depends_on: []
files_modified:
  - lib/citri/dashboard/updater.rb
  - test/updater_test.rb
autonomous: true
requirements: [B8-S1, B8-S2, B8-S3, B8-S4]
---

# Phase 17 — Auto-update logs & resilience (B8 / Gitea #27) : PLAN

Repo: `/root/workspace/citri-project/citri-dashboard`, branch `dev`, HEAD `48cef34`
(`48cef34` is planning-only above `316c1fa`, where the diagnostic was produced —
code is byte-identical to `316c1fa` for every file in scope).

Sources of truth: `.planning/debug/b8-autoupdate-logs-resilience.md` (full read),
`.planning/ROADMAP.md` §B8, PO decisions of 2027-01-01 (dispatch + ROADMAP), current
source at HEAD.

This plan writes **no production code itself**. It locks the exact file-level
changes, behavior contracts, RED/GREEN tests and commands so an execution child can
implement without asking questions.

Frontmatter `files_modified` is narrowed to Task 17-01's scope fence only. Tasks
17-02..17-05 are authorized only for their own per-task `files_modified` fences.

## Requirements traceability

| ID | Requirement (diagnostic gap / PO decision) | Tasks |
|----|---------------------------------------------|-------|
| B8-S1 | Journal shows the gem, current vs target version, SHA verdict; no reinstall when version + SHA identical (PO-D3) | 17-01 (`verifying` verdict + `local_state` + `unchanged` skip), 17-02 (journal `gem` field), 17-04 (UI renders gem + `Unchanged` label) |
| B8-S2 | Failure names the failing element and carries the cause; no duplicated `failed`; `log_tail` for every failure | 17-01 (`failed` detail `code (reason)`, reason whitelist, no message interpolation), 17-02 (dedupe `failed`, synthesized `log_tail`, journal `gem`), 17-03 (HTTP preserves daemon error string), 17-05 (toast shows reason) |
| B8-S3 | Partial restart: ≥1 gem installed → restart even if another fails (PO-D2) | 17-01 (hoisted `installed` preserved — already; unchanged list), 17-02 (partial reply + `@restart_pending` on `installed.any?`, timeout from `ready` entries, `unchanged`-only → no restart), 17-05 (toast reflects partial restart / already-up-to-date) |
| B8-S4 | `Phase: Failed · <elapsed>` disambiguated; journal cap raised | 17-02 (`duration` payload field, `UPDATE_JOURNAL_MAX` 20 → 64), 17-04 (`updatePhaseSummary` helper + panel rendering) |
| PO-D1 | Dedicated GSD phase, TDD RED → GREEN (not `gsd-quick`) | this plan (3 waves, TDD per task) |
| PO-D2 | Partial restart reply = `ok:false + restart:true + installed:[...] + failed:{gem, code}` | 17-02 |
| PO-D3 | Local SHA = RubyGems checksums (SHA256 of the `.gem`), fallback unknown → install | 17-01 (resolved to `spec.cache_file`, see source re-verification) |

## <objective>

Fix the four B8 gaps in the manual auto-update flow:

1. **S1 — What is checked, and no no-op reinstall.** Before downloading/installing
   each gem, compare the locally installed version + SHA-256 of its `.gem` against
   the RubyGems target. The `verifying` journal step carries the comparison
   (`same|diff|update|unknown cur=… tgt=… sha=…`); when `same`, the gem is skipped
   (no `.gem` download, no `gem install`) with a new explicit `unchanged` step.
   The journal entry now carries the gem name.
2. **S2 — Error names the element and the cause.** RubyGems exceptions are mapped
   to a bounded whitelist of reason tokens (never the exception message, so no
   URL/host leaks); the `failed` step detail becomes `code (reason)`; the daemon
   stops duplicating the `failed` entry, synthesizes a `log_tail` for every
   failure, and the HTTP layer preserves the daemon's `error` string end to end
   (toast names the gem).
3. **S3 — Partial restart.** When ≥1 gem was installed but another fails, the
   daemon still schedules the single fire-once restart after writing the reply,
   and answers `ok:false + restart:true + installed:[...] + failed:{gem,code,reason?}`.
   A timeout with at least one `ready` gem does the same (installed derived from
   the journal). A success with only `unchanged` gems does **not** restart.
4. **S4 — Honest phase display + bigger journal.** `/control/status` `update` gains
   `duration` (seconds since update start); the UI renders
   `Phase: Failed · ran 3m 24s · failed 1m 2s ago` instead of the ambiguous
   `Phase: Failed · 1m 2s`. `UPDATE_JOURNAL_MAX` goes from 20 to 64.

Non-goals (scope fences, must remain untouched): no change to `rubygems.rb`,
`proxy.rb`, `CODES`, `AUDIT_KEYS`, `UPDATE_TIMEOUT`, `UPDATE_PHASES`,
`INSTALL_TIMEOUT_S`, `ActionGuard`, `maybe_restart` mechanism, `supervisor.autoup!`,
`Recorder`/update-availability cache, no new endpoint, no deploy/live
verification/push/PR/merge/tag/release.

## Source re-verification against HEAD (`48cef34`)

| Diagnostic / PO claim | Status at HEAD | Evidence |
|-----------------------|----------------|----------|
| PO-D3: local SHA source = `checksums.yaml.gz` (SHA256 of the `.gem`) | **Source corrected by evidence — intent preserved** | Docker `ruby:3.3` / RubyGems 3.5.22 probe: `gem install` writes **no** `checksums.yaml.gz` on disk. `checksums.yaml.gz` exists only **inside** the `.gem` tar (lists SHA256 of `data.tar.gz` / `metadata.gz`, not the `.gem`'s own SHA — `rubygems/package.rb:17,219-232,557`). The one local artifact whose SHA-256 equals the RubyGems API `sha` is the cached `.gem`: `spec.cache_file` → `<gemdir>/cache/<gem>-<version>.gem` (probe: built gem `sha256 = 3f9f…e578`; after `gem install`, `Digest::SHA256.file(spec.cache_file)` = same; `Gem::Specification.find_all_by_name('absent')` → `[]`). Fallback "unknown → install" unchanged. |
| Diagnostic §2: toast shows `Update failed: <gem> (<code>)` (`controls.js:203-205`) | **Not true end-to-end** | `Router::Server#server_reply` (`lib/citri/router.rb:403-414`, production monolith path via `server_route` → `@server_handler`) overwrites `error` with `code`: `reply.merge('error' => code)`. A daemon `error: "update failed: qwen4 (metadata_failed)"` reaches HTTP as `error: "update_failed"`; controls.js would show `Update failed: update_failed`. Fixed by Task 17-03 on `router.rb` (production path). `Proxy#map_action_reply` (`proxy.rb:249-272`) has the same override but is not on the monolith `/control/action` path — excluded (ponytail). |
| `verifying` emitted after download/integrity (`updater.rb:81`) | Holds | `updater.rb:64-86`: fetching → fetch metadata+bytes → checksum → verifying → installing. Plan reorders: metadata → local compare → `verifying` verdict → (download only if not `same`) → install. Byte integrity (`checksum_mismatch`) still enforced before `installing`. |
| `note_update_step` stores no `gem` (`server.rb:345-352`); `detail` capped 64 | Holds | `server.rb:348-349`. New entry schema adds `gem`. Verdict-first detail format keeps the verdict inside the 64-char cap. |
| `UPDATE_JOURNAL_MAX = 20` (`server.rb:44`) | Holds | Raised to 64. |
| `close_update_state` appends a second `failed` entry (`server.rb:370-372`) and only sets `log_tail` from `log:` | Holds | `server.rb:360-383`. Dedupe + synthesized tail in 17-02. |
| Restart gated on `result[:ok]` (`server.rb:303-311`) | Holds | `server.rb:303-321`; partial policy in 17-02. |
| Existing tests pin old contract | Holds | `test/server_test.rb:996-1016` (no restart on failure), `:1264-1284` (cap 20), `test/updater_test.rb:206-257` (step details/sequences). Rewritten in coherence, not silently broken. |
| Baselines | Verified | Ruby (diagnostic at `316c1fa`, same code): `test/updater_test.rb` + `test/server_test.rb` → **156 runs / 647 assertions / 0 failures**. Frontend measured by this planner at `48cef34`: `node --test test/derive.test.js test/info-view.test.js test/controls.test.js` → **142 tests pass, 0 fail**. `test/router_test.rb`: capture at task start. |

## Locked design decisions (do not re-open)

### D-A — Journal schema and daemon update state (`server.rb`)

- Journal entry schema (in memory and in `/control/status` `update.journal[]`):
  `{ ts: Integer, step: String, gem: String|nil, detail: String(≤64)|nil }`.
- `reset_update_state` creates `{ phase: 'installing', phase_since: now,
  started_at: now, journal: [{ ts: now, step: 'installing', gem: nil, detail: nil }] }`.
- `note_update_step(gem, step, detail)`: `gem` stored as `gem.is_a?(String) ? gem[0, 64] : nil`;
  `step` = `step.to_s`; `detail` = `detail.is_a?(String) ? detail[0, 64] : nil`.
  The durable service-log mirror line is unchanged:
  `update gem=#{gem || '-'} step=#{step} detail=#{detail.is_a?(String) ? detail : '-'}`.
- `UPDATE_JOURNAL_MAX = 64` (was 20). `UPDATE_LOG_TAIL_MAX = 2048` unchanged.
- `update_state_payload`: adds `'duration' => [Time.now.to_i - state[:started_at], 0].max`
  when `started_at` is Numeric (always present once an update ran; absent if no
  update ran, key `'update'` still omitted entirely — byte-identical outside updates).
  `'phase'`, `'phase_since'`, `'phase_elapsed'` (still seconds since entering the
  current phase — retained for compatibility), `'journal'` (entries now include
  `'gem'`), `'log_tail'` (only when `phase == 'failed'` and non-empty) unchanged.
- `close_update_state(ok:, code: nil, gem: nil, reason: nil, log: nil)`:
  - `ok` branch unchanged (`phase: 'done'`, `phase_since: now`).
  - failure branch: `phase: 'failed'`, `phase_since: now`;
    `detail = reason ? "#{code} (#{reason})" : code.to_s`;
    append `{ ts: now, step: 'failed', gem: gem.is_a?(String) ? gem[0, 64] : nil, detail: detail[0, 64] }`
    **only when the journal does not already end with `step == 'failed'`**
    (`journal.last.is_a?(Hash) && journal.last[:step] == 'failed'` → no append);
    cap at `UPDATE_JOURNAL_MAX`.
  - `log_tail`: when `log.is_a?(String) && !log.empty?` use it (as today); **else
    synthesize** `"#{gem ? "#{gem}: " : ''}#{detail}"`. Both bounded to
    `UPDATE_LOG_TAIL_MAX` via the existing `byteslice(-MAX..)`-only-when-over rule
    and `.scrub`. Exposed only for `phase == 'failed'`.

### D-B — Failure reason vocabulary (`updater.rb`)

`failed` result hash shape: `{ gem:, code: }` + optional `reason:` (String) +
optional `log:` (install_failed with process stderr only, as today). `reason` is
present for `metadata_failed` and `download_failed` only; absent for
`checksum_mismatch` and `install_failed` (exact-equality tests keep working on
those two).

Reason tokens are a fixed whitelist (never an exception message):

| Condition | Token |
|-----------|-------|
| RuntimeError message exactly `rubygems responded <ddd>` | `http_<ddd>` |
| RuntimeError message `rubygems response too large` | `too_large` |
| RuntimeError message `too many rubygems redirects` | `too_many_redirects` |
| `Net::OpenTimeout`, `Net::ReadTimeout`, `Timeout::Error` | `timeout` |
| `OpenSSL::SSL::SSLError` | `tls_error` |
| `SystemCallError`, `SocketError`, `IOError`, `EOFError` | `network_error` |
| `JSON::ParserError` | `invalid_json` |
| Metadata body parsed but not a Hash / version or sha missing or invalid | `invalid_metadata` |
| Download returned a non-String | `invalid_download` |
| Any other `StandardError` | `error` |

- The exception class/message mapping lives in a private `error_reason(e)` in
  `updater.rb` (no `rubygems.rb` change).
- `failed` journal step detail: `reason ? "#{code} (#{reason})" : code`
  (max `download_failed (too_many_redirects)` = 36 chars ≤ 64).
- Never interpolate `e.message` into any result/reply/journal/log reason.

### D-C — Updater flow, local comparison and `unchanged` (`updater.rb`)

- New constructor keyword `local_state: nil`. Callable contract:
  `->(gem) { { version: String, sha: String(64 hex)|nil } | nil }`. Default is
  `method(:local_state)`. Any raise from the callable (default or injected) is
  caught and treated as `nil` (unknown → install).
- Default `local_state(gem)`:
  `specs = Gem::Specification.find_all_by_name(gem)`; take `specs.max_by(&:version)`;
  `nil` when none. `sha` = `Digest::SHA256.file(spec.cache_file).hexdigest` when
  `spec.cache_file` is a String and `File.file?`, else `nil`. Returns
  `{ version: spec.version.to_s, sha: sha }`; rescues `StandardError` → `nil`.
- Per-gem verdict (`compare_local(local, version, sha)`), computed **before**
  downloading bytes:
  - `update`: no local spec, or local `version` differs from target `version`.
  - `same`: local `version == version` AND local `sha` present AND `casecmp?` target `sha`.
  - `diff`: local `version == version` AND local `sha` present AND differs.
  - `unknown`: local `version == version` AND local `sha` is nil.
- `verifying` detail (verdict-first, fits the 64-char cap):
  `"#{verdict} cur=#{local_version || '-'} tgt=#{version} sha=#{sha[0, 12]}"`
  where `verdict` ∈ `same|diff|update|unknown`. Example
  `"same cur=0.2.6 tgt=0.2.6 sha=59f762e66539"`.
- Exact step order per gem:
  1. `emit_step(on_step, gem, 'fetching', nil)` — metadata fetch.
  2. Metadata failure → `emit_step(on_step, gem, 'failed', failed_detail(code, reason))`,
     `log_outcome`, return `{ ok: false, installed: …, failed: { gem:, code:, reason: } }`.
  3. `verdict, detail = compare_local(local_state.call(gem), version, sha)`;
     `emit_step(on_step, gem, 'verifying', detail)`.
  4. `verdict == 'same'` → `emit_step(on_step, gem, 'unchanged', version)`;
     `log_outcome(gem:, version:, outcome: 'unchanged', duration_ms:)`;
     `unchanged << { gem: gem, version: version }`; `next` — **no `.gem` HTTP
     request, no install, no `refresh_gem_cache`**.
  5. Download bytes (`download_gem(gem, version)`) → failure:
     `failed` step detail `failed_detail(code, reason)`, log_outcome, return
     failure hash with `reason:`.
  6. Integrity: `Digest::SHA256.hexdigest(bytes).casecmp?(sha)` false → emit
     `failed` detail `'checksum_mismatch'`, log_outcome, return
     `{ gem:, code: 'checksum_mismatch' }` (no `reason` key).
  7. Write temp file (`0600`), `emit installing`, `@install.call(path)`;
     !ok → `failed` detail `'install_failed'`, result `{ gem:, code: 'install_failed', log: err }`;
     raise → `failed` detail `'install_failed'`, result `{ gem:, code: 'install_failed' }`.
  8. `refresh_gem_cache`, `installed << { gem:, version: }`,
     `emit_step(…, 'ready', version)`, `log_outcome(outcome: 'installed')`.
- `log_outcome` format unchanged (gem, version, outcome, code, duration_ms, tail).
- Result shapes:
  - success: `{ ok: true, installed: [...] }` plus `unchanged: [...]` **only when
    non-empty** (exact-equality tests on install-only runs stay valid).
  - failure: `{ ok: false, installed: [...], failed: { gem:, code:, reason?, log? } }`.
  - outer rescue: `rescue StandardError => e`; emits `failed` detail
    `failed_detail('metadata_failed', error_reason(e))`; returns
    `{ ok: false, installed: installed, failed: { gem: current_gem, code: 'metadata_failed', reason: error_reason(e) } }`.
- Never raises; `emit_step`/`log_outcome` swallow their own errors (kept).

### D-D — `run_update` restart policy, reply and audit (`server.rb`)

`AUDIT_KEYS` unchanged; `CODES` unchanged (failures reuse `update_failed` /
`timeout`). No token, URL, download path, or exception message ever enters the
audit, the HTTP reply, the journal or `log_tail`.

- **Success (`result[:ok]`)**:
  - `restart = installed.any?`; set `@restart_pending = true` only when `restart`.
  - `close_update_state(ok: true)`.
  - logger: `update ok duration_ms=<n> installed=<gem@v,…>` (empty string allowed)
    plus ` unchanged=<gem@v,…>` when `unchanged` non-empty.
  - audit: `audit(req, 'ok', token_ok: true, duration_ms: duration)`.
  - reply: `{ 'ok' => true, 'action' => 'update', 'restart' => restart,
    'installed' => [{ 'gem', 'version' }, …] }` plus
    `'unchanged' => [{ 'gem', 'version' }, …]` only when non-empty.
- **Failure (`result[:ok]` falsy)**:
  - `installed = Array(result[:installed])`; `partial = installed.any?`.
  - logger: `update failed gem=<gem> code=<code>` + ` reason=<reason>` when present
    + ` duration_ms=<n>` + (` installed=<gem@v,…> partial_restart` when `partial`).
  - `close_update_state(ok: false, code: code, gem: gem, reason: reason, log: log)`.
  - audit: `audit(req, 'update_failed', token_ok: true, duration_ms: duration,
    error: trunc("#{gem}: #{code}"))` (unchanged shape).
  - reply base: `error_reply(req, 'update_failed', error: "update failed: #{gem} (#{code})")`.
  - always add `'failed' => { 'gem' => gem, 'code' => code }`
    (+ `'reason' => reason` when present).
  - when `partial`: `@restart_pending = true` (via `@restart_mutex`), reply gains
    `'restart' => true` and `'installed' => [{ 'gem', 'version' }, …]`.
    When not partial: neither `'restart'` nor `'installed'` key.
- **Timeout (`rescue TimeoutError`)**:
  - derive installed from the journal: entries with `step == 'ready'` →
    `[{ gem: e[:gem], version: e[:detail] }]` (gem/detail as stored; nil allowed).
  - `close_update_state(ok: false, code: 'timeout')`.
  - audit `'timeout'`; reply `error_reply(req, 'timeout')`; when derived installed
    is non-empty: `@restart_pending = true`, reply adds `'restart' => true`,
    `'installed' => [{ 'gem', 'version' }, …]`, `'failed' => { 'gem' => nil, 'code' => 'timeout' }`.
- **`rescue StandardError`**: `close_update_state(ok: false, code: 'update_failed')`;
  audit and reply unchanged (`error: e.message[0, 200]`), no restart.
- `maybe_restart` untouched (called in `handle_connection` after `conn.write`,
  fire-once).

### D-E — HTTP error mapping preserves the daemon error (`router.rb`)

`Router::Server#server_reply` (`lib/citri/router.rb:403-414`): when `reply` is a
Hash and `reply['error']` is a non-empty String, return `json(status, reply)`
verbatim (no `error` overwrite; all other keys — `failed`, `installed`, `restart`
— pass through). Otherwise keep `reply.merge('error' => code)` (so `busy` etc.
without an `error` key stay `{ 'error' => 'busy', 'code' => 'busy' }`). Status
mapping unchanged (400 invalid_*, 409 busy, 504 timeout, else 502).

### D-F — Frontend contracts

- `frontend/src/lib/derive.js`:
  - `UPDATE_STEP_LABELS` (frozen) gains `unchanged: 'Unchanged'` → six keys:
    `fetching, verifying, installing, unchanged, ready, failed`.
  - New export `updatePhaseSummary(update)`:
    ```js
    export function updatePhaseSummary(update) {
      if (!update || typeof update !== 'object') return '';
      const label = updatePhaseLabel(update.phase);
      const total = Number.isFinite(update.duration) && update.duration >= 0 ? fmtUptime(update.duration) : null;
      const since = Number.isFinite(update.phase_elapsed) && update.phase_elapsed >= 0 ? fmtUptime(update.phase_elapsed) : null;
      if (update.phase === 'failed') {
        const parts = [];
        if (total) parts.push(`ran ${total}`);
        if (since) parts.push(`failed ${since} ago`);
        return parts.length ? `Phase: ${label} · ${parts.join(' · ')}` : `Phase: ${label}`;
      }
      if (total) return `Phase: ${label} · ${total}`;
      if (since) return `Phase: ${label} · ${since}`;
      return `Phase: ${label}`;
    }
    ```
    Exact outputs: `{phase:'installing',duration:130,phase_elapsed:130}` →
    `'Phase: Installing · 2m 10s'`; `{phase:'done',duration:204,phase_elapsed:5}` →
    `'Phase: Complete · 3m 24s'`; `{phase:'failed',duration:204,phase_elapsed:62}` →
    `'Phase: Failed · ran 3m 24s · failed 1m 2s ago'`;
    `{phase:'failed',phase_elapsed:62}` → `'Phase: Failed · failed 1m 2s ago'`;
    `{phase:'failed'}` → `'Phase: Failed'`; `null`/non-object → `''`.
- `frontend/src/lib/InfoView.svelte`:
  - Import list from `#lib/derive.js`:
    `EM_DASH, backendsView, hasUpdates, infoValue, updateBadge, updateStepLabel, updatePhaseSummary, timeLabel`
    (`updatePhaseLabel` and `fmtUptime` removed).
  - Phase line: `<p class="side-line num">{updatePhaseSummary(updateBlock)}</p>`
    (replaces `Phase: {updatePhaseLabel(updateBlock.phase)} · {fmtUptime(updateBlock.phase_elapsed)}`).
  - Journal line:
    `{timeLabel(e.ts)} {e.gem ? `${e.gem} ` : ''}{updateStepLabel(e.step)}{e.detail ? ` — ${e.detail}` : ''}`
    → renders e.g. `16:42:55 citri-server Verifying — same cur=0.2.6 tgt=0.2.6 sha=59f762e66539`.
  - Panel gate, no-`aria-live` rule, `log_tail` `<pre>` block, confirm dialog, cards:
    unchanged.
- `frontend/src/lib/controls.js` (`update()`):
  - Success (`response.ok`): parse JSON body when `response.json` is a function
    (try/catch → null). If body `restart === false`:
    `updateMessage = 'Already up to date'`, `holding` stays false; otherwise current
    behavior: `holding = true`, `updateMessage = 'Update installed — service restarting'`.
  - Failure (non-2xx): base message unchanged (`Update failed: <error>` /
    `Update failed (<code>)` / generic). Then, if `body.failed` is an object and
    `body.failed.reason` is a non-empty string → append ` — <reason>`. Then, if
    `body.restart === true` → append `; restarting to activate installed gems`.
    Example: `Update failed: qwen4 (metadata_failed) — http_404; restarting to activate installed gems`.

## Verification environment (mandatory)

- No Ruby on this host. Ruby tests run **only** inside Docker `ruby:3.3`.
- Dependency-install failure (rubygems timeout / no network / no IPv4 egress),
  missing Docker daemon, or a container error is a **blocker**: stop, report it,
  never fall back to host Ruby, never claim a test passed without observed output.
- Baselines observed: Ruby `test/updater_test.rb` + `test/server_test.rb` →
  `156 runs / 647 assertions / 0 failures` (diagnostic at `316c1fa`; code identical
  at `48cef34`). Frontend (`node --test test/derive.test.js test/info-view.test.js
  test/controls.test.js`), planner at `48cef34`: `142 tests, 142 pass, 0 fail`.
- Primary commands (substitute `<WT>` = execution worktree path / repo root):

```bash
# Updater (17-01)
docker run --rm -v <WT>:/w -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/updater_test.rb"

# Server daemon (17-02)
docker run --rm -v <WT>:/w -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/server_test.rb"

# Router HTTP mapping (17-03)
docker run --rm -v <WT>:/w -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/router_test.rb"
```

- Single test name: append `-n '/pattern/'` to the `ruby` invocation.
- Frontend (17-04, 17-05; node v26.13.0, `frontend/node_modules` present on host):

```bash
cd frontend && node --test test/derive.test.js test/info-view.test.js test/controls.test.js
cd frontend && npm test          # full node --test "test/*.test.js" (final gate)
```

- **Bundler alternative** (only if an executor uses `bundle install`):
  `citri-server.gemspec` requires `lib/citri/dashboard/build/index.html`. Create a
  placeholder before `bundle install` and remove after (gitignored; never commit):

```bash
mkdir -p lib/citri/dashboard/build && printf '<!doctype html>\n' > lib/citri/dashboard/build/index.html
# ... bundle install --quiet && bundle exec ruby -Ilib -Itest test/updater_test.rb
rm -rf lib/citri/dashboard/build
```

- Full Ruby suite (`rake test`): includes `dashboard_build_test.rb` etc. that need
  the real built dashboard (gitignored, absent). A placeholder is not sufficient —
  if the frontend build is unavailable in the container, run `rake test`, confirm
  any failures are only the known missing-build tests, and report honestly. At
  minimum the three targeted Ruby files and the targeted frontend files must be
  fully green.
- Executor commits each task atomically with explicit pathspecs inside the
  worktree and never commits `.planning/` files (planner-only).

## <tasks>

### Task 17-01 — Updater: local comparison, `unchanged` skip, reason tokens, gem in failure

- **id**: 17-01
- **type**: tdd
- **wave**: 1
- **depends_on**: []
- **requirements**: B8-S1, B8-S2, PO-D3
- **files_modified** (scope fence): `lib/citri/dashboard/updater.rb`,
  `test/updater_test.rb`

**RED (tests first, `test/updater_test.rb`):**

0. Helper change: `run_update_with_steps(gems:, http:, install:, local_state: nil)`
   forwards `local_state: local_state || ->(_gem) { nil }`. Every existing test that
   invokes `Updater.new(...).update` and expects the install path passes
   `local_state: ->(_gem) { nil }` (determinism against the container's gem home).
1. Rewrite step-sequence expectations to the new contract:
   - `test_on_step_single_gem_success_order`:
     `[['citri-server','fetching',nil],`
     ` ['citri-server','verifying',"update cur=- tgt=0.2.1 sha=#{SHA[0, 12]}"],`
     ` ['citri-server','installing','0.2.1'], ['citri-server','ready','0.2.1']]`.
   - `test_on_step_two_gems_first_ok_second_install_fails`: same per-gem pattern;
     second gem `failed` detail `'install_failed'`; result unchanged
     (`{ gem: 'citri', code: 'install_failed' }`).
   - `test_failure_codes_emit_failed_with_code_and_no_ready`:
     metadata (invalid body) → `['g','failed','metadata_failed (invalid_metadata)']`,
     result failed `{ gem: 'g', code: 'metadata_failed', reason: 'invalid_metadata' }`;
     download (`Errno::ECONNRESET`) → detail `'download_failed (network_error)'`,
     reason `'network_error'`; checksum mismatch → detail `'checksum_mismatch'`,
     failed hash `{ gem: 'citri-server', code: 'checksum_mismatch' }` (no reason key).
   - `test_metadata_failures_report_metadata_failed_without_installing`: expected
     reasons per bad meta — g-404 `invalid_metadata`, g-raise `network_error`,
     g-nonjson `invalid_json`, g-noversion/g-nosha/g-shortsha/g-badsha/g-badversion
     `invalid_metadata`; assert `result[:failed] == { gem:, code: 'metadata_failed', reason: expected }`.
   - `test_download_failure_and_oversize_report_download_failed`: expected failed
     hashes gain `reason:` (`too_large` for `raise 'rubygems response too large'`,
     `network_error` for `Errno::ECONNRESET`).
   - `test_outer_rescue_keeps_partial_installs_and_failed_gem`: failed hash
     `{ gem: 'citri', code: 'metadata_failed', reason: 'error' }` (RuntimeError
     'checksum exploded').
   - Exact-equality successes (`test_success_installs_verified_gem_and_removes_temp_dir`,
     logger/raising-logger/omitted-on_step tests) still assert
     `{ ok: true, installed: [...] }` (no `unchanged` key when none) — unchanged.
2. New `test_local_same_version_and_sha_skips_download_and_install`:
   - `local_state: ->(gem) { { version: '0.2.1', sha: SHA } }`; 2 gems both same.
   - Assert result `{ ok: true, installed: [], unchanged: [{ gem: 'citri-server', version: '0.2.1' }, { gem: 'citri', version: '0.2.1' }] }`.
   - Assert install callable never called; HTTP URLs contain only the two
     `.../api/v1/gems/<gem>.json` calls, **no `.gem` URL**.
   - Assert steps per gem: `fetching(nil)`,
     `verifying("same cur=0.2.1 tgt=0.2.1 sha=#{SHA[0, 12]}")`,
     `unchanged('0.2.1')`.
   - Assert logger contains
     `update gem=citri-server version=0.2.1 outcome=unchanged code=- duration_ms=`.
3. New `test_local_same_version_different_sha_reinstalls`:
   `local_state: ->(_) { { version: '0.2.1', sha: 'a' * 64 } }` → steps include
   `verifying("diff cur=0.2.1 tgt=0.2.1 sha=…")`, `installing`, `ready`; install
   called once; result `{ ok: true, installed: [...] }` without `unchanged` key.
4. New `test_local_unknown_sha_reinstalls`:
   `local_state: ->(_) { { version: '0.2.1', sha: nil } }` → verdict `unknown`,
   install called, result `{ ok: true, installed: [...] }`.
5. New `test_local_state_raising_is_treated_as_unknown`:
   `local_state: ->(_) { raise 'probe exploded' }` → verdict `update` (`cur=-`),
   install succeeds, `update` does not raise.
6. New `test_mixed_unchanged_and_installed_gems`:
   gem A same, gem B different target → result
   `{ ok: true, installed: [{ gem: 'b', version: '0.2.1' }], unchanged: [{ gem: 'a', version: '0.2.1' }] }`.
7. New `test_failure_reason_tokens_cover_rubygems_cases_and_never_leak_urls`:
   - metadata callable raising `RuntimeError, 'rubygems responded 404'` → reason `http_404`;
   - metadata raising `Net::OpenTimeout.new('https://rubygems.org/api/...')` →
     reason `timeout`; assert `JSON.generate(result)` contains no `rubygems.org`
     and no `http` URL substring;
   - download raising `RuntimeError, 'too many rubygems redirects'` → `too_many_redirects`;
   - download raising `OpenSSL::SSL::SSLError.new('x')` → `tls_error` (require 'openssl' in the test);
   - `result[:failed]` never includes the exception message.
8. New `test_default_local_state_reads_installed_spec_and_cache_sha`:
   - `updater = Updater.new(config_dir: false)`; `spec = Gem::Specification.find_all_by_name('minitest').max_by(&:version)`
     (installed by the container command); assert `updater.send(:local_state, 'minitest')[:version] == spec.version.to_s`;
     if `File.file?(spec.cache_file)` assert its value == `Digest::SHA256.file(spec.cache_file).hexdigest`,
     else assert sha nil.
   - `assert_nil updater.send(:local_state, 'no-such-gem-xyz')`.
   - RED on current code: `NoMethodError` / wrong steps/details / missing `unchanged` /
     missing `reason` (genuine RED).

**GREEN (implementation, `lib/citri/dashboard/updater.rb`):**

Implement D-B and D-C verbatim:
1. Add `local_state: nil` kwarg and `@local_state = local_state || method(:local_state)`.
2. Add private `local_state(gem)`, `compare_local(local, version, sha)`,
   `error_reason(e)`, `failed_detail(code, reason)`, `fetch_metadata(gem)`,
   `download_gem(gem, version)` (split the current `fetch_gem`).
3. Rewrite the per-gem loop per D-C step order; collect `unchanged`; build the
   result with `unchanged` only when non-empty.
4. Outer rescue per D-C (reason + failed detail).
5. Keep `MAX_GEM_BYTES`, `BASE_GEMS`, `VERSION_RE`, `SHA_RE`, `INSTALL_TIMEOUT_S`,
   `refresh_gem_cache`, `gem_install`, `default_gems`, `catalog_engine_gems`,
   `monotonic_ms`, `log_outcome` format, `emit_step` and `signal_group` intact.
6. Comment above `error_reason`: whitelist tokens only, never exception text
   (no URL/host leak); comment above `local_state`: RubyGems writes no
   `checksums.yaml.gz` on disk — `spec.cache_file` is the local `.gem` whose
   SHA-256 equals the RubyGems API `sha`; unknown → install.

**Verify**: `test/updater_test.rb` in Docker — RED before implementation (new
tests fail), GREEN after (0 failures); record run/assertion counts. Then
`test/server_test.rb` still green at this point (it uses fakes; 17-02 not applied yet).

### Task 17-02 — Server daemon: journal `gem`, dedupe, synthesized tail, partial restart, `duration`, cap 64

- **id**: 17-02
- **type**: tdd
- **wave**: 2
- **depends_on**: [17-01] (result-shape contract only; tests use `FakeUpdater`)
- **requirements**: B8-S1, B8-S2, B8-S3, B8-S4, PO-D2
- **files_modified** (scope fence): `lib/citri/dashboard/server.rb`,
  `test/server_test.rb`

**RED (tests first, `test/server_test.rb`):**

1. Rewrite `test_update_failure_reports_update_failed_without_restart` →
   `test_update_failure_without_installs_reports_failed_without_restart`:
   result `{ ok: false, installed: [], failed: { gem: 'citri', code: 'checksum_mismatch' } }` →
   reply `ok:false`, `code:'update_failed'`,
   `error:'update failed: citri (checksum_mismatch)'`,
   `failed == { 'gem' => 'citri', 'code' => 'checksum_mismatch' }`,
   `refute reply.key?('restart')`, `refute reply.key?('installed')`,
   `restarts` empty, audit `code:'update_failed'`, `error:'citri: checksum_mismatch'`,
   `entry.keys.sort == AUDIT_KEYS.sort`.
2. New `test_update_partial_failure_restarts_after_reply_and_reports_installed_and_failed`:
   result `{ ok: false, installed: [{ gem: 'citri-server', version: '0.1.14' }, { gem: 'citri', version: '0.2.6' }], failed: { gem: 'qwen4', code: 'metadata_failed', reason: 'http_404' } }` →
   reply `ok:false`, `code:'update_failed'`,
   `error:'update failed: qwen4 (metadata_failed)'`, `restart == true`,
   `installed == [{'gem'=>'citri-server','version'=>'0.1.14'},{'gem'=>'citri','version'=>'0.2.6'}]`,
   `failed == {'gem'=>'qwen4','code'=>'metadata_failed','reason'=>'http_404'}`;
   `sleep 0.1` → `restarts == [1]` (once, after reply); audit code-only
   (`code:'update_failed'`, `error:'qwen4: metadata_failed'`, no token, no URL);
   logger matches `/update failed gem=qwen4 code=metadata_failed reason=http_404 duration_ms=\d+/`
   and `/partial_restart/`.
3. New `test_update_partial_failure_journal_dedupes_failed_and_synthesizes_log_tail`:
   `FakeUpdater.new(steps: [['citri-server','verifying','same cur=0.1.14 tgt=0.1.14 sha=59f762e66539'], ['qwen4','failed','metadata_failed (http_404)']], result: { ok: false, installed: [{ gem: 'citri-server', version: '0.1.14' }], failed: { gem: 'qwen4', code: 'metadata_failed', reason: 'http_404' } })`
   → status `update`: `phase == 'failed'`,
   `journal.count { |e| e['step'] == 'failed' } == 1`,
   last failed entry `{ 'gem' => 'qwen4', 'detail' => 'metadata_failed (http_404)' }`,
   the `verifying` entry carries `'gem' => 'citri-server'`,
   `log_tail == 'qwen4: metadata_failed (http_404)'`.
4. New `test_update_failure_adds_failed_entry_when_updater_emitted_none`:
   `FakeUpdater.new(result: { ok: false, installed: [], failed: { gem: 'qwen4', code: 'metadata_failed', reason: 'timeout' } })`
   (no steps) → journal ends with `{ 'step' => 'failed', 'gem' => 'qwen4', 'detail' => 'metadata_failed (timeout)' }`;
   `log_tail == 'qwen4: metadata_failed (timeout)'`.
5. Rewrite `test_update_journal_capped_at_20_ring_buffer` →
   `test_update_journal_capped_at_max_ring_buffer`: use
   `max = Citri::Dashboard::Server::UPDATE_JOURNAL_MAX`; assert `max == 64`;
   emit `max + 5` steps → `journal.size == max`, detail order preserved.
6. Rewrite `test_update_status_visible_in_flight_and_done_after_completion`:
   assert `assert_equal 64, Server::UPDATE_JOURNAL_MAX`;
   `update['duration']` is an Integer `>= 0` and equals 2nd status `duration`
   within a couple of seconds; `update['journal'].first` has keys
   `%w[ts step gem detail]` and `gem` nil; `update['journal']` step entries
   emitted via `FakeUpdater` carry `gem` (e.g. `steps: [['citri','fetching',nil], ['citri','ready','0.2.1']]`
   and assert entries' `gem == 'citri'`).
7. New `test_update_success_with_only_unchanged_does_not_restart`:
   `FakeUpdater.new(result: { ok: true, installed: [], unchanged: [{ gem: 'citri-server', version: '0.2.1' }] })`
   → reply `ok:true`, `restart == false`, `installed == []`,
   `unchanged == [{'gem'=>'citri-server','version'=>'0.2.1'}]`; `sleep 0.1`,
   `restarts` empty; logger matches `/update ok duration_ms=\d+ installed=/`.
8. New `test_update_success_with_installed_and_unchanged_reports_both`:
   result ok, installed 1, unchanged 1 → reply `restart == true`, both arrays;
   `restarts == [1]`; logger contains `unchanged=citri@0.2.1`.
9. Rewrite `test_update_timeout_closes_failed_with_timeout_detail`: keep timeout
   exit; assert reply `code == 'timeout'`, `refute reply.key?('restart')`,
   status `journal.last == { 'step' => 'failed', 'detail' => 'timeout' }` (gem nil),
   `log_tail == 'timeout'`.
10. New `test_update_timeout_with_ready_gem_restarts_partially`:
    `FakeUpdater.new(steps: [['citri','ready','0.2.1']], block: gate)` with
    `UPDATE_TIMEOUT` swapped to `0.2` (same pattern as test 9) → reply
    `code == 'timeout'`, `restart == true`,
    `installed == [{'gem'=>'citri','version'=>'0.2.1'}]`,
    `failed == {'gem'=>nil,'code'=>'timeout'}`; `restarts == [1]` after reply.
11. Update `test_update_failure_exposes_bounded_utf8_log_tail` and
    `test_update_failure_with_short_stderr_delivers_log_tail`: assert the last
    journal entry carries `'gem' => 'citri'`; existing tail assertions kept.
12. Existing `test_update_success_replies_installed_list_and_restarts_once`,
    `test_update_ignores_any_backend_field`, logging/audit tests,
    `test_second_update_resets_the_journal`: keep passing (journal now has `gem`
    key; reset test compares step lists only).
13. RED on current code: `UPDATE_JOURNAL_MAX == 20`, no `gem`/`duration`,
    duplicate `failed`, empty `log_tail`, no partial restart, etc.

**GREEN (implementation, `lib/citri/dashboard/server.rb`):**

Implement D-A and D-D verbatim (constants; `reset_update_state`;
`note_update_step`; `close_update_state` signature + dedupe + synthesized tail;
`update_state_payload` `duration` + `gem`; `run_update` success/failure/timeout).
Keep `maybe_restart`, `ActionGuard` call `ActionGuard.call(UPDATE_TIMEOUT, nil)`,
`UPDATE_TIMEOUT`, `CODES`, `UPDATE_PHASES`, `AUDIT_KEYS`, `UPDATE_LOG_TAIL_MAX`
untouched. Comments: partial restart policy (PO 2027-01-01), journal entry schema,
synthesized tail rationale.

**Verify**: `test/server_test.rb` in Docker — RED before, GREEN after; record
run/assertion counts (baseline combined updater+server: 156 runs / 647 assertions).

### Task 17-03 — Router HTTP mapping: preserve the daemon error string

- **id**: 17-03
- **type**: tdd
- **wave**: 2
- **depends_on**: []
- **requirements**: B8-S2 (error names the failing element over HTTP)
- **files_modified** (scope fence): `lib/citri/router.rb`, `test/router_test.rb`

**RED (tests first, `test/router_test.rb`):**

1. New `test_control_action_preserves_daemon_error_and_passes_update_fields`:
   stub `server_handler` replying
   `{ 'ok' => false, 'code' => 'update_failed', 'error' => 'update failed: qwen4 (metadata_failed)', 'restart' => true, 'installed' => [{ 'gem' => 'citri', 'version' => '0.2.6' }], 'failed' => { 'gem' => 'qwen4', 'code' => 'metadata_failed', 'reason' => 'http_404' } }`
   → POST `/control/action` (`{action: 'update', confirm: true}`) →
   status 502; body JSON: `error == 'update failed: qwen4 (metadata_failed)'`,
   `code == 'update_failed'`, `restart == true`, `installed` and `failed`
   unchanged, no token in body.
2. New `test_control_action_falls_back_to_code_when_daemon_error_absent_or_not_string`:
   reply `{ 'ok' => false, 'code' => 'busy' }` → body `{'error'=>'busy','code'=>'busy'}`;
   reply `{ 'ok' => false, 'code' => 'stop_failed', 'error' => 42 }` → body
   `'error' => 'stop_failed'`, `'code' => 'stop_failed'`.
3. RED on current code: test 1 fails (`error == 'update_failed'`).

**GREEN (implementation, `lib/citri/router.rb`):**

Change only `Server#server_reply` (`lib/citri/router.rb:403-414`) per D-E.
No other router file area touched.

**Verify**: `test/router_test.rb` in Docker — RED before, GREEN after; record
counts (capture baseline first if not already known).

### Task 17-04 — Frontend derive + InfoView: `Unchanged` step, phase summary with duration, gem in journal

- **id**: 17-04
- **type**: tdd
- **wave**: 3
- **depends_on**: [17-02]
- **requirements**: B8-S1, B8-S4
- **files_modified** (scope fence): `frontend/src/lib/derive.js`,
  `frontend/src/lib/InfoView.svelte`, `frontend/test/derive.test.js`,
  `frontend/test/info-view.test.js`

**RED (tests first):**

1. `frontend/test/derive.test.js`:
   - rewrite `UPDATE_STEP_LABELS: frozen whitelist of exactly five steps` → six
     steps including `unchanged: 'Unchanged'` (frozen);
     add `assert.equal(updateStepLabel('unchanged'), 'Unchanged')` to the
     whitelist test.
   - import `updatePhaseSummary`; add
     `test('updatePhaseSummary: phase label + total duration, failed disambiguates since-failure')`
     covering the exact outputs listed in D-F (installing, done, failed with
     duration + phase_elapsed, failed with only phase_elapsed, failed bare,
     null/non-object → `''`).
2. `frontend/test/info-view.test.js`:
   - update the 09-05 import test: requires `updatePhaseSummary`,
     `updateStepLabel`, `timeLabel`, `EM_DASH` (drop `updatePhaseLabel`,
     `fmtUptime`).
   - add static assertions: `view.includes('{updatePhaseSummary(updateBlock)}')`,
     `view.includes('e.gem')`, and
     `!view.includes('Phase: {updatePhaseLabel(updateBlock.phase)}')`.
   - keep all existing tests (cards, backends, panel gate, no-aria-live,
     updateMessage live region, no hardcoded gem names).
3. RED on current code: `updatePhaseSummary` undefined import error in
   derive.test.js; six-step assertion fails; info-view assertions fail.

**GREEN (implementation):**

- `frontend/src/lib/derive.js` per D-F.
- `frontend/src/lib/InfoView.svelte` per D-F.

**Verify**:
`cd frontend && node --test test/derive.test.js test/info-view.test.js`.

### Task 17-05 — Frontend controls: partial-restart / already-up-to-date messages and reason suffix

- **id**: 17-05
- **type**: tdd
- **wave**: 3
- **depends_on**: [17-02]
- **requirements**: B8-S2, B8-S3
- **files_modified** (scope fence): `frontend/src/lib/controls.js`,
  `frontend/test/controls.test.js`

**RED (tests first, `frontend/test/controls.test.js`):**

1. New `test('update() 2xx with restart:false reports Already up to date and releases busy')`:
   action response `{ ok: true, status: 200, json: () => Promise.resolve({ ok: true, action: 'update', restart: false, installed: [], unchanged: [{ gem: 'citri-server', version: '0.2.1' }] }) }`
   → after `await core.update()` + `await tick()`:
   `updateMessage === 'Already up to date'`, `busy === false`, `pendingKind === null`.
2. New `test('update() 2xx with restart:true keeps Update installed — service restarting')`:
   body `{ ok: true, action: 'update', restart: true, installed: [...] }` → message
   `'Update installed — service restarting'`; existing success test (no `json`
   function on the response) keeps the same message.
3. New `test('update() non-2xx partial restart shows reason and restarting suffix')`:
   body `{ code: 'update_failed', error: 'update failed: qwen4 (metadata_failed)', failed: { gem: 'qwen4', code: 'metadata_failed', reason: 'http_404' }, restart: true, installed: [{ gem: 'citri', version: '0.2.6' }] }`
   → `updateMessage === 'Update failed: qwen4 (metadata_failed) — http_404; restarting to activate installed gems'`;
   `error === null`.
4. New `test('update() non-2xx failure with reason but no restart appends only the reason')`
   → `'Update failed: qwen4 (metadata_failed) — http_404'`.
5. Existing table test (`Update failed: citri (install_failed)` etc.) unchanged.
6. RED on current code: messages lack suffix / `Already up to date`.

**GREEN (implementation, `frontend/src/lib/controls.js`):**

`update()` per D-F. No other change in `controls.js` (busy/holding/polling
untouched).

**Verify**:
`cd frontend && node --test test/controls.test.js`, then full
`cd frontend && npm test`.

## Waves summary (execution order)

| Wave | Tasks | Files (disjoint within wave) |
|------|-------|------------------------------|
| 1 | 17-01 | `lib/citri/dashboard/updater.rb`, `test/updater_test.rb` |
| 2 | 17-02, 17-03 | `lib/citri/dashboard/server.rb`, `test/server_test.rb` · `lib/citri/router.rb`, `test/router_test.rb` |
| 3 | 17-04, 17-05 | `frontend/src/lib/derive.js`, `frontend/src/lib/InfoView.svelte`, `frontend/test/derive.test.js`, `frontend/test/info-view.test.js` · `frontend/src/lib/controls.js`, `frontend/test/controls.test.js` |

## <success_criteria>

1. **Updater (17-01)**: when version + local `.gem` SHA-256 equal the RubyGems
   target, the gem is skipped with an `unchanged` step, no `.gem` download, no
   `gem install`; `verifying` detail is `same|diff|update|unknown cur=… tgt=… sha=…`;
   metadata/download failures carry a whitelisted reason token (`code (reason)` in
   the failed step, `reason:` in `failed`), no exception message/URL leaks;
   `Updater#update` still never raises; existing invariants intact.
2. **Server (17-02)**: journal entries carry `gem`; `UPDATE_JOURNAL_MAX == 64`;
   no duplicated `failed` entry; `log_tail` present for every failure (synthesized
   or install stderr, bounded + scrubbed); partial failure → `ok:false +
   restart:true + installed:[...] + failed:{gem,code,reason?}` with one restart
   fired after the reply; success with only unchanged gems → `restart:false`, no
   restart; timeout with ready gems → partial restart; status `update` carries
   `duration`; `AUDIT_KEYS`/`CODES`/`UPDATE_TIMEOUT`/`UPDATE_PHASES` unchanged and
   audit remains code-only without token/URL/path.
3. **Router (17-03)**: HTTP `/control/action` preserves a non-empty daemon
   `error` string and passes `failed`/`installed`/`restart` through; falls back
   to `code` when absent/non-string; status mapping unchanged.
4. **Frontend (17-04, 17-05)**: `UPDATE_STEP_LABELS` has six frozen steps incl.
   `unchanged: 'Unchanged'`; `updatePhaseSummary` produces the exact strings of
   D-F; InfoView shows gem + step + detail and the unambiguous phase line; controls
   surfaces `Already up to date`, reason suffix, and partial-restart suffix.
5. **Tests**: genuine RED then GREEN observed in Docker `ruby:3.3` for 17-01/17-02/17-03
   and `node --test` for 17-04/17-05; final `test/updater_test.rb`,
   `test/server_test.rb`, `test/router_test.rb` green; `frontend npm test` green;
   full Ruby suite status reported honestly (missing-build caveat if applicable).
6. **Scope fences**: only the nine listed files change; no `rubygems.rb`,
   `proxy.rb`, `CODES`, `AUDIT_KEYS`, docs/CHANGELOG, new endpoint, or
   deploy/push/PR/merge/tag/release changes.

## Verification checklist

- `git diff --stat <base>..HEAD` lists only the nine in-scope files.
- `grep -n "UPDATE_JOURNAL_MAX" lib/citri/dashboard/server.rb` → `64`.
- `grep -n "unchanged" frontend/src/lib/derive.js` → label present.
- `grep -n "updatePhaseSummary" frontend/src/lib/InfoView.svelte` → used.
- `grep -n "checksums.yaml" lib/` → nothing (source resolved to `spec.cache_file`).
- `grep -n "e.message\|\.message" lib/citri/dashboard/updater.rb` → no exception
  message reaches result/detail/reason (only outer-rescue reply/audit in server
  untouched path).
- Docker/Node failure is a blocker: stop and report; never claim green without output.

## Open points (for PO/PM, non-blocking for execution)

1. **PO-D3 source correction (evidence-backed)**: `checksums.yaml.gz` is not
   written on disk by RubyGems 3.5.22; the plan uses `spec.cache_file` (cached
   `.gem`, SHA-256 = API `sha`) with the agreed "unknown → install" fallback.
   The PO's intent (compare local SHA of the `.gem`, skip only when identical) is
   unchanged; the named artifact is corrected by probe evidence. If the PO wants
   the literal `checksums.yaml.gz` lookup instead, it cannot match the published
   `.gem` SHA (it hashes `data.tar.gz`/`metadata.gz`) — no action recommended.
2. **Router error-string preservation** touches `lib/citri/router.rb` (not in the
   diagnostic's §6 table) because `server_reply` overwrote `error` with `code`;
   without it the PO #2 requirement ("error names the failing element") is not
   met in the toast. `proxy.rb` (same override, not on the monolith path) is
   deliberately left out.
3. **`duration` on `/control/status`** is a new additive field in the `update`
   block (absent when no update ran); no existing test pins exact update-block
   key sets.
4. `STATE.md` / `ROADMAP.md` / `CHANGELOG.md` are not edited by this plan;
   CHANGELOG entry (policy: one per PR under `## Unreleased`) is a PR-time task.

## Ponytail scope notes (deliberately skipped)

- No `rubygems.rb` change: reason tokens derive from exception classes/messages
  already raised by the hardened client; the client stays untouched.
- No `proxy.rb` change: `Proxy#server_action` is not on the monolith
  `/control/action` path (router `server_route` handles it); same override left
  as-is to keep the diff minimal — follow-up only if the standalone dashboard
  proxy becomes a live path.
- No new endpoint, no new `CODES` entry, no `AUDIT_KEYS` change: `update_failed`
  and `timeout` already exist; restart state rides in the HTTP reply, not audit.
- No version pruning / old-gem cleanup after updates: not requested.
- No change to `INSTALL_TIMEOUT_S` (900 s), `UPDATE_TIMEOUT` (3860 s),
  `ActionGuard`, `maybe_restart` fire-once placement, or `supervisor.autoup!`.
- No change to `Recorder` / the 5-minute update-availability cache.
- No docs/CHANGELOG edit (PR-time task); no deploy/live verification/push/PR/
  merge/tag/release.
- No full SvelteKit build requirement: node `--test` is the frontend gate; the
  missing-build caveat of `rake test` is reported honestly if encountered.
