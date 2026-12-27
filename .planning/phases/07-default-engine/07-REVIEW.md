---
reviewer: PM review gate (code-review subagent)
date: 2026-12-26
scope: full phase 7 diff 1f557f9..abbc2f7 (5 commits) vs 07-CONTEXT.md / 07-PLAN.md / REVIEW-CONTEXT.md (F4/F5/F6)
verdict: APPROVE
method: gsd-code-review (standard, diff-scoped) + ponytail-review principles applied inline (ponytail-review skill is not installed in this session's catalog; over-engineering pass done by hand against the diff)
---

# 07-REVIEW — default engine select + settings error codes

## Verdict

**APPROVE.** No blocking findings. The diff implements exactly the locked
decisions in 07-CONTEXT/07-PLAN; all REVIEW-CONTEXT gate items (F4, F5, F6)
are satisfied and pinned by tests. Two Minor/nit-level findings below are
follow-up material, not gates.

## Verification actually run (not assumed)

| Command | Result |
|---|---|
| `docker run --rm -v .:/app -w /app ruby:3.3 … rake test` (minitest 5.25.5, rack 3.2.9, rackup 2.3.1, webrick 1.9.2) | **416 runs, 2407 assertions, 0 failures, 0 errors, 0 skips** |
| Same container, `ruby -Ilib -Itest test/router_test.rb` | 59 runs, 284 assertions, 0 failures |
| Same container, `ruby -Ilib -Itest test/server_test.rb` | 100 runs, 413 assertions, 0 failures (incl. `BuildRouterDefaultEngineTest`) |
| `frontend: NPM_CONFIG_CACHE=… npm ci && npm test` | **143 pass, 0 fail** (includes the 8 new controls tests and 3 new page-controls tests) |
| `frontend: npm run build` | ✓ built (server + client), no errors |

First `router_test.rb` invocation printed a `test_helper (LoadError)` because
`-Itest` was missing; re-run with `-Ilib -Itest` and it passes — test file
itself is fine.

## Locked decisions — checked against source

| Decision | Status |
|---|---|
| GET returns exactly 4 keys; `catalog` sorted; `default_engine` string-or-null, never `''` | ✔ `router.rb:228-231` (`settings_payload`), `''`/nil normalized at init (`router.rb:56-57`) |
| PUT: absent key = unchanged; null/`''`/whitespace = clear (persists `CITRI_AUTOUP_BACKENDS=''`); string = trim; empty after trim = clear; else must be catalog key | ✔ `router.rb:186-204`; tests `router_test.rb` null/''/'   ' clear loop, trim+unknown-keys test |
| Forbidden chars `,` `'` `"` `\r` `\n` rejected **before** trim (`'qwen4\n'` → 400, not accepted-as-trimmed) | ✔ check at `router.rb:191-192` precedes `strip` at 193; pinned by `test_control_settings_put_default_engine_forbidden_chars_are_400` with `"qwen4\n"` and `"qwen4\r"` |
| PUT validation of the **whole** body before any persist (mixed valid+invalid → 400, nothing written, nothing mutated) | ✔ `changes` accumulates through all three blocks, persist at `router.rb:207`; pinned by `test_control_settings_put_mixed_invalid_persists_and_mutates_nothing` |
| Persist-before-mutate: 500 `conf_write_failed` leaves runtime unchanged | ✔ `router.rb:205-219`; pinned by `test_control_settings_put_persist_failure_leaves_all_state_unchanged` and the updated refusal→500 test asserting follow-up GET |
| PUT 200 = full 4-key body (REVIEW-CONTEXT **F6** item 1) | ✔ PUT returns `settings_payload`; asserted full-body in `test_control_settings_put_default_engine_returns_full_shape_and_persists` |
| Empty-change body `{}` → no persist call, 200 current state | ✔ `!changes.empty?` guard; pinned by `test_control_settings_put_noop_bodies_do_not_persist` |
| Persist lambda writes **only** keys present in changes (toggle-only PUT must not touch `CITRI_AUTOUP_BACKENDS` and vice versa) | ✔ `server.rb:873-881`; pinned by 4 tests incl. real-conf `BuildRouterDefaultEngineTest` (asserts `CITRI_BUSY_STRICT`/`CITRI_AUTO_SWITCH` keys absent, autoup value intact) |
| Boot read: first non-empty `CITRI_AUTOUP_BACKENDS` entry, no live conf re-read on GET (Q7.6); **deviation from R-33 wording noted (F5)** | ✔ `server.rb:869-871` with the deviation comment; GET returns memory only |
| F4: S5 persist-before-mutate explicitly recorded as a behavior change | ✔ `07-PLAN.md:136` ("Explicit behavior change (PO-acknowledged via S5, REVIEW-CONTEXT F4)") + `router.rb:205-206` code comment |
| F6 item 2: ghost option `(not installed)` assertion added | ✔ `page-controls.test.js` ("…verbatim, with a disabled ghost option") |
| UI: select `settings-default-engine`, label, `aria-describedby` hint, None first, ghost disabled, exact hint + bottom-line copy | ✔ `ControlsView.svelte:202-222`; hint/bottom-line copy byte-compared against the verbatim strings in `07-PLAN.md:398,403` — identical |
| Settings enabled during busy: `settingsEnabled = !daemonDown`, no busy gate | ✔ `ControlsView.svelte:87,184,195,205`; page test asserts select not busy-gated |
| `setSetting` non-optimistic PUT→`loadSettings`; error `settings <name> failed: <code>` with fallback | ✔ `controls.js:196-210`; 4 new failure-path tests (code, fallback, non-JSON body, non-string code) |
| New `requestJson` used only by `setSetting`; `loadSettings` keeps its own flow | ✔ `controls.js:151-166,168-192` |
| `ponytail:` comment for the per-key-atomic/non-transactional persist ceiling | ✔ `server.rb:874-878` |
| No new endpoint/conf key; no hot-apply; no confirm dialog; `action()`/`update()` untouched; CHANGELOG entry present | ✔ diff contains only the 9 planned files; CHANGELOG `Added` entry for the select |

Security/edge spot-checks (green): unknown body keys ignored (no mass-assignment);
wrong types (`123`, `true`, array, object) → 400; 413/415/401 paths untouched;
forbidden-char guard protects `Config.set_key`'s unescaped `'value'` write
(config.rb:110-118) — the guard is load-bearing, not cosmetic; ghost value
selectable? No — option is `disabled`, so the UI cannot PUT an unknown name.

## Findings (severity-ranked, non-blocking)

### 1. Minor — settings state can go permanently stale after a successful PUT whose re-read fails
- **Where:** `frontend/src/lib/controls.js:196-210` (`setSetting`) with `loadSettings` (`controls.js:168-192`); visible effect in `ControlsView.svelte:107`.
- **Why it matters:** `loadSettings()` swallows its own failures, so a PUT that
  succeeds followed by a failed re-read never triggers `setSetting`'s catch —
  `settingsError` says only `settings unavailable`, `settings` keeps the
  pre-PUT value, and `.finally(() => { select.value = defaultEngine })` reverts
  the select to it. `loadSettings` is called only from the mount `$effect` and
  from `setSetting` (no poll-cycle refresh), so nothing ever reconciles the
  select with the server (which already persisted the new value) until a page
  reload or another successful PUT. Rare (needs success-then-network-fail in
  the same chain) but it is a silent UI/server divergence with no recovery
  path.
- **Smallest fix:** one retry in `setSetting` —
  `.then(() => loadSettings())` → retry the re-read once (or, even smaller, a
  dedicated message such as `saved; refresh to confirm` when the re-read
  fails). Follow-up, not a gate.

### 2. Nit — dead defensive branches in `requestJson`
- **Where:** `controls.js:153` (`!response`) and `controls.js:156`
  (`typeof response.json === 'function'`).
- **Why it matters:** every real and test fetch impl returns a Response
  object; no test exercises a null/non-response return, so these guards are
  untested dead code — the kind that rots. Ponytail ladder: the guard isn't
  needed to hold the "never throws" contract (an absent response is already an
  exception path handled by the same catch).
- **Smallest fix:** `if (!response.ok)` with the `response &&` kept only if a
  test ever injects a nullable fetch. One-line simplification.

### 3. Nit — duplicated autoup parse line
- **Where:** `server.rb:654` (serve's autoup branch) and `server.rb:871`
  (boot-time default-engine read): identical
  `conf.fetch('CITRI_AUTOUP_BACKENDS','').to_s.split(',').map(&:strip).reject(&:empty?)`.
- **Why it matters:** two copies of the same parsing rule can drift (e.g. if
  the conf format ever changes). Two occurrences is right at the threshold —
  acceptable as-is.
- **Smallest fix:** either a one-line cross-reference comment on the second
  copy ("same parse as serve's autoup branch") or a tiny shared private
  helper; only worth it if 08 touches this line anyway.

### 4. Observation, no action
- `router.rb:230` `@catalog.keys.map(&:to_s).sort` — keys are already strings
  (catalog basenames), `map(&:to_s)` is redundant but harmless; not worth a
  diff on its own.
- `--set CITRI_AUTOUP_BACKENDS` precedence (07-PLAN edge table) holds by
  construction: `conf_with_overrides` merges before `build_router`, which
  reads the conf it is handed. There is no dedicated test for the override
  path, but none is in the plan's checklist either.
- Over-engineering pass otherwise clean: no new abstraction, no new
  dependency, no speculative config; test volume (13 router, 4 server, 8+3
  frontend) is proportionate to the pinned contract, not padded.

## Decision

Approve phase 7. Findings 1–2 can be folded into a follow-up commit or the
phase 8 work (they touch `controls.js`, which 08 will modify anyway); finding
3 is optional.
