---
phase: 14-loop-guard-attribution
plan: 14-01
type: plan
wave: 1
depends_on: []
files_modified:
  - lib/citri/router/loop_guard.rb
  - test/router_loop_guard_test.rb
autonomous: true
requirements: [R-63, R-64, R-65]
---

# Phase 14 — Loop guard attribution + fragmented egress : PLAN

Worktree: `/root/workspace/citri-project/citri-dashboard/.worktrees/phase14-loop-guard`
Branch: `feat/phase14-loop-guard` (base `c341da91de264d7af42621deb5822b6ddbe3f1b0` on `dev`).
Sources of truth: `14-CONTEXT.md`, `AGENTS.md`, current source at HEAD.

This plan writes **no production code itself**. It locks the exact file-level
changes, behavior contracts, RED/GREEN tests and commands so an execution child
can implement without asking questions.

Frontmatter `files_modified` is narrowed to Task 14-01's scope fence only; it
does not authorize edits outside that task. Task 14-02 and Task 14-03 are
authorized only for the per-task `files_modified` fences listed in their own
sections below (`lib/citri/router.rb` + `test/router_test.rb` for 14-02;
`docs/ARCHITECTURE.md` + `CHANGELOG.md` for 14-03).

## Requirements traceability

The frontmatter `requirements` IDs are defined against the 14-CONTEXT.md
"Scope (locked)" bullets and ROADMAP R-63/R-64/R-65:

| ID | Requirement (14-CONTEXT.md locked scope) | Tasks |
|----|------------------------------------------|-------|
| R-63 | Request-ID correlation for loop-guard attribution (ingress carries the ID or an explicit guard event names the ID) — never infer from the next live ID. The 50-ID cap is bounded and its overflow observable. | 14-01 (id extraction), 14-02 (attribution + bounded ring + overflow), 14-03 (docs) |
| R-64 | `payloads_in` carry buffer across chunk boundaries so fragmented SSE/JSON frames parse correctly; incomplete trailing fragments are held until completed or stream end. | 14-01 (carry buffer + `finish` + sink), 14-02 (stream-end wiring in router), 14-03 (docs) |
| R-65 | Tests — interleaved guarded A + live unguarded B (B not badged, A badged); fragmented chunks (payload split across two writes); cap-overflow behavior documented and asserted. | 14-01 (fragmented tests), 14-02 (interleaving / no-id-leak / cap-overflow / stream tests) |

## <objective>

Fix loop-guard badge attribution and egress parsing without expanding scope:

1. **Attribution by request ID, never by "next live ID"** (R-63). The ingress
   decision is known before forwarding; the engine response carries the exact
   request ID the engine also reports in `/metrics` (`id` in the buffered JSON
   body or in every streaming SSE chunk — verified in `citri-core`
   `lib/citri/open_ai.rb`: `base = {id: "chatcmpl-#{SecureRandom.hex(12)}", ...}`
   is merged into the buffered response and every stream chunk, and the same
   `id` is emitted in `:start`/`:progress`/`:finish` observer events). When an
   ingress-guarded response is observed, record **that** response's `id` in a
   bounded guarded-id ring (limit 50). `project_loop_guard` badges `live` and
   `requests` rows whose `id` is in the ring. Delete `@loop_guard_pending`
   entirely: never consume a global pending counter against the next live
   snapshot ID. The ring cap stays bounded and its overflow is observable via
   `/control/status` (`loop_guard.attribution`) plus a warn-once message.
2. **Fragmented SSE/JSON egress parsing** (R-64). `LoopGuard::Egress` keeps a
   carry buffer across `feed` writes: newline-complete lines are processed
   immediately, a trailing residual is processed eagerly when it is plain text
   or complete JSON, otherwise held until completed by a later write. A new
   `Egress#finish` flushes the residual at stream end. `LoopGuardSink#finish`
   flushes the detector and emits the existing synthetic stop frames when the
   flushed fragment trips detection; `guard_egress` calls it after the streamed
   body ends.
3. **Tests** (R-65): interleaved guarded A + live unguarded B (B not badged, A
   badged), guarded response without ID never leaks to a later live request,
   fragmented SSE and JSON frames split across two writes, stream-end flush,
   cap overflow (`limit`/`tracked`/`overflow` + oldest dropped/newest kept).
4. TDD for every task: RED first (must fail for the right reason), then GREEN.

Non-goals (scope fences, must remain untouched): no hard-stop/cancellation
semantics (buffered `/v1/chat/completions` remains annotate/detect only and
returns the response unchanged; streaming stop still closes the relay with a
synthetic stop frame, no upstream cancellation API exists), no changes to
`TOOL_WINDOW`/`TOOL_REPS`/`TEXT_WINDOW`/`TEXT_REPS`, no frontend badge redesign
(the wire shape stays `loop_guarded: true` boolean; frontend files are not
touched), no new endpoint or config key, no settings/recorder/auto-update
changes, no deploy/live verification/push/PR/merge/tag/release.

## Source re-verification against HEAD (`c341da9`)

Audit claims were re-checked against current source; the issue #31 loop-guard
work and phase 13 recorder work are already merged into this branch.

