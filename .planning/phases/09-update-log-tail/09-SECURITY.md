# 09 — Security review (Phase 9: update log tail)

Branch `feat/update-log-tail`, base `0f786c3` → `d95fa99`. Reviewer: security child agent.
Scope: `git diff 0f786c3..HEAD` — server.rb (+90), updater.rb (+25), derive.js (+19),
controls.js (+27), InfoView.svelte (+24), tests (+485), CHANGELOG (+1). No new
dependencies, endpoints, or files touched outside the planned set (router.rb,
supervisor.rb, ControlsView, allowlist, BACKENDS unchanged — verified by diff stat).

## Verification evidence (all run, not asserted)

- Ruby suite: Docker `ruby:3.3`, `rake test` → **464 runs, 2765 assertions, 0 failures, 0 errors**.
- Frontend suite: `node --test test/*.test.js` → **190 pass, 0 fail**.
- Focused repro (`/tmp/repro_log_tail.rb`, Docker ruby:3.3, real Daemon over the
  0600 unix socket with a fake updater failing with a 47-byte stderr):
  see Finding F1 for the output.

## STRIDE

| Threat | Severity | Disposition | Mitigation / note |
|---|---|---|---|
| **S** — unauthenticated read of update progress/log_tail | Med → Mitigated | mitigate | `/control/status` requires a valid daemon token (`handle_request`: `bad_token` otherwise) over a 0600 unix socket; the router surface additionally requires cookie-or-Bearer session auth (`session.rb`: dashboard surface). No new endpoint; log_tail rides the existing token-gated status reply. |
| **T** — malicious/malformed update state reaching the view | Med → Mitigated | mitigate | Server-side whitelisting before serialization: `phase` must be in frozen `UPDATE_PHASES`; `log_tail` only when `phase=='failed'`, `is_a?(String)`, non-empty, re-bounded (2048) + `.scrub` at read; journal entries mapped to fixed string-key hashes; frontend re-guards (`Array.isArray`, `typeof === 'string'`) and renders only via Svelte text interpolation — no `{@html}` anywhere in the diff. XSS surface clean. |
| **T** — label injection via server strings | Low → Mitigated | mitigate | derive.js labels go through `whitelistLabel` (`typeof string && Object.hasOwn` on frozen maps, unknown → `EM_DASH`); no dynamic class or attribute is built from server strings. |
| **R** — failed update not attributable | Med → **Blocked by F1** | mitigate (design) / fix (code) | Design is code-only audit (`error = trunc("<gem>: <code>")`, no stderr) with codes-only journal — good. But F1 makes every realistic install failure audit the exception message `undefined method 'scrub' for nil` instead of `<gem>: install_failed`, destroying the forensic value on the primary failure path. |
| **I** — stderr content exposure (T-09-SC) | Low | **accept** — ruling (a) below | Raw gem-install stderr ≤2048 bytes, failure-only, memory-only (no file, no audit), token+session gated. Mirrors the shipped switch regime (router.rb `LOG_TAIL_MAX=2048`, byteslice+scrub, failed-only) already accepted in phase 8. |
| **D** — status blocked during 64-min update | Med → Mitigated | mitigate | `@update_mutex` is distinct from the busy `@mutex`; status/help helpers never take `@mutex` and run_update never nests `@mutex` inside `@update_mutex` — no deadlock, status stays live during the update (verified by reading all five call sites). `UPDATE_TIMEOUT=3860` wall guard + `INSTALL_TIMEOUT_S` pgroup TERM/KILL bound the work. |
| **D** — unbounded state growth | Low → Mitigated | mitigate | Journal ring capped at `UPDATE_JOURNAL_MAX=20`; detail capped at 64 chars in `note_update_step`; log_tail capped 2048 at write AND guarded at read. |
| **D** — frontend busy held forever | Low → Mitigated | mitigate | `updateActive` releases only on `done`/`failed`/absent block; server closes terminal in all four exits (`ok`, `failed`, `TimeoutError`, `StandardError` — verified server.rb:302/313/318/322). F1 crash still reaches a terminal close via the `StandardError` rescue, so the hold releases (with a degraded reply). |
| **E** — new exec path via update | High → Not affected | mitigate (pre-existing) | `gem_install` is argv-only, no shell, pgroup-guarded (pre-existing phase-6/7 code); phase 9 adds only a callback + stderr capture. |

## T-09-SC ruling: **(a) ACCEPT raw tail**

`log_tail` = raw stderr, bounded 2048 bytes, failure-only, UTF-8-safe — accepted as designed.

1. **The info-update-release "No token, URL or path in audit/error/reply" rule is
   not violated.** Its scope is the update *action's* audit entry, error_reply and
   the reply fields that phase introduced (`installed` list, error `"<gem>: <code>"`) —
   all of which remain clean (verified: audit entry keys unchanged, `error` =
   `trunc("#{gem}: #{code}")`, reply carries gem/version only). The stderr tail
   lives on the **status** surface, which is governed by the phase-8 switch
   precedent: the router already ships raw engine output (`log_tail`, `LOG_TAIL_MAX=2048`,
   `byteslice + .scrub`, failed-only) to the same authenticated clients.
