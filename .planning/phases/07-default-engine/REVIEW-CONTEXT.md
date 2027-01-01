---
reviewer: PM review gate (subagent)
date: 2026-12-26
scope: 07-CONTEXT.md + 08-CONTEXT.md vs code (router.rb, supervisor.rb, server.rb, controls.js, derive.js, ControlsView.svelte) + BRAINSTORM-phases-7-8 + ROADMAP R-33..R-39
verdict: pass with findings (1 blocker, corrections listed below)
---

# REVIEW-CONTEXT — Phases 7 + 8 (CONTEXT review, code-verified)

## Verdict

**PASS WITH FINDINGS.** Both CONTEXTs are coherent with each other, with the
locked PO directions (ROADMAP phases 7–8, brainstorm §1) and — where a claim
was checkable — with the actual code. Line references cited in the CONTEXTs
were spot-checked and are accurate (see §3). One blocker must be corrected in
`08-CONTEXT.md` before plan-phase 8: a symbol-name collision in `derive.js`.
Fixing it is a two-line CONTEXT edit; the pipeline may proceed to plan as soon
as it is applied. Findings 2–8 are minor doc-level nits, not gates.

## 1. Blocker

### B1 — `PHASE_LABELS` / `phaseLabel` already exist in derive.js with a different vocabulary (08-CONTEXT Q8.4, Q8.7)

- **Where:** `08-CONTEXT.md` Q8.4 ("Phase labels (nouvelle whitelist
  `PHASE_LABELS` / `phaseLabel` dans derive.js, vide → `EM_DASH`)") and Q8.7
  ("stepLabel = whitelist 10 steps … mêmes libellés anglais que `phaseLabel`").
- **Code reality (verified):** `frontend/src/lib/derive.js:76-78` already
  declares a private `PHASE_LABELS` (live-panel phases:
  `prefill/thinking/writing/tool_call`), and `phaseLabel` is **already
  exported** at `derive.js:188` and consumed by `LiveView.svelte:7`
  (`phaseBadge`, `decodeInfo` aria) plus pinned by
  `frontend/test/derive.test.js:320-324` and
  `frontend/test/badge-parity.test.js:16`.
- **Why it matters:** executing the CONTEXT literally either redeclares
  `PHASE_LABELS` (duplicate `const` → SyntaxError / ESLint failure) or merges
  the two whitelists (pollutes the live panel with engine-phase keys and vice
  versa, and silently changes `phaseBadge`/`decodeInfo` behavior). The plan
  would inherit a guaranteed conflict.
- **Smallest fix:** in `08-CONTEXT.md` Q8.4 and Q8.7, rename the phase-8
  helpers, e.g. `ENGINE_PHASE_LABELS` / `enginePhaseLabel` and
  `ENGINE_STEP_LABELS` / `engineStepLabel`, with one line noting
  `phaseLabel`/`PHASE_LABELS` are taken by the live tab. No code change, no
  decision change.

## 2. Non-blocking findings (doc corrections / clarifications)

### F2 — Q8.5: "wait_ready jusqu'à 600 s est la borne serveur réelle" is wrong for daemon-dispatched actions

- **Code reality:** every mutating action goes through the daemon's
  `ActionGuard` with `@guard = ACTION_TIMEOUT` (`server.rb:35,61,406`); on
  timeout it **TERM+KILLs the registered child** (`server.rb:409-425`). So the
  effective server bound through `/control/action` is **300 s**, not the
  supervisor's `wait_ready` deadline of 600 s (`supervisor.rb:61`) — the 600 s
  is unreachable behind the guard.
- **Consequence on the same CONTEXT:** the "Réponse 504 `timeout`" case says
  the phase "souvent `waiting_ready` ou failed" — with the guard's kill it will
  reliably be `failed` (`engine_exited`). The decision itself (no client
  timeout; the POST carries the verdict) stays correct and unchanged.
- **Fix:** one sentence in Q8.5 + the 504 case in "Cas limites": effective
  bound = `ACTION_TIMEOUT` 300 s; a 504 implies the child was killed →
  `failed`/`engine_exited`.

### F3 — Q8.3: "le reaper ignore les morts en `stopping`" is already true today — no code change needed there

- `supervisor.rb:299` already restricts the reaper's `failed` transition to
  `%w[starting ready restarting]`; `stopping` is already excluded. Similarly
  `SupervisorRunner#state_of` already maps `stopping` → `inactive` via its
  `else` branch (`server.rb:929`); the only genuinely new mapping is
  `waiting_ready` → `activating`. Reword so the plan doesn't produce a no-op
  diff presented as a fix.

### F4 — 07-CONTEXT: persist-before-mutate (S5/Q7.6) is a behavior change to the existing toggles beyond the letter of R-33..R-35

- R-33..R-35 cover `default_engine` only; reordering validation → persist →
  mutate changes what happens on a 500 for `busy_strict`/`auto_switch` today
  (currently mutated first, `router.rb:172-181`). It is justified (root-cause
  fix in the same handler, brainstorm S5), tested (07 test points include the
  500-keeps-flags case), and internally consistent. Keep it, but make sure the
  PLAN carries the explicit "behavior change, PO-acknowledged via S5" marker
  so the R-33..R-35 audit doesn't trip on it.

### F5 — Deliberate deviations from ROADMAP wording should be flagged in the CONTEXTs