| Audit claim | Status at HEAD | Evidence |
|-------------|----------------|----------|
| F1: pending counter attributed to next arbitrary live ID | **Still holds** | `lib/citri/router.rb:75` (`@loop_guard_pending = 0`), `:483-491` (`prepare_loop_guard_request` increments it), `:643-656` (`project_loop_guard` adds `live['id']` when pending positive and decrements). `router_test.rb:1342` still seeds `@loop_guard_pending`/`@loop_guarded_ids` via `instance_variable_set`, so it cannot catch interleaving. |
| F1b: 50-ID cap can silently discard attribution | **Still holds** | `lib/citri/router.rb:647` `@loop_guarded_ids.shift while @loop_guarded_ids.size > 50` (hardcoded, no counter, no warn, not observable). |
| F2: `payloads_in` has no carry buffer | **Still holds** | `lib/citri/router/loop_guard.rb:127-146` (`feed`), `:215-223` (`payloads_in` parses `chunk.lines` only). Existing tests feed complete frames; no fragmentation coverage. |
| F3: buffered path does not interrupt; streaming stop is connection closure only | **Still holds** | `lib/citri/router.rb:495-520` (`guard_egress`: Array branch only warns + `mark_stopped`, returns `result` unchanged; callable branch emits synthetic stop + `[DONE]` and raises `Stopped`). Scope stays annotation/detection. |
| Issue #31 changes | **Present; keep intact** | Tour-scoped fingerprint, `idle/warning/triggered` states, `mode`, `mark_stopped` latch, `loop_guard_payload` on `/control/status`, `LoopGuardSink` observer wiring. Audit line numbers from PR #30 head `8e0905e` are stale; behavior unchanged. |
| Existing exact status shape tests | **Need update** | `test/router_test.rb:495-509` and `:537-551` assert exact `/control/status` hashes containing `loop_guard => {enabled,ingress,egress}`; adding `attribution` requires updating both expected hashes. |

No audit claim is dropped; all three findings remain and are addressed.

## Locked design decisions (do not re-open)

- **Attribution source = response request ID.** Correlate on the `id` the
  engine returns in the response (`id` field of the buffered JSON body, or of
  the first parsed SSE/JSON payload chunk when streaming). Record only for
  requests that `prepare_loop_guard_request` marked guarded. The same `id` is
  what the engine emits in observer events and `/metrics` `live`/`requests`.
  No client header, no body rewriting marker, no new upstream contract.
- **Never infer from live.** `project_loop_guard` only reads the guarded-id
  ring; it never adds IDs and never consumes a pending counter. If a guarded
  request's response has no parseable `id` (transport error, synthetic
  `{"error": ...}` 503, malformed body), no attribution is recorded — never
  fall back to the next live ID. Honest limitation, documented in 14-03.
- **Prepare returns the guarded verdict.** `prepare_loop_guard_request(body)`
  becomes private helper returning `[body, guarded]` (Ruby two-element array):
  `[body, false]` when disabled or not guarded; annotated body + `true` when
  guarded; `rescue StandardError` → `[body, false]`. Only `routed_forward`
  calls it.
- **Guarded-id ring** (`Server`):
  - Constant `LOOP_GUARD_IDS_LIMIT = 50`.
  - State: `@loop_guarded_ids = []`, `@loop_guard_overflow = 0`,
    `@loop_guard_overflow_warned = false`, `@loop_guard_mutex = Mutex.new`.
    Delete `@loop_guard_pending`.
  - `record_loop_guard_id(id)`: ignore unless `id.is_a?(String)`, non-empty,
    `bytesize <= 256`. Under mutex: delete any existing equal entry (move to
    newest), push; if `size > LOOP_GUARD_IDS_LIMIT`, `shift` oldest,
    `@loop_guard_overflow += 1`, and on the first overflow warn once
    `"citri-server: loop guard guarded-id cap (#{LOOP_GUARD_IDS_LIMIT}) reached; oldest attribution dropped"`. Rescue
    `StandardError` → `nil`.
  - `project_loop_guard(snap)`: copy IDs under mutex; badge `live['loop_guarded'] = true`
    when `live['id']` is in the copy; badge each `requests` row whose `id` is
    in the copy; never add/remove IDs, never add a top-level `loop_guarded`.
    Keep the existing `rescue StandardError → nil`.
  - `/control/status` `loop_guard` payload gains one additive key:
    `'attribution' => { 'limit' => 50, 'tracked' => <ring size>, 'overflow' => <evictions count> }`
    (read under the mutex). All existing keys (`enabled`, `ingress`, `egress`)
    unchanged.
- **Response-ID capture** in `LoopGuard::Egress`: `attr_reader :request_id`;
  first non-empty String `'id'` in a parsed Hash payload wins; cleared by
  `reset`. Parsing reuses the new carry-buffer pipeline so a first SSE chunk
  whose JSON is split across writes still yields the ID once completed.
- **Carry-buffer contract** (`LoopGuard::Egress`):
  - `initialize`: `@carry = +''`.
  - `feed(text_chunk)`: return `:stop` if stopped; append `text_chunk.to_s` to
    `@carry`; process complete newline-terminated lines immediately; for the
    residual after the last `"\n"`, process it eagerly if it is **not**
    JSON-looking (`stripped` after optional `\A(data:\s?)` prefix does not
    start with `{` or `[`) **or** if it already parses as complete JSON;
    otherwise keep it in `@carry`. Process units through the existing
    tool-signature and text-token detection loops in the same order with the
    same return semantics.
  - `finish`: return `:stop` if stopped; process the remaining `@carry` as one
    final unit (parsed if valid JSON, else the existing raw
    `strip_data_prefix` fallback) and clear it.
  - `reset`: also clears `@carry` and `@request_id`.
  - Existing constants and thresholds unchanged. Plain text without JSON shape
    is still processed eagerly (no new plain-text token re-windowing).
- **`LoopGuardSink` finish + on_id**:
  - `initialize(out, detector, observer = nil, on_id: nil)` (positional args
    unchanged, new keyword optional).
  - `write(chunk)`: unchanged feed/stop behavior, plus after feeding call
    `capture_id` (before raising `Stopped`), so a chunk that both carries the
    ID and trips egress still records the ID.
  - `finish`: return `nil` if already stopped; call `@detector.finish`; capture
    id; if it returned `:stop`, emit the same synthetic stop sequence
    (`observer&.mark_stopped`, `finish_reason: 'stop'` frame, `data: [DONE]`,
    `@stopped = true`, `raise Stopped`). Return `nil` otherwise.
  - `capture_id` (private): if `on_id` given and `detector.respond_to?(:request_id)`
    and `request_id` non-nil and different from the last captured one, store it
    and invoke `on_id.call(id)`; rescue `StandardError` → nil.
  - Extract the duplicated synthetic-stop sequence into private `stop_stream!`
    used by both `write` and `finish`.
