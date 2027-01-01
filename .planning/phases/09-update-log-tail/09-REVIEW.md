# Phase 9 — Update log tail / journal — REVIEW

- Base: `0f786c3` (plan commit) → HEAD: `7e6d95c` on `feat/update-log-tail`.
- Scope reviewed: full diff (12 files, +825/−13) + `09-PLAN.md`, `09-SECURITY.md`, `AGENTS.md`.
- Verification run on HEAD (by reviewer): Ruby suite in Docker `ruby:3.3`
  (`gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q` + `rake test`)
  → **465 runs, 2776 assertions, 0 failures, 0 errors, 0 skips** (63.5 s).
  Frontend (`cd frontend && npm test`) → **190 pass, 0 fail**.
- Read-only review; no source modified.

## Verdict: APPROVE WITH FIXES

Shipped code is correct against the plan contract and the security fixes are in.
Two non-blocking items should be fixed before merge: the F2 keyed-each duplicate
key (one line) and the missing journal ring-bound test.

## Blocking: none.

## Findings (ranked)

### 1. Fix (minor, F2 open) — duplicate Svelte each-keys in the journal
`frontend/src/lib/InfoView.svelte:108`: `{#each journal as e (e.ts + e.step)}`.
`ts` is whole seconds; several gems can emit the same step inside one second
(5 gems × `fetching` is a normal flight), so duplicate keys are realistic, not
theoretical — Svelte misrenders/drops keyed rows on duplicate keys. This is the
F2 item from `09-SECURITY.md` that 7e6d95c did not carry (it fixed F1 only).
Smallest fix (as the security doc suggests): key on
`(e.ts + ':' + e.step + ':' + i)` with the each index. One line, no test churn.

### 2. Test gap — the journal ring cap (20) is never pinned
`UPDATE_JOURNAL_MAX = 20` is enforced in `note_update_step` / `close_update_state`
(`.last(UPDATE_JOURNAL_MAX)`, server.rb:346/366), but no test exercises >20
steps, while 09-PLAN §249 states "journal ≤ 20 entries, ring buffer" and the
09-02 test commit is named "pin update status block, journal bounds and audit
cleanliness". Smallest fix: one server test with a fake updater emitting ~25
steps (e.g. looping `fetching` per gem) asserting `update['journal'].size <= 20`
and that the first entries age out.

### 3. Deviation from plan text (correct resolution, note only)
09-PLAN said the `refresh()` catch branch keeps its `pendingKind !== 'update'`
guard "unchanged"; the shipped guard is `pendingKind !== 'update' || holding`
(controls.js:117). That deviation is required to satisfy plan test 5
(daemonDown while held → `busy === false`): under the literal old guard a held
update whose daemon dies would keep `busy` until the daemon returns. The plan
text and its own test were inconsistent; the code resolves in favor of the test
and the CONTEXT edge case, with a comment (controls.js:114-116) and a pinned
test (`update(): status refresh failing while held releases busy and sets
daemonDown`). Accept as-is.

### 4. Nit (F3, accepted) — `close_update_state` stores `detail: code` uncapped
`note_update_step` caps `detail` to 64 chars; the terminal `failed` entry
bypasses the cap (server.rb:365). Risk is nil in practice: `code` comes only
from the fixed set (`metadata_failed`, `download_failed`, `checksum_mismatch`,
`install_failed`, `timeout`, `update_failed`, ≤ 16 chars). Accept; do not add
code for it.

### 5. Nit (test) — `MAX + 4` bound is fixture-specific, not an invariant
`test_update_failure_exposes_bounded_utf8_log_tail` (server_test.rb:1006)
asserts `tail.bytesize <= UPDATE_LOG_TAIL_MAX + 4`. Justification checks out
arithmetic-wise for this fixture: the 2048-byte slice = 2046 ASCII `x` + 2
invalid bytes (`\xFF\xFE`), each scrubbing to a 3-byte U+FFFD → exactly
2046 + 6 = 2052 = MAX + 4; the test comment documents this. Note it is not a
general bound (a fully invalid 2048-byte tail scrubs to 6144 bytes); as a
pinned regression of the F1 short-log crash and encoding contract it is fine —
keep, no change.

### 6. Nit — `note_update_step`'s `gem` parameter is unused
The journal item is `{ ts, step, detail }` (per locked decision 1), so `gem`
is dead on the server side, but it keeps the `on_step:` callback signature
symmetric with the Updater contract table (plan decision 1 names the
three-arg callback). Keep.

## Verified clean (evidence)

