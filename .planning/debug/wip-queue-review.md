# Review: WIP queue hotfix (95feadf..3740e0e)

Reviewer: independent review agent · Scope: `fix/wip-live-queue` (commit 3740e0e, worktree `wt-wip-quick`)
Diff: `lib/citri/dashboard/recorder.rb`, `test/recorder_test.rb`, `CHANGELOG.md` — exactly 3 files, no frontend/router/schema changes. All commands run by this reviewer in Docker (`citri-ruby-test:latest`); nothing taken on trust.

## Security / robustness

1. **Minor — same-id start stream grows `@queue` past the bound.**
   `recorder.rb` (handle_start eviction): `evict = @queue.find { |e| e[:id] != @live_id }`. If every entry's id equals `@live_id`, `find` returns `nil`, no eviction happens, and the append loop is unbounded.
   Concrete probe (Docker, synthetic recorder input): `progress "X"` then 70× `start "X"` → queue holds 71 same-id entries, `history_kept = 0`, cap violated.
   Not reachable with real citri ids (`cmpl-…` are unique), so this is a robustness edge, not an exploit. Smallest fix (one line): `evict = @queue.find { |e| e[:id] != @live_id } || @queue.first` — live remains resolvable via the remaining same-id entries.
2. **OK — bounds.** Normal path evicts the oldest non-live entry at IN_FLIGHT_LIMIT=64 with a one-time warning; verified by `test_in_flight_pool_is_bounded` (LIMIT+40 starts → close flushes exactly LIMIT engine_lost entries, `totals.requests` still 0 before close).
3. **OK — finish for evicted/unknown id.** `handle_finish` does `return unless req`: graceful, no crash, no fabricated entry. (See Code review #2 for the history-loss trade-off.)
4. **OK — no fabricated usage.** `handle_engine_lost` copies only observed fields (prompt_tokens from the entry; cached/output 0, EngineLost, zero rates). No invented numbers anywhere; verified by reading all three call sites and the flush-on-close path.
5. **OK — all mutations under `@lock`.** `record()` synchronizes start/progress/finish and bumps `@version`/broadcasts; `snapshot` reads+dups under lock; `close` sets `@closing`, swaps the queue out, and flushes under lock; `@evict_warned` mutated under lock. `test_concurrent_record_and_snapshot_remain_consistent` still present and passes.
6. **OK — id handling.** `string_value` caps ids at 256 bytes with UTF-8 sanitization; lookups use exact string equality, so no prefix collisions.

## Code review

1. **Nit — required `shortcut:` marker missing** on the FIFO-fallback comment (`@queue.first` used as "the slot holder" until `:progress` disambiguates). The explanation exists as a normal comment and a `shortcut:` comment exists elsewhere (close/SHUTDOWN), but debug report §B asked for this specific marker form. Smallest fix: prefix the existing comment line with `shortcut: ` (one-word edit).
2. **Nit — eviction warning wording slightly inaccurate.** "dropping queued request … without :finish" — a late real `:finish` for the evicted id can still arrive (it's then silently ignored, losing its tokens from history/totals). Accepted trade-off (per debug report §D), but reword to "dropping queued request … (a late :finish is ignored)" for accuracy.
3. **OK — no dead code.** No leftover `@superseded` references in `lib/`. Two test names retain the old "superseded" wording; harmless.
4. **OK — adapted test not weakened.** `test_poisoned_fields…` gained `progress 'abc'` to disambiguate live after the poisoned start; sanitization/encoding assertions (UTF-8 on 'abc') retained. The renamed `test_new_start_while_busy_keeps_processing_request_as_live` asserts the new contract (live == ID_A with A's progress 50/100).
5. **OK — CHANGELOG.** New entry under the existing `### Fixed` inside `## Unreleased`, matching repo convention (duplicate headers pre-existing).

## Verification (all run by this reviewer)

- Full suite, worktree fix: **520 runs, 3003 assertions, 6 failures, 0 errors** — all 6 pre-existing (4× SseTest timing/keepalive, 2× ServerInstallerTest openrc/systemd regex). Matches executor's claim.
- Full suite, pristine dev (95feadf): **516 runs, 2972 assertions, 6 failures** — same 6 failures. Delta vs fix branch: exactly +4 runs / +31 assertions = the 4 new tests; no regression.
- RecorderTest alone (worktree): **38 runs, 364 assertions, 0 failures, 0 errors**.
- 4 new tests assert the right contract: queued start keeps live A (`test_queued_start_does_not_replace_live_processing_request`); per-entry progress isolation; bound + flush count; close flush order [C, B, A] with engine_lost. Plus added assertions on existing superseded/close tests (live stays ID_A after start B; live==ID_B after finish A; idle after close).
- Diff scope confirmed: only `recorder.rb`, `recorder_test.rb`, `CHANGELOG.md` changed.

## Verdict

**VERDICT: APPROVED** for PO merge gate.

Blocking issues: none. The three findings above (same-id unbounded edge, `shortcut:` marker, warning wording) are non-blocking nits; the one-line `|| @queue.first` fallback is recommended before the next release but does not gate this hotfix.