2. **No token can appear in the tail.** The server holds no RubyGems token
   (env/CI-only per the release plan); `gem install` is invoked without `--key`
   or credentials file. Realistic stderr contains at most gem names, a temp
   `.gem` path and rubygems.org URLs — data the authenticated admin session
   already sees (backend names, versions, switch log tails).
3. **Exposure is minimal by construction:** failure-only, ≤2048 bytes, memory-only
   (never in the audit file, never logged, absent from the payload outside a
   failed update — key stays absent entirely when no update has run).

Requirement (b) would add scrubbing complexity for no reduction in real exposure:
the same data already flows to the same clients via the shipped switch tail.

## Findings

### F1 — BLOCKING: `byteslice(-2048..)` crashes on every realistic failure log

`server.rb:367` (`close_update_state`):

```ruby
@update_state[:log_tail] = log.byteslice(-UPDATE_LOG_TAIL_MAX..).scrub if log.is_a?(String)
```

`String#byteslice(-2048..)` returns **nil** when the string is ≤ 2048 bytes
(verified in ruby:3.3: `"abc".byteslice(-2048..) # => nil`; `"x"*3000 → 2048`).
`nil.scrub` raises `NoMethodError`. Real `gem_install` stderr is capped at 200
chars (`updater.rb:156`, `err[0, 200]`), so **every actual install failure hits this**;
only the synthetic 3000-char test log avoids it. The router got this right
(`router.rb:290`: slice only when `bytesize > LOG_TAIL_MAX`) — the daemon
implementation dropped the guard the plan told it to mirror.

Repro (real Daemon over the socket, 47-byte stderr):

```
UPDATE REPLY: {"ok":false,"action":"update","backend":null,"code":"update_failed",
               "error":"undefined method `scrub' for nil"}
STATUS UPDATE BLOCK: {"phase":"failed",...,"journal":[installing, failed/install_failed,
               failed/update_failed]}   ← no log_tail
AUDIT: {"result":"error","code":"update_failed","error":"undefined method `scrub' for nil",...}
```

Consequences: (1) the client loses the real failure (`install_failed` + gem)
and gets a raw exception message instead; (2) the audit records the exception
message instead of `"<gem>: <code>"` — audit-integrity loss on the primary
failure path; (3) `log_tail` is **never delivered for real failures** — the
feature only works when the log exceeds 2048 bytes; (4) the journal gains a
duplicate second `failed` entry when the `StandardError` rescue closes the
state again. The exception is caught by run_update's own `StandardError`
handler (server.rb:321), so a terminal close does happen and the busy-hold
releases — this is correctness/audit damage, not a hang.

**Smallest fix** (mirror the router regime, one line each):

```ruby
# server.rb:367
tail = log.bytesize > UPDATE_LOG_TAIL_MAX ? log.byteslice(-UPDATE_LOG_TAIL_MAX..) : log
@update_state[:log_tail] = tail.scrub

# server.rb:388 — drop the re-slice: the stored value is already bounded+scrubbed
# at write time; re-slicing a ≤2048-byte stored value returns nil → same crash
# on every status poll during the failed window once :367 is fixed.
payload['log_tail'] = state[:log_tail]
```

Required regression test (the existing suite has no ≤2048-byte log case — that
is the hole F1 slipped through): install_failed with a short stderr asserts
reply error `update failed: <gem> (install_failed)`, audit error
`<gem>: install_failed`, and status `log_tail` present and equal to the stderr.

### F2 — Minor: Svelte each-key can collide

`InfoView.svelte:108` keys journal rows on `e.ts + e.step`. Two entries with the
same step in the same second collide — and F1's crash path produces exactly
that (two `failed` entries, same second). Harmless rendering risk, but fix
cheaply while touching the file: `{#each journal as e, i (e.ts + ':' + e.step + ':' + i)}`.

### F3 — Nit: `close_update_state` journal detail bypasses the 64-char cap

`server.rb:365` stores `detail: code` uncapped while `note_update_step` caps at
64. Codes are server-fixed constants today, so no leak — but the "detail capped
64" invariant has a bypass for any future non-constant code. One-line fix if
the invariant should be uniform.

## Verdict: **PASS WITH FIXES**

Security posture and the T-09-SC ACCEPT ruling are sound and match the locked
decisions; frontend XSS review is clean; tests pass (464 Ruby / 190 frontend)
and the audit/error/reply token-URL-path hygiene holds. **F1 must be fixed and
pinned by a short-log regression test before merge** — it breaks the feature's
primary failure path and degrades the audit trail. F2/F3 are nits.