- **Router streaming wiring**: `guard_egress(result, guarded: false)`:
  - Return `result` unless loop guard enabled.
  - Callable body: build `LoopGuardSink` with
    `on_id: guarded ? ->(id) { record_loop_guard_id(id) } : nil`; inside the
    returned `Kernel.proc`, `body.call(sink)`, then `sink.finish`, rescuing
    `LoopGuard::Stopped` → `nil` (same wrapper shape as today).
  - Array body: `joined = body.join`; feed detector; if not stopped call
    `detector.finish`; record `detector.request_id` when `guarded` and present;
    if stopped, emit the existing warn and `@loop_guard_egress.mark_stopped`;
    return `result` unchanged. Keep the outer `rescue StandardError → result`.
- **Frontend**: untouched. The wire shape remains `loop_guarded: true` on
  `live` and matching `requests` rows, which existing consumers already read
  strictly (`=== true`). No frontend test run is required for this phase
  (node tests only when frontend files are touched).
- **Audit-vs-execution honesty**: existing test
  `test_metrics_projection_marks_only_matching_guarded_request_and_live` is
  rewritten to drive attribution through a real guarded request + response ID
  (no `instance_variable_set`); its main RED coverage comes from the new
  interleaving and no-ID-leak tests, while the rewritten test remains a
  contract lock.

## Verification environment (mandatory)

- No Ruby on this host. Ruby tests run **only** inside Docker `ruby:3.3`.
- Dependency-install failure (rubygems timeout / no network / no IPv4 egress),
  missing Docker daemon, or a container error is a **blocker**: stop, report it,
  never fall back to host Ruby, never claim a test passed without observed
  output.
- Primary commands (mirror Phase 13 / CI: `gem install` only, no bundler, so the
  gemspec is not evaluated):

```bash
# Router loop-guard tests (14-01)
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase14-loop-guard:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/router_loop_guard_test.rb"

# Router tests (14-02)
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase14-loop-guard:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && ruby -Ilib -Itest test/router_test.rb"
```

- Single test name: append `-n '/pattern/'` to the `ruby` invocation.
- **Bundler alternative** (only if an executor uses `bundle install` /
  `bundle exec`): `citri-server.gemspec` raises unless
  `lib/citri/dashboard/build/index.html` exists. Create a placeholder before
  `bundle install` and remove it after (the build tree is gitignored; never
  commit it):

```bash
mkdir -p lib/citri/dashboard/build && printf '<!doctype html>\n' > lib/citri/dashboard/build/index.html
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase14-loop-guard:/w \
  -w /w ruby:3.3 bash -lc \
  "bundle install --quiet && bundle exec ruby -Ilib -Itest test/router_loop_guard_test.rb"
rm -rf lib/citri/dashboard/build
```

- Full Ruby suite (final gate):