- **R-36** says "`SupervisorRunner#state_of` traduit starting/restarting" and
  "`started_at`-based duration"; 08-CONTEXT deliberately keeps the daemon
  vocabulary untouched (`restarting` arrives via the `phase` field in
  `enrich_status`) and replaces started_at-based duration with `phase_since`.
  Traceable (brainstorm §3 rejection + S6), but add one line "deviation from
  R-36 wording, per brainstorm §3/S6" so the audit doesn't count R-36 as
  unimplemented.
- **R-33** says "GET le relit depuis la conf"; 07-CONTEXT pins boot-time read
  into memory + memory update on PUT, no live conf re-read. Same treatment:
  one deviation note (traceable to brainstorm S5/S6).

### F6 — Small test-touchpoint gaps (add one assertion each, no new suites)

- 07: PUT 200 response shape (4-key form) is not asserted in the 07 test
  points — add `assert_equal` of the PUT body to the new default_engine test.
- 07: the ghost `(not installed)` option is described in Q7.2/Q7.4 but absent
  from the `page-controls.test.js` additions — add one static assertion.
- 08: `phase_elapsed` edge cases (`null`/negative clamp) are specified in Q8.1
  but only half-covered by the "fake sans `:state`" router test — extend that
  fake with `:phase_since` non-numeric to pin the `null` path.
- 08: `update()` inherits the fast cadence while in flight (Q8.5) but has no
  cadence test point — one fakeClock assertion in `controls.test.js`.

### F7 — Q8.5 step 2 (cancel + rearm the poll timer) matches a real current defect — keep it in scope

- Verified: today `action()`'s immediate `refresh()` does not cancel a pending
  poll timer (`controls.js:66-74`), so a stale 5 s timer can fire right after
  the immediate refresh. The planned "annuler + réarmer" is the correct,
  smallest fix; no scope concern, just confirming it is real.

### F8 — Scope check vs R-33..R-39: clean

- Phase 7 maps to R-33/R-34/R-35 (settings contract, select, tests) plus the
  documented S5 reorder (F4). Phase 8 maps to R-36/R-37/R-38/R-39. The
  superviseur-absent-backends addition (`mock` in `/control/status`) traces to
  brainstorm S1 and is required for the R-39 panel to agree with the
  R-33 boot-select; no unrequested surface (no new endpoint, no SSE, allowlist
  `/control/action` untouched, settings untouched by 8, `requestJson` shared
  not duplicated — all cross-checked between the two CONTEXTs, no
  contradiction found).

## 3. Code claims verified green (spot-checked)

| Claim | Location | Result |
|---|---|---|
| settings_route mutates flags then persists | `router.rb:172-181` | ✔ (reorder is a real change, F4) |
| `enrich_status` merges by name, tolerant to absent table | `router.rb:196-221` | ✔ |
| `@catalog` in `Router::Server` | `router.rb:45`; `server.rb:868` | ✔ |
| `CITRI_AUTOUP_BACKENDS` in `Config::OPTIONAL`; `set_key` accepts it, writes `'value'` unescaped | `config.rb:31,110-118` | ✔ (justifies the Q7.3 quote/comma guard) |
| boot autoup parsing `split(',').strip.reject(empty?)` | `server.rb:654` | ✔ (Q7.2 matches exactly) |
| `conf_with_overrides` exists for CLI-override precedence | `server.rb:737` | ✔ |
| `status_reply` from fixed `BACKENDS` | `server.rb:244-253` | ✔ |
| `state_of` mapping | `server.rb:922-931` | ✔ (`stopping` already → inactive, F3) |
| `@clock` injected `-> { Time.now.to_i }` | `server.rb:824` | ✔ (phase_since/uptime epoch basis consistent) |
| `started_at` stamped only at `ready` | `supervisor.rb:216` | ✔ |
| stop leaves state `ready` during TERM/KILL (the R-36 bug) | `supervisor.rb:82-90,352-375` | ✔ |
| TERM_GRACE 15 / TERM_DEADLINE 90 / wait_ready 600 / LOG_TAIL_BYTES 2048 | `supervisor.rb:22,28-29,61` | ✔ |
| ACTION_TIMEOUT = 300, guard wraps actions, kills child on timeout | `server.rb:35,406-425` | ✔ (F2) |
| reaper excludes `stopping` already | `supervisor.rb:299` | ✔ (F3) |
| `refresh` arms fixed `pollMs` timer in `finally`; `action` ignores status; `update` own cycle | `controls.js:66-74,78-103,110-141` | ✔ |
| `setSetting` PUT → `loadSettings`, non-optimistic; `settingsEnabled = !daemonDown`; Settings `aria-busy={busy}`, no busy-disable; hot-toggles line | `controls.js:171-189`; `ControlsView.svelte:87,168,195` | ✔ |
| `ENGINE_STATE_VARIANT` frozen 5 states; `engineState` precedence as documented | `derive.js:33-55`; `controls.test.js:46-56` | ✔ |
| `controls.svelte.js` already forwards `settings`/`loadSettings`/`setSetting` | `controls.svelte.js:49-64` | ✔ (07 "no change needed" holds) |
| Catalog keys are strings from `config_*.ru` basenames | `catalog.rb:44-59` | ✔ (Q7.1 sort works; `mock` appears only with `config_mock.ru`) |
| Test line refs `router_test.rb:406/420/421`, `:338`; `page-controls.test.js` "exactly two options" (~:26) | verified | ✔ (±1 line on the last one, harmless) |

## 4. Decision

Pipeline may proceed once **B1** is corrected in `08-CONTEXT.md` (two-line
rename). Findings F2–F6 are recommended one-line CONTEXT edits to fold in at
plan time; none of them reopens a locked PO decision.