- **F1 (byteslice/nil-scrub crash) fixed at both sites** by 7e6d95c:
  store-time bound+scrub in `close_update_state` (server.rb:369-371, "only
  slice when actually over the bound", mirrors router.rb:290 pattern), and the
  read-side re-slice in `update_state_payload` dropped (server.rb:393,
  "already bounded + scrubbed at store time"). Safe because
  `@update_state[:log_tail]` has exactly one writer. Pinned by
  `test_update_failure_with_short_stderr_delivers_log_tail` (48-byte stderr
  delivers the tail) + the UTF-8 test above.
- **Contract hash / never-raise**: `update(on_step: nil)` (updater.rb:54);
  `emit_step` no-ops on nil callback and rescues StandardError
  (updater.rb:165-171); `note_update_step` method-level rescue
  (server.rb:349-350). Pinned by `test_on_step_raising_never_breaks_the_contract`
  and `test_omitted_on_step_keeps_result_and_signature`.
- **Emission order per gem** exactly as contracted:
  `fetching` → (failed detail=code on metadata/download) →
  `checksum_mismatch` on SHA mismatch → `verifying` after SHA match, before
  `File.write` → `installing` before `@install.call` → `ready` after
  `installed <<`; install-not-ok emits `failed('install_failed')` with
  `failed[:log] = err`, install-raises path emits without `:log`
  (updater.rb:60-97). Pinned by `test_on_step_single_gem_success_order`,
  `test_on_step_two_gems_first_ok_second_install_fails`,
  `test_failure_codes_emit_failed_with_code_and_no_ready`,
  `test_install_not_ok_failure_carries_stderr_in_log`,
  `test_install_raising_failure_has_no_log_key`.
- **Status block shape**: `update_state_payload` emits `phase` only when in
  frozen `UPDATE_PHASES` (`%w[installing failed done]`), Numeric-guarded
  `phase_since`, clamped `phase_elapsed` (`[now - since, 0].max`), journal
  mapped to string keys + compact, `log_tail` only when `phase == 'failed'`
  (server.rb:380-397); `status_reply` keeps the key absent when nil
  (server.rb:265-266). Pinned by `test_update_status_visible_in_flight_and_done_after_completion`,
  `test_update_block_absent_outside_updates`.
- **Reset semantics**: `reset_update_state` before the guard, journal
  replanted (`installing` seed entry); second update starts from the reset —
  pinned by `test_second_update_resets_the_journal` (refutes `fetching` from
  the first run).
- **Terminal close on all four exits**: ok:true / failure with code+log /
  TimeoutError → `code: 'timeout'` / StandardError → `'update_failed'`
  (server.rb:302/313/318/322). Pinned by the existing failure/raise tests and
  `test_update_timeout_closes_failed_with_timeout_detail` (journal last detail
  `timeout`, no log_tail).
- **Audit cleanliness**: `update_failed` audit carries `gem: code` only;
  stderr noise and TOKEN never appear — pinned by
  `test_update_failure_audit_stays_code_only` (refutes JSON with 3000-byte
  stderr and the token).
- **Busy-hold frontend matrix** (controls.js): `holding` set on 2xx only,
  released in `refresh()` when the update block is terminal (`done`/`failed`,
  mirrored from `UPDATE_PHASES`, ponytail-commented) or absent; release in the
  finally when not holding; non-2xx POST releases immediately with the failure
  message and `error` untouched; daemonDown-while-held releases. All six
  branches pinned in `frontend/test/controls.test.js` (incl. the 1 s cadence
  while held / 5 s after release test). `controls.svelte.js` untouched.
- **Derive whitelists**: `UPDATE_STEP_LABELS` (5 keys) / `UPDATE_PHASE_LABELS`
  (3 keys), `Object.freeze`d, rendered via the existing `whitelistLabel`
  (own-property lookup; `toString`/number/unknown → EM_DASH) — pinned in
  `frontend/test/derive.test.js`. `isTransient`/`TRANSIENT_PHASES`/
  `ENGINE_STEP_LABELS` untouched (additions only in derive.js).
- **InfoView panel**: progress panel inside `.update-card`, gated on
  `journal.length > 0 || logTail !== ''`, no `aria-live` on the panel while the
  `updateMessage` `aria-live="polite"` is preserved, log tail only in `failed`
  — pinned by static assertions in `frontend/test/info-view.test.js` (08-05
  precedent). No new CSS tokens; `.planning` diff only adds `09-SECURITY.md`.
- **Regression scope**: `ControlsView.svelte`, `controls.svelte.js`,
  `app.css` have zero diff lines; phase 7 settings and phase 8 switch paths
  untouched; no new dependency. CHANGELOG gains exactly one Unreleased entry
  matching the plan wording.
- **T-09-SC-1 ruling**: raw `gem install` stderr ≤ 2048 bytes, failed-only,
  scrubbed, token-gated, rendered escaped in `<pre>`, consistent with the
  phase-8 switch `log_tail` regime — accept stands (09-SECURITY.md PASS WITH
  FIXES; F1 resolved, F2 → finding 1, F3 → finding 4).

## Test-run evidence (HEAD)

- Ruby (Docker `ruby:3.3`): `Finished in 63.49s … 465 runs, 2776 assertions,
  0 failures, 0 errors, 0 skips` (exit 0).
- Frontend: `tests 190 / pass 190 / fail 0` (exit 0).