```bash
docker run --rm \
  -v /root/workspace/citri-project/citri-dashboard/.worktrees/phase14-loop-guard:/w \
  -w /w ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

  Note: `rake test` includes `test/dashboard_build_test.rb`, `proxy_test.rb`
  and `publisher_test.rb`, which require the real built dashboard at
  `lib/citri/dashboard/build` (gitignored, absent here). Build it first if Node
  and `node_modules` are available (`cd frontend && npm ci && npm run build &&
  cd .. && rm -rf lib/citri/dashboard/build && mkdir -p lib/citri/dashboard/build
  && cp -R frontend/build/. lib/citri/dashboard/build/`); a placeholder
  `index.html` is **not** sufficient for the full suite. If the frontend build
  is unavailable, run the full suite, confirm any failures are only the known
  missing-build tests, and report that as an environment blocker — never claim
  a green full suite without observed output. At minimum both targeted files
  above must be fully green.
- Frontend tests: not required (no frontend files are touched). If a frontend
  file were touched, the scope fence is violated — revert and report.
- Executor must commit each task atomically with explicit pathspecs inside the
  worktree, and must not commit `.planning/` files (planner-only).

## <tasks>

### Task 14-01 — Egress carry buffer, stream-end flush, request-ID extraction

- **id**: 14-01
- **type**: tdd
- **requirements**: R-64, R-63 (parsing part), R-65 (fragmented tests)
- **files_modified** (scope fence): `lib/citri/router/loop_guard.rb`,
  `test/router_loop_guard_test.rb`

**RED (tests first, in `test/router_loop_guard_test.rb`):**

Add:

1. `test_egress_reassembles_fragmented_sse_tool_frames_across_writes`:
   - `egress = LoopGuard::Egress.new`; `frame = "data: #{tool_chunk}\n\n"`;
     split `frame` into two halves at `frame.length / 2`.
   - For the first two frames: `assert_equal :continue, egress.feed(first)`
     then `assert_equal :continue, egress.feed(second)`.
   - Third frame: `assert_equal :continue, egress.feed(first)` then
     `assert_equal :stop, egress.feed(second)`.
   - Fails on current code (fragments never parse as payloads → no tool
     signatures → returns `:continue`).
2. `test_egress_reassembles_fragmented_json_tool_frames_across_writes`:
   - Same split/repeat pattern over `chunk = tool_chunk` (raw JSON, no `data:`
     prefix, no newline): two frames continue, third frame's second half
     returns `:stop`. Fails on current code for the same reason.
3. `test_egress_reassembles_fragmented_sse_text_window_across_writes`:
   - `sequence = Array.new(LoopGuard::TEXT_WINDOW) { |i| "token#{i}" }.join(' ')`;
     `frame = "data: #{JSON.generate(choices: [{ delta: { content: sequence } }])}\n\n"`;
     split halves. After 3 full fragmented frames continue; on the 4th frame
     the completing half returns `:stop`.
   - **RED status: conditional / characterization.** On unmodified code the
     4th-frame `:stop` may or may not fire accidentally depending on how the
     JSON fragments align into token windows. Treat this test as a
     characterization/contract lock (Phase 13 precedent: 13-04/13-05/13-07
     reclassified when RED was not observable); it is NOT a mandatory RED
     signal. Record the observed pre-change result honestly (fail or pass) in
     the RED-evidence notes and require GREEN after the carry buffer.
4. `test_egress_finish_flushes_incomplete_trailing_fragment_at_stream_end`:
   - `egress`; `sequence` as above; `3.times { assert_equal :continue,
     egress.feed(sequence + ' ') }` (72 tokens); `assert_equal :continue,
     egress.feed("{#{sequence}")` (JSON-looking incomplete fragment is held);
     `assert_equal :stop, egress.finish`.
   - RED on current code: `NoMethodError` for `finish`; also locks the
     "held until completed or stream end" rule.
5. `test_egress_request_id_is_captured_from_sse_and_fragmented_payloads`:
   - `frame = "data: #{JSON.generate(id: 'chatcmpl-aaa', choices: [])}\n\n"`;
     split halves: after first half `assert_nil egress.request_id`; after
     second `assert_equal 'chatcmpl-aaa', egress.request_id`; feed another
     payload with `id: 'chatcmpl-bbb'` → stays `'chatcmpl-aaa'` (first wins);
     `egress.reset` → `assert_nil egress.request_id`.
   - RED on current code: no `request_id` reader.
6. `test_loop_guard_sink_flushes_carry_on_finish_and_captures_id`:
   - Use `StringIO.new` as `out`, a fresh `Egress`, and a second `Egress` as
     observable `observer` (it exposes `mark_stopped`/`state`).
   - Case A (ID callback): `seen = []; sink = LoopGuard::LoopGuardSink.new(out,
     detector, nil, on_id: ->(id) { seen << id })`; write an SSE frame with
     `id: 'chatcmpl-sink'` split across two writes → `seen == ['chatcmpl-sink']`
     exactly once; second chunk with same id does not call `on_id` again.
   - Case B (finish flush): fresh detector/sink/observer/StringIO; write
     `sequence + ' '` three times (continue), then `"{#{sequence}"` (held, no
     stop output yet); `assert_raises(LoopGuard::Stopped) { sink.finish }`;
     `out.string` contains `"finish_reason"` stop frame and `"data: [DONE]"`;
     `observer.state == 'triggered'`; a second `sink.finish` returns nil
     without raising or writing again.
   - RED on current code: `LoopGuardSink` has no `finish` and rejects the
     `on_id:` keyword.

**GREEN (implementation, `lib/citri/router/loop_guard.rb`):**

1. `Egress`: add `attr_reader :request_id`; initialize `@carry = +''`,
   `@request_id = nil`; update `reset` to clear both.
2. `Egress#feed`: append `text_chunk.to_s` to `@carry`, call
   `process_carry(flush: false)`; return `:stop` if already stopped; rescue
   `StandardError` → `:continue`.
3. Add `Egress#finish`: return `:stop` if stopped; `process_carry(flush: true)`;
   rescue `StandardError` → `:continue`.
