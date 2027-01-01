# 13-REVIEW — Phase 13 (Recorder/live-contract) post-execute code review

Reviewer: review sub-agent (independent of executor). Scope: full diff `8e0905e..d4c9ad3`.
Method: read 13-PLAN.md (locked decisions), 13-SUMMARY.md (claims), 13-CONTEXT.md, 13-RESEARCH.md;
line review of production files (`lib/citri/dashboard/recorder.rb`, `frontend/src/lib/derive.js`,
`frontend/src/lib/LiveView.svelte`), tests (`test/recorder_test.rb`, `test/sse_test.rb`,
`test/test_helper.rb`, `frontend/test/derive.test.js`, `frontend/test/derive-hf18.test.js`),
docs (`README.md`, `CHANGELOG.md`). Independent re-runs (no trust in executor claims):
Docker `ruby:3.3` → `test/recorder_test.rb + test/sse_test.rb`: **56 runs, 676 assertions,
0 failures, 0 errors** (matches PM verification). Frontend `npm test` in worktree:
**245 pass, 2 fail — both environmental** ("npm run build must emit build/login.html /
build/index.html"; committed build output absent in worktree), matching PM report.

## Review Verdict (APPROVE WITH NOTES)

## Findings

```yaml
findings:
  - id: R1
    severity: WARNING
    file: lib/citri/dashboard/recorder.rb
    line: ~82-83
    description: >
      Stale `shortcut:` comment directly contradicts this phase's locked decision.
      It still reads "FIFO fallback approximates the slot holder until the first
      :progress; upgrade when upstream exposes slot acquisition" — but the FIFO
      fallback (`|| @queue.first` in snapshot) was deliberately DELETED in 84f3722;
      live is now idle until the first accepted :progress. A future reader could
      reintroduce the fallback believing it is current doctrine.
    required_fix: >
      Update the comment to the new contract, e.g. "shortcut: live is idle until
      the first :progress proves slot holding; no pre-progress approximation."
      Comment-only change; fold into a fix commit (PM commits). No behavior change.
    evidence: |
      snapshot: `queued = @live_id ? @queue.find { |e| e[:id] == @live_id } : nil;
      queued = nil if queued && !queued[:progressing]` — no `|| @queue.first`.

  - id: R2
    severity: INFO
    file: lib/citri/dashboard/recorder.rb
    line: ~244
    description: >
      Eviction fallback `evict = @queue.find { |e| e[:id] != @live_id } ||
      @queue.first` can evict the live/progressing entry in the pathological case
      where every queued entry carries the same id as @live_id. Consequence: the
      progressing row disappears from `active` and live goes idle until the next
      :progress re-finds an entry (it won't — the row was deleted) — the in-flight
      request becomes invisible until its :finish. This is characterization
      behavior (pre-existing fallback, unchanged this phase), requires 64
      concurrent same-id requests, and bound preservation is the higher-value
      invariant (locked decision: eviction unchanged).
    required_fix: >
      None this phase. Optional future hardening: warn-once also mentions the
      live row was evicted. If upstream ever guarantees unique ids, the fallback
      becomes dead code.

  - id: R3
    severity: INFO
    file: test/recorder_test.rb
    description: >
      `test_in_flight_pool_stays_bounded_on_same_id_starts` was rewritten
      (pinned the removed FIFO-fallback live semantics). Not in the plan's
      explicit test-update list, but unavoidable: the old assertions pinned
      behavior this phase's locked decision deletes. Rewrite locks the new
      contract (bound preserved, live idle without progressing entry).
      Consistent, not a scope violation.
    required_fix: None. Note in SUMMARY (already listed under deviations).

  - id: R4
    severity: INFO
    file: lib/citri/dashboard/recorder.rb
    line: ~263-265
    description: >
      `handle_progress` sets `@live_id` and `entry[:progressing] = true` before
      the `field`/`processed` branch split, so a :progress carrying neither
      `field` nor `processed` still marks progression and claims live while
      advancing nothing. This matches the locked definition ("first accepted
      :progress" = first :progress whose id resolves to a queued entry) and the
      plan's explicit prefill-after-decode early-return inclusion. Noted so the
      semantics are explicit, not accidental.
    required_fix: None. Optionally add a one-line test for a fieldless :progress
      if upstream could ever emit one; harmless either way.

  - id: R5
    severity: INFO
    file: frontend/src/lib/derive.js
    line: ~380 (isColdRow), ~166 (fmtCount), ~450
    description: >
      Wire-contract compatibility for `cached_tokens: null` verified at source:
      `isColdRow` requires `isNum(request.cached_tokens) && === 0` (null → false,
      no cold badge); `fmtCount(null)` → em dash (`!isNum` guard); request-table
      `cached` cell renders —. Frontend does not consume `snapshot.active` this
      phase (grep confirms), so the additive top-level key cannot break existing
      consumers. Key-shape parity between /metrics JSON and SSE snapshot frames
      is locked by the new sse_test recursive key-shape comparison.
    required_fix: None.

  - id: R6
    severity: INFO
    file: README.md, CHANGELOG.md
    description: >
      Docs accurately reflect implementation: README wire-schema section now
      documents `active` (bounded 64, arrival order, `progressing` false until
      first :progress), live null-`cached_tokens` semantics, predicted keys set
      only by decode progress, "output_pieces is a piece count, not a token
      count", and cold_cache_total counting only explicitly observed zeros.
      CHANGELOG Added/Changed/Fixed sections mirror this. No doc/behavior drift
      found.
    required_fix: None.

  - id: R7
    severity: INFO
    file: test/sse_test.rb
    line: ~248-253 (slow-subscriber test update)
    description: >
      The slow-subscriber test's final assertion changed from
      `snapshot[:live][:state] == 'prefill'` to live idle + the prefill row in
      `active` with `progressing == false`. Correct: the observed request had
      emitted only :start (no :progress), so under the new contract it must NOT
      be live. The test now locks the new contract rather than the removed one.
    required_fix: None.

  - id: R8
    severity: INFO
    file: frontend/test/*
    description: >
      derive-hf18.test.js inverted wording assertions ("pieces" required,
      "tokens" forbidden) preserve the original HF18 intent (visible text ==
      announced text) under the new copy. All "tokens" → "pieces" changes are
      copy-only; no numeric field (output_pieces, tok_s) semantics changed in
      frontend code.
    required_fix: None.
```

## Locked-decision conformance checklist (verified at source)

- **Active rows from bounded @queue, inside existing mutex** — `snapshot` builds
  `active_rows = @queue.map { |e| active_row(e, now) }` within
  `@lock.synchronize`; bound ≤ IN_FLIGHT_LIMIT=64 asserted by test (bound test +
  copy/tamper isolation test).
- **Active row key set** — `active_row` emits exactly the locked keys
  (ACTIVE_KEYS in test_helper, asserted `row.keys.sort == ACTIVE_KEYS`); no
  internal fields (`started_at`, `wall_time`, `prefill_t0`, `prefill_base`,
  `cache_key`, `conversation_id`, `total`, `processed`, `busy`) leak.
- **Progressing semantics** — `false` at `:start` (`handle_start` sets
  `progressing: false`), flips true on first accepted `:progress`, never resets
  (no code path writes `false` again; eviction removal is the only exit).
- **Live compatibility rule** — live = tracked entry with id == @live_id only if
  present AND `progressing`; else `IDLE_LIVE.merge(prompt_tokens:
  @last_prompt_tokens)`; FIFO fallback deleted; `|| @queue.first` remains ONLY
  in eviction (grep verified, line 244).
- **nil-vs-zero cache honesty** — row value = observed Integer or nil (never
  0); `@totals[:cached_tokens] += (entry[:cached_tokens] || 0)`; cold counter
  `+= 1 if observed_cached_tokens == 0` (nil-safe: `nil == 0` is false);
  engine_lost rows carry `cached_tokens: nil` and never touch totals; prefill
  rate computes `(prompt_tokens - (cached_tokens || 0))` inside the rate calc
  only (line 339). All locked by tests (missing usage, missing details,
  explicit zero, engine_lost, prefill-rate-with-unknown).
- **compute_cache_cause nil-safe** — short-circuits on
  `cached_tokens.is_a?(Integer) && > 0`; prior-entry checks use the same type
  guard; no nil comparison crash path.
- **predicted_n/predicted_ms validity** — `pn.is_a?(Integer) && pn >= 0`;
  `pm.is_a?(Numeric) && pm.finite? && pm >= 0 → pm.to_f.round(2)`; only from
  decode `field` branch (`fields.key?(:field)`); invalid/absent keeps previous
  values (test locks all invalid cases: string, NaN, -1, Infinity); IDLE_LIVE
  carries the keys; final history mapping unchanged (predicted_n →
  output_tokens, predicted_ms → decode_ms, ENTRY_KEYS unchanged).
- **:resume/:checkpoint no-op** — explicit `when :resume, :checkpoint then nil`
  branch; test proves empty stderr (no observer-failed warning), no state
  change, no finish counts, no fabricated cache identity (`cache_key`,
  `conversation_id`, `cache_session` all nil on the final entry).
- **close() flush** — unchanged flow; test locks: engine_lost rows with nil
  cache, totals untouched by cache, `active == []`, live idle, idempotent
  second close, late :finish after close adds nothing.
- **Thread safety** — all queue/entry mutation under `@lock`; snapshot returns
  fresh hashes (`active_row` builds a new hash; history entries duped;
  copy-isolation test tampers returned rows and proves no corruption);
  observer rescue-warn unchanged (errors never propagate into the engine).
- **Memory bounds** — active snapshot is O(queue) ≤ 64 small rows per snapshot
  (~10/s SSE cadence); no unbounded growth introduced.
- **Security** — no new injection surface; ids sanitized via
  `string_value(id, 256)`; predicted values type-validated before storage; no
  cache identity fabricated on unobserved events; no sensitive internal fields
  on the wire beyond the locked key sets.

## Unverifiable from this review (explicit)

- **Real upstream engine behavior of `:resume`/`:checkpoint` and predicted
  fields** — validated only against the FakeEngine duck-type contract and the
  research doc's field inventory; a live citri engine could carry additional
  fields (harmless — unknown fields are ignored) or different semantics than
  documented. The upstream cache-identity hook remains outstanding (per plan,
  tracked separately); the no-fabrication contract is test-locked but its
  real-world trigger is not observable here.
- **Visual verification of the "pieces" copy** — browser check of the decode
  counter/aria text was not performed by this reviewer; static analysis + unit
  tests confirm the copy change. PO human-verify gate still applies.
- **Full-suite pre-existing failures** — PM's Docker baseline comparison
  (pristine 8e0905e == HEAD failure set: 7 failures + 4 errors in
  DashboardBuildTest/MiddlewareTest/ProxyTest, environmental) was taken on
  trust; this reviewer independently re-ran only the phase-relevant suites
  (recorder + sse green, frontend 245/247 with 2 environmental build-output
  failures), which is the delta-relevant surface.
- **npm run build green in the worktree** — not run (would be needed to clear
  the 2 environmental frontend failures); build output is committed normally
  and unrelated to this phase's diff.