4. Add private `process_carry(flush:)`:
   - `flush: true`: one unit from the whole `@carry` when non-empty, clear.
   - `flush: false`: slice complete lines ending `"\n"` out of `@carry` into
     units; residual: `stripped = residual.strip.sub(/\Adata:\s?/, '')`; if
     residual non-empty and (`!stripped.start_with?('{', '[')` or
     `JSON.parse(stripped)` succeeds) move residual into units and clear
     `@carry`; otherwise leave it buffered.
   - **Do not "fix" eager plain-text processing.** If a write boundary falls
     inside the `'data: '` prefix (e.g. residual `"da"`), after the failed
     prefix strip it does not look like JSON and is processed eagerly as plain
     text instead of held. That matches the locked contract ("plain text
     processed eagerly"); add a short code comment stating this so a later
     reader does not change it to hold plain text.
   - For each unit call `extract(unit)`, feed tools first (append, trim
     `TOOL_WINDOW`, `return stop if consecutive_tools >= TOOL_REPS`), then
     tokens (`text.scan(/\w+/)`, append, trim `TEXT_WINDOW * TEXT_REPS`,
     `return stop if repeated_text?`) — identical ordering/limits as today.
5. `Egress#extract`: when iterating payload hashes, before choices processing,
   set `@request_id = payload['id']` once when `@request_id.nil?` and
   `payload['id'].is_a?(String)` and non-empty. Leave `payloads_in`,
   `strip_data_prefix`, `content_text`, tool helpers unchanged.
6. `LoopGuardSink`: add `on_id: nil` keyword; add `@captured_id = nil`; add
   `capture_id` private helper; add public `finish`; extract current synthetic
   stop sequence into private `stop_stream!`; call `capture_id` in `write`
   after `@detector.feed(chunk)` (including on the stop path) and in `finish`
   after `@detector.finish`. Keep `write`'s rescue around `@detector.feed`
   (a detector exception must not break relay).

**Verify**: run `test/router_loop_guard_test.rb` in Docker before the change
(RED: new fragmented tests fail, `finish`/`request_id`/`on_id` missing), then
after implementation (GREEN: 0 failures). Do not change constants.

**Acceptance criteria**:
- Fragmented SSE/JSON frames split across two writes are reassembled and
  detected; incomplete trailing JSON fragments are held and flushed by
  `finish`; complete JSON without newline and plain text still process eagerly.
- `Egress#request_id` yields the first response `id`; `reset` clears it.
- `LoopGuardSink#finish` emits synthetic stop frames and marks the observer
  when the flushed fragment trips; `on_id` fires once per distinct id.
- `TOOL_WINDOW 10 / TOOL_REPS 3 / TEXT_WINDOW 24 / TEXT_REPS 4` unchanged.

**Commit**:
`git add lib/citri/router/loop_guard.rb test/router_loop_guard_test.rb && git commit -m "fix(loop-guard): reassemble fragmented egress frames and expose request id"`

---

### Task 14-02 — Router attribution by response request ID; bounded ring; tests

- **id**: 14-02
- **type**: tdd
- **requirements**: R-63, R-65, R-64 (stream-end wiring)
- **depends_on**: 14-01
- **files_modified** (scope fence): `lib/citri/router.rb`, `test/router_test.rb`

**RED (tests first, in `test/router_test.rb`):**

`/control/status` requires a `server_handler:` bridge; without it the route
returns `503 { 'error' => 'control unavailable' }` (`lib/citri/router.rb:130`)
and `loop_guard` is absent (`router.rb:146` merges it only when the reply is a
Hash). Every test below that calls `GET /control/status` (tests 2, 3, 5) MUST
build its server with the same bridge-lambda pattern used by the existing
`test_control_status_egress_state_reflects_a_real_forwarded_stream_stop`
(`test/router_test.rb:1289-1299`):

```ruby
bridge = ->(_action, _backend, _confirm) do
  { ok: true, action: 'status',
    backends: [{ 'backend' => 'muse', 'unit' => 'citri-muse.service', 'state' => 'active', 'active' => true }] }
end
# ... build_server(supervisor: supervisor, server_handler: bridge, forwarder: forwarder, ...)
```

Add a test-local path-aware forwarder class next to `FakeForwarder` (completions
and `/metrics` need different canned responses on one server instance):

```ruby
# Forwarder answering/completion vs /metrics by path (loop-guard attribution tests).
class PathForwarder
  attr_reader :calls

  def initialize(&block)
    @block = block
    @calls = []
  end

  def forward(port, path, method:, headers: {}, body: nil, stream: false, host: '127.0.0.1')
    @calls << { port: port, path: path, method: method, body: body, stream: stream, host: host }
    @block.call(path, body, @calls.size)
  end
end
```

Add tests:

1. `test_interleaved_guarded_request_a_badged_while_live_unguarded_b_is_not`:
   - Closure `completion_ids = []`; `forwarder = PathForwarder.new do |path, _body, _n|`:
     - `/v1/chat/completions`: `id = format('chatcmpl-req%d', completion_ids.size + 1)`;
       push id; return `[200, { 'content-type' => 'application/json' },
       [JSON.generate(id: id, choices: [])]]`.
     - `/metrics`: `[200, { 'content-type' => 'application/json' },
       [JSON.generate(live: { id: 'chatcmpl-live-b', busy: true },
                      requests: [{ id: 'chatcmpl-live-b' },
                                 { id: completion_ids.last },
                                 { id: completion_ids.first }])]]`.
   - Server: `build_server(supervisor: FakeSupervisor.new('muse' => { state: 'ready', port: 9123, models: ['muse'] }), forwarder: forwarder, loop_guard_enabled: true, loop_guard_threshold: 2, loop_guard_similarity: 0.9)`.
   - Send the same prompt body twice: first unguarded (id `chatcmpl-req1`),
     second guarded (annotated body includes `LoopGuard::LOOP_MESSAGE`, id
     `chatcmpl-req2` = A). Assert `completion_ids == %w[chatcmpl-req1 chatcmpl-req2]`
     and the second forwarded body was annotated.
   - `GET /metrics`; parse:
     - `parsed['live']['id'] == 'chatcmpl-live-b'`;
       `refute parsed['live'].key?('loop_guarded')` (B not badged);
     - `refute parsed.key?('loop_guarded')`;
     - row for `chatcmpl-live-b`: `refute row.key?('loop_guarded')`;
     - row for `chatcmpl-req1`: `refute row.key?('loop_guarded')`
       (unguarded response id never recorded);
     - row for `chatcmpl-req2`: `assert_equal true, row['loop_guarded']`
       (A badged).
   - RED on current code: pending counter is consumed by live B → B badged and
     A row not badged.
2. `test_guarded_response_without_id_is_not_attributed_to_a_later_live_request`:
   - `PathForwarder`: completions returns `[200, { 'content-type' => 'application/json' }, ['{"ok":true}']]`
     (no `id`); `/metrics` returns `live: { id: 'chatcmpl-live-b', busy: true }`,
     `requests: [{ id: 'chatcmpl-live-b' }]`.
   - Threshold 2; send same prompt twice (second guarded, no response id);
     build the server with `server_handler: bridge` (status bridge lambda as
     above, same pattern as
     `test_control_status_egress_state_reflects_a_real_forwarded_stream_stop`).
     `GET /metrics` → live has no `loop_guarded`, row has no `loop_guarded`,
     top level has no `loop_guarded`.
   - `GET /control/status` → `loop_guard['attribution']` equals
     `{ 'limit' => 50, 'tracked' => 0, 'overflow' => 0 }` (nothing recorded).
   - RED on current code: pending consumed by live B → B badged.
3. `test_loop_guard_attribution_ring_is_bounded_with_observable_overflow`:
   - Threshold 1 (`loop_guard_threshold: 1`, similarity 0.9) so every request is
     guarded; closure `issued = []`; `PathForwarder`:
     - completions: `id = format('chatcmpl-g%02d', issued.size + 1); issued << id`;
       return JSON response with that `id`.
     - `/metrics`: `[200, headers, [JSON.generate(live: nil, requests: issued.reverse.map { |id| { id: id } })]]`.
   - Build the server with `server_handler: bridge` (status bridge lambda as
     above, same pattern as
     `test_control_status_egress_state_reflects_a_real_forwarded_stream_stop`).
   - Capture `$stderr` with `StringIO` around 51 identical
     `/v1/chat/completions` calls (`old = $stderr; $stderr = StringIO.new; ...
     err = $stderr.string; $stderr = old`), then assert:
     - `issued.size == 51` and every forwarded body carries
       `LOOP_MESSAGE` (guarded);
     - warning emitted once: `err.scan(/guarded-id cap \(50\)/).size == 1`
       (message text per locked design);
     - `GET /control/status` → `loop_guard['attribution'] ==
       { 'limit' => 50, 'tracked' => 50, 'overflow' => 1 }`;
     - `GET /metrics` → row `chatcmpl-g01` has no `loop_guarded`;
       rows `chatcmpl-g02`..`chatcmpl-g51` all have `loop_guarded == true`.
   - RED on current code: status has no `attribution` key; old mechanism only
     records IDs on snapshots and has no overflow counter/warn.
4. `test_guarded_streaming_response_id_is_attributed_without_stealing_live`:
   - `PathForwarder`: completions returns `[200, { 'content-type' => 'text/event-stream' },
     ->(out) { out.write("data: #{JSON.generate(id: 'chatcmpl-stream-a', choices: [{ delta: { content: 'hi' } }])}\n\n"); out.write("data: [DONE]\n\n") }]`;
     `/metrics` returns `live: { id: 'chatcmpl-live-b', busy: true }`,
     `requests: [{ id: 'chatcmpl-live-b' }, { id: 'chatcmpl-stream-a' }]`.
   - Threshold 1 → the single request is guarded; take `_status, _headers,
     relay = server.call(env_for('/v1/chat/completions', method: 'POST', body: JSON.generate(model: 'muse')))`;
     `relay.call(FakeStream.new)`.
   - `GET /metrics`: live `chatcmpl-live-b` has no `loop_guarded`; row
     `chatcmpl-live-b` no key; row `chatcmpl-stream-a` has
     `loop_guarded == true`.
   - RED on current code: pending consumed by live B → B badged, streaming A
     row not badged.
5. `test_fragmented_streaming_response_is_detected_and_stopped_end_to_end`:
   - `chunk = JSON.generate(choices: [{ delta: { tool_calls: [{ function: { name: 'lookup', arguments: '{}' } }] } }])`;
     `frame = "data: #{chunk}\n\n"`; split into `first`/`second` halves.
   - `FakeForwarder.new([200, { 'content-type' => 'text/event-stream' },
     ->(out) { 3.times { out.write(first); out.write(second) } }])`; server with
     `server_handler: bridge` (status bridge lambda as above, same pattern as
     `test_control_status_egress_state_reflects_a_real_forwarded_stream_stop`)
     and `loop_guard_enabled: true`; call completions and `relay.call(FakeStream.new)`.
   - Assert `out.writes.count { |d| d.include?('finish_reason') && d.include?('stop') } == 1`,
     `out.writes.count { |d| d.include?('data: [DONE]') } == 1`, and
     `GET /control/status` → `loop_guard['egress'] == 'triggered'`.
   - RED on current code: fragmented frames never parse → no synthetic stop,
     egress stays idle.
6. Rewrite existing `test_metrics_projection_marks_only_matching_guarded_request_and_live`
   (currently lines ~1342-1358, seeds `@loop_guard_pending`/`@loop_guarded_ids`
   with `instance_variable_set`) to drive a real guarded request:
   - `PathForwarder`: completions returns response `id: 'chatcmpl-guarded'`;
     `/metrics` returns `live: { id: 'chatcmpl-guarded', busy: true }`,
     `requests: [{ id: 'chatcmpl-guarded' }, { id: 'chatcmpl-other' }]`.
   - Threshold 1; send one guarded completion; `GET /metrics`; keep the same
     assertions: `live.loop_guarded == true`, `requests[0].loop_guarded == true`,
     `requests[1]` has no `loop_guarded` key, top-level no `loop_guarded`.
   - Note in the plan/summary: this rewritten test is a contract lock (it
     passes on old code when live id happens to match); the RED evidence for
     R-63 comes from tests 1, 2, 3 and 4 above.
7. Update existing exact-hash `/control/status` tests
   `test_control_status_non_hash_supervisor_table_is_unchanged` (lines ~495-509)
   and `test_control_status_without_supervisor_table_is_unchanged` (~537-551):
   expected `'loop_guard'` becomes
   `{ 'enabled' => true, 'ingress' => 'idle', 'egress' => 'idle',
      'attribution' => { 'limit' => 50, 'tracked' => 0, 'overflow' => 0 } }`.

**GREEN (implementation, `lib/citri/router.rb`):**

1. Add constant `LOOP_GUARD_IDS_LIMIT = 50` on `Server` (near other constants).
2. `initialize`: replace `@loop_guard_pending = 0` with `@loop_guarded_ids = []`,
   `@loop_guard_overflow = 0`, `@loop_guard_overflow_warned = false`,
   `@loop_guard_mutex = Mutex.new`. Keep `@loop_guarded_ids` initialization
   semantics (empty array) and `@loop_guard_egress`.
3. `prepare_loop_guard_request(body)`: return `[body, false]` unless enabled;
   `guarded = @loop_guard_ingress.check(body)`; return `[body, false]` unless
   guarded; return `[@loop_guard_ingress.annotate(body), true]`; rescue
   `StandardError` → `[body, false]`.
4. `routed_forward`: `body, guarded = prepare_loop_guard_request(body)`; pass
   `guard_egress(result, guarded: guarded)`.
5. `guard_egress(result, guarded: false)`: implement the locked design:
   - callable branch: inside the `Kernel.proc`, create sink with
     `observer = @loop_guard_egress` and `on_id: guarded ? ->(id) { record_loop_guard_id(id) } : nil`;
     `begin body.call(sink); sink.finish; rescue LoopGuard::Stopped; nil end`.
   - Array branch: `joined = body.join`; `stopped = detector.feed(joined) == :stop`;
     `stopped = detector.finish == :stop unless stopped`;
     `record_loop_guard_id(detector.request_id) if guarded && detector.request_id`;
     if stopped warn same message as today and `@loop_guard_egress.mark_stopped`;
     return `result` (never alter the buffered response body).
   - keep outer `rescue StandardError; result; end`.
6. Add private `record_loop_guard_id(id)` per locked design (string guard,
   dedupe/move-to-newest, shift oldest beyond limit, overflow counter, warn
   once, mutex, rescue StandardError nil).
7. Rewrite `project_loop_guard(snap)` per locked design (copy IDs under mutex;
   badge `live` and `requests` rows; no adding/decrementing; keep rescue).
8. `loop_guard_payload`: add `'attribution'` with `limit`, `tracked`,
   `overflow` read under `@loop_guard_mutex`; keep `enabled`/`ingress`/`egress`.
9. Delete every reference to `@loop_guard_pending` (grep must return nothing).

**Verify**: RED then GREEN via `test/router_test.rb` in Docker, then re-run
`test/router_loop_guard_test.rb` (14-01 must stay green). Existing tests
`test_control_status_exposes_loop_guard_state_enabled_and_per_mode`,
`test_control_status_egress_state_reflects_a_real_forwarded_stream_stop`,
`test_loop_guard_ingress_annotates_fifth_similar_prompt_when_enabled`,
`test_loop_guard_egress_stream_writes_done_frame_and_closes_cleanly` must stay
green unchanged.

**Acceptance criteria**:
- No `@loop_guard_pending`, no "next live ID" consumption in `router.rb`.
- Guarded request attribution comes only from its response `id`; unguarded live
  B is never badged; guarded response without id records nothing and leaks
  nothing.
- Guarded-id ring bounded at 50 with dedupe; overflow increments once per
  eviction, warns once, and is visible at
  `GET /control/status` → `loop_guard.attribution = {limit, tracked, overflow}`;
  oldest IDs lose badges, newest 50 keep them.
- Fragmented streaming response stop works end-to-end and sets
  `/control/status` egress to `triggered`.
- Buffered completions are never interrupted; streaming stop remains synthetic
  stop frames + connection close (honest limits unchanged).

**Commit**:
`git add lib/citri/router.rb test/router_test.rb && git commit -m "fix(router): correlate loop-guard badges by response request id"`

---

### Task 14-03 — Narrow docs: honest attribution + fragmentation semantics

- **id**: 14-03
- **type**: docs
- **requirements**: R-63, R-64, R-65 (documentation of overflow + honest limits)
- **depends_on**: 14-01, 14-02
- **files_modified** (scope fence): `docs/ARCHITECTURE.md`, `CHANGELOG.md`

**Action (no scope expansion):**

1. `docs/ARCHITECTURE.md` (narrow edits to the existing loop-guard mentions):
   - Data flow item 5/6: state that the ingress guard marks the request and the
     router attributes the badge from the guarded response's own request ID
     (not from the next live snapshot), and that egress parsing reassembles
     fragmented SSE/JSON frames across chunks with a trailing-fragment flush at
     stream end. Note that non-JSON-looking residuals (including a write split
     inside a `data: ` prefix) are still processed eagerly as plain text, not
     held; only JSON-looking residuals are buffered.
   - Metrics snapshot paragraph: `project_loop_guard` badges `live` and
     `requests` rows whose id matches a recorded guarded response id; the
     bounded guarded-id ring holds 50 entries and `/control/status`
     `loop_guard.attribution` exposes `{limit, tracked, overflow}`.
   - Honest limits sentence (must explicitly say the guard is not a hard stop):
     buffered `/v1/chat/completions` responses are annotated/detected only and
     returned unchanged; streaming stop emits a synthetic `finish_reason: stop`
     frame plus `data: [DONE]` and closes the relay connection, but there is no
     upstream cancellation API so the engine keeps generating.
   - Key abstractions table: `LoopGuard` row mentions carry buffer +
     `request_id` extraction; `Server` row stays accurate (no pending counter).
2. `CHANGELOG.md` under `## Unreleased` (existing sections; do not bump a
   version):
   - `### Fixed`: loop-guard badges now correlate on the guarded request's own
     response id instead of the next live snapshot id; guarded-id ring bounded
     at 50 with observable `overflow` on `/control/status`
     `loop_guard.attribution`; fragmented SSE/JSON egress frames are
     reassembled across writes and trailing fragments flushed at stream end.
   - Keep the honest-limit wording if mentioned: no hard stop for buffered
     completions / no upstream cancellation for streaming stop.

**Verify**: `git diff -- docs/ARCHITECTURE.md CHANGELOG.md` shows only these
narrow bullets; no other documentation files, no public-doc mention of Gitea or
private infrastructure, no version bump.

**Acceptance criteria**:
- Docs never describe the loop guard as a hard stop; they state the buffered
  and streaming honest limits.
- Attribution semantics (response-id correlation, 50 cap, overflow surface) and
  fragmented-frame handling are documented.

**Commit**:
`git add docs/ARCHITECTURE.md CHANGELOG.md && git commit -m "docs: loop-guard attribution and fragmented egress limits"`

## <verification>

Execution order: 14-01 → 14-02 → 14-03 (serial). Each task commits atomically
with the explicit pathspecs listed above; never `git add -A`; never commit
`.planning/` files (planner-only), never touch `frontend/**` files, never
push/PR/merge/tag/release.

1. RED evidence: for each `type: tdd` task run the Docker command before the
   implementation change and record the failing test names/assertions.
   A test failing for the wrong reason (LoadError, typo, missing helper) is not
   RED; fix the test first. `test_egress_reassembles_fragmented_sse_text_window_across_writes`
   (14-01 test 3) is explicitly **conditional/characterization** (Phase 13
   precedent: 13-04/13-05/13-07 reclassified when RED was not observable):
   record whether it fails or passes on unmodified code, and do not block on
   it being a required RED signal — it must be green after the carry buffer.
2. GREEN evidence per task: same command, 0 failures.
3. Re-run `test/router_loop_guard_test.rb` after 14-02 and `test/router_test.rb`
   after any 14-03-only change (docs task expects no test diff).
4. Full Ruby suite (final gate) via the Docker `rake test` command in
   "Verification environment"; note the missing-built-frontend caveat honestly
   if the build tree cannot be produced. Never claim an unrun test passed.
5. Static scope checks (git worktree):
   - `git diff --stat c341da9` lists only:
     `lib/citri/router/loop_guard.rb`, `lib/citri/router.rb`,
     `test/router_loop_guard_test.rb`, `test/router_test.rb`,
     `docs/ARCHITECTURE.md`, `CHANGELOG.md`
     (plus `.planning/phases/14-loop-guard-attribution/` artefacts).
   - `grep -n "@loop_guard_pending" lib/citri/router.rb test/router_test.rb`
     returns nothing.
   - `grep -n "LOOP_GUARD_IDS_LIMIT\|attribution\|record_loop_guard_id" lib/citri/router.rb`
     shows the bounded ring, status attribution and recording helper.
   - `grep -n "def finish\|request_id\|@carry\|on_id" lib/citri/router/loop_guard.rb`
     shows the carry buffer, stream-end flush and ID capture.
   - `grep -n "TOOL_WINDOW\|TOOL_REPS\|TEXT_WINDOW\|TEXT_REPS" lib/citri/router/loop_guard.rb`
     shows unchanged constants (`10`, `3`, `24`, `4`).
   - `grep -n "loop_guard" frontend/src/lib/derive.js frontend/src/lib/LiveView.svelte frontend/src/lib/RequestsView.svelte`
     remains untouched (`git diff c341da9 -- frontend/` is empty).
6. Dependency-install failure (rubygems timeout / no network / no IPv4 egress),
   missing Docker daemon, or missing Node/build for the full suite is a
   **blocker**: stop and report it; never run host Ruby; never claim green
   without observed output.

## <success_criteria>

1. Guarded badges are attributed solely by the guarded request's own response
   request ID (buffered JSON or streamed chunk), never by consuming the next
   live snapshot ID; interleaved guarded A + live unguarded B badges A only;
   guarded response without an ID leaves later live requests unbadged.
2. Guarded-id ring is bounded at 50 (deduped, oldest evicted), overflow count
   increments, warns once, and is observable at `/control/status`
   `loop_guard.attribution {limit, tracked, overflow}`; existing
   `enabled/ingress/egress` keys and status tests stay valid (exact-hash tests
   updated).
3. `LoopGuard::Egress` reassembles fragmented SSE/JSON frames across writes
   (tests split payloads across two writes), holds incomplete trailing
   fragments, flushes them at stream end (`finish`), and captures the first
   response `id`; fragmented streaming stop works end-to-end through
   `LoopGuardSink` and `/control/status` egress reports `triggered`.
4. Detection thresholds/constants unchanged; buffered completions are still
   never interrupted; streaming stop remains synthetic frames + relay close
   with no upstream cancellation claim.
5. TDD evidence: RED then GREEN observed for 14-01 and 14-02 in Docker
   `ruby:3.3`; 14-03 docs diff narrow; final targeted tests green and full
   suite status reported honestly (built-frontend caveat if applicable).
6. Scope fences respected: only the six listed files change; no frontend,
   recorder, settings, auto-update, new endpoint/config, deploy/push/PR/merge/
   tag/release changes; commits use explicit pathspecs inside the worktree.

## Ponytail scope notes (deliberately skipped)

- No hard-stop / upstream cancellation contract (citri v0.2.6 exposes no
  cancellation API; buffered path stays annotate/detect only). PO/upstream gate.
- No threshold/constant changes (`TOOL_WINDOW 10`, `TOOL_REPS 3`,
  `TEXT_WINDOW 24`, `TEXT_REPS 4` untouched).
- No frontend edits or badge redesign: wire shape stays `loop_guarded: true`
  boolean; frontend tests not run because frontend files are not touched.
- No new endpoint or config key: attribution/overflow rides the existing
  `/control/status` `loop_guard` object.
- No README changes (README does not document the `loop_guarded` wire field);
  docs limited to `docs/ARCHITECTURE.md` + `CHANGELOG.md`.
- No plain-text token re-windowing across arbitrary chunk boundaries: the carry
  buffer targets SSE/JSON frame completion; plain text is still processed
  eagerly as before.
- No TTL/decay or unbounded history for guarded IDs: fixed 50-entry ring with
  overflow counter and warn-once is enough for the badge window.
- No compatibility shim for the removed private `@loop_guard_pending`: only the
  old test poked it; the test is rewritten to drive real requests.
- No changes to relative ID ordering inside `project_loop_guard`: ring is
  consulted as a membership set; badge presence is boolean like before.
