# Phase 9 — Update : journal de progression + log_tail — VERIFICATION

Branch `feat/update-log-tail`, HEAD `e60ab4f`. Verification agent ran every gate
below itself (actual output recorded); no source code was changed, nothing
pushed. `09-VERIFICATION-captures/` (10 PNGs) + `capture.mjs` (the reproduction
script) live in this directory; `.planning/` is gitignored except where
explicitly force-added.

## 1. Gates (run by verification agent)

### Ruby `rake test` — Docker `ruby:3.3`, repo root mounted at /src

```
gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test
# Running: ........................................................................... (dots)
Finished in 63.728162s, 7.3123 runs/s, 43.5914 assertions/s.

466 runs, 2778 assertions, 0 failures, 0 errors, 0 skips
```
Exit code 0. Matches the gate target (466 / 2778 / 0).

Caveat handled: the frontend bundle was re-copied into
`lib/citri/dashboard/build/` *during* the full run, so the two bundle-reading
suites were re-run in a fresh container against the final bundle:

```
ruby -Ilib -Itest test/dashboard_build_test.rb test/proxy_test.rb
13 runs, 350 assertions, 0 failures, 0 errors, 0 skips   (exit 0)
```

stderr noise in the full run is pre-existing (unused-variable warnings,
DEPRECATED assert_nil in router_test.rb:428/472/474 — fails in Minitest 6,
still green on 5.25.5; test-emitted `ECONNREFUSED`/`EPIPE` server logs; chown
warnings in containers). None affect the gate.

### Frontend `npm test` (frontend/)

```
ℹ tests 190
ℹ pass 190
ℹ fail 0
```
Exit code 0. Matches the gate target (190 pass).

### Frontend `npm run build` + bundle copy

```
> Using @sveltejs/adapter-static
Wrote site to "build"
✔ done
```
Exit code 0. `rm -rf lib/citri/dashboard/build && cp -R frontend/build/. lib/citri/dashboard/build/`
done; `lib/citri/dashboard/build/` contains `index.html`, `login.html`, `_app/`
(gitignored prerequisite, verified with `git check-ignore`).

## 2. Artifact verdicts carried forward

- **Security `09-SECURITY.md`: PASS WITH FIXES.** T-09-SC-1 (raw `log_tail`
  rendered) ACCEPTED: bounded ≤ 2048 bytes, `failed`-only, memory-only,
  token-gated endpoint, HTML-escaped `<pre>`.
- **Review `09-REVIEW.md`: APPROVE WITH FIXES.** All fixes verified in the
  tree at HEAD:
  - **F1** (`7e6d95c` "fix(09): bound log_tail without nil-scrub crash"):
    `server.rb:370-371` — `log.bytesize > UPDATE_LOG_TAIL_MAX ? log.byteslice(-UPDATE_LOG_TAIL_MAX..) : log`
    then `.scrub`, applied **at store time only**; `server.rb:392-393` reuses
    the stored value with an "already bounded + scrubbed at store time" comment.
  - **F2** (`d5dc70c` "fix(09): unique each-key for update journal steps"):
    `InfoView.svelte:108` — each-key is `e.ts + ':' + e.step + ':' + i`.
  - **Ring-cap-20 test** (`e60ab4f` "test(09): pin update journal ring cap at
    20"): in HEAD; covered by the green Ruby gate.
  - Accepted deviation (refresh catch guard `pendingKind !== 'update' || holding`)
    and accepted nits (uncapped terminal `detail` string, MAX+4 bytesize test
    bound) are recorded in 09-REVIEW.md and unchanged.

## 3. Requirement coverage (PLAN §traceability, ll. 586-589)

| Requirement | Tasks | Evidence |
|---|---|---|
| R-40 (step events + `failed[:log]` journal) | 09-01, 09-02 | updater/server code in tree; Ruby gate green |
| R-41 (`update` block in `/control/status`, audit unchanged) | 09-02 | server.rb:392-393 contract comment; gate green |
| R-42 (InfoView panel + derive whitelist + visual verification) | 09-03, 09-05, PO gate | panel renders per contract in all 8 state captures (§4) |
| R-43 (busy held to terminal + tests + bundle rebuild) | 09-04, 09-05, verification gate | controls.js holding logic + 190 frontend tests + bundle rebuild above |

## 4. Visual PO gate

Method: static server (`python3 -m http.server`) serving the rebuilt bundle at
`http://127.0.0.1:4183/monitor/` (SvelteKit `paths.base '/monitor'`; serving the
build dir at `/` fails to hydrate — asset URLs are root-absolute
`/monitor/_app/...`). All `/metrics*`, `/control/status`, `/control/action`,
`/control/settings` requests intercepted with Playwright `page.route`.
`/metrics/stream` aborted → app falls back to its own polling. Update states
driven by mutating the mocked `/control/status` `update` block; the real UI
flow (Info → Update → Confirm update → POST) was exercised for the busy state.
Theme via the app's own Theme button (default dark first, per PO). Captures in
`09-VERIFICATION-captures/`:

| Capture | Expected | Verified |
|---|---|---|
| info-idle-dark.png | no progress panel, update badges | ✓ |
| info-busy-installing-dark.png | `Update progress`, `Phase: Installing · 2s`, timed journal steps, button disabled, "Update installed — service restarting" | ✓ |
| info-failed-logtail-dark.png | `Phase: Failed · 3s`, `Failed — install_failed` step, `<pre class="log-tail">` 2-line stderr | ✓ |
| info-done-restarting-dark.png | title `Update — restarting`, `Phase: Complete`, no log_tail | ✓ |
| info-idle-light.png | light theme, no progress panel | ✓ |
| info-busy-installing-light.png | `Update progress`, `Phase: Installing · 4s` (elapsed advanced across 1s polls) | ✓ |
| info-failed-logtail-light.png | failed + log_tail in light | ✓ |
| info-done-restarting-light.png | `Update — restarting` in light | ✓ |
| controls-view-dark.png / controls-view-light.png | phase-8 ControlsView no-regression | ✓ |

Harness notes (not app defects):
- After a terminal phase releases the hold the app correctly stops 1s polling;
  the capture harness forces an immediate refetch (dispatching the app's own
  `online` event) and asserts state text before every shot, so no capture is
  stale.
- `capture.mjs` is kept next to the captures as the reproduction script.

Visual defects: **none blocking, none minor.** Rendered contract matches the
plan exactly (title swap on `done`, `timeLabel(step) — detail` rows, log_tail
only when `failed` and non-empty, panel hidden when the block is absent/empty).

Two behavioral observations, both per-plan, recorded for the PO's awareness:
1. `updateMessage` ("Update installed — service restarting") persists while the
   journal shows `Failed`. PLAN §3 states `updateMessage` is intentionally
   untouched by the refresh path; the panel itself is unambiguous (Phase line +
   red step + log tail). Fix later only if the PO asks.
2. The Update button re-enables as soon as the block is terminal (`failed` /
   `done` release busy). Correct per the holding contract (`updateActive` = not
   done/failed); noting it because a failed update immediately presents a
   re-runnable button — which is the intended retry affordance.

## 5. Verdict

**Phase 9 gates: PASS.** All acceptance numbers met (466/2778/0, 190/0, build
exit 0 + bundle in place), review fixes verified in source, visual PO gate
clean in both themes. Ready for the PO's merge/push decision.

Environment notes for the record: port 4173 was occupied by an unrelated
service (unauthorized proxy) — captures used 4183; all servers killed, scratch
files removed. Pre-existing untracked `citri-server-0.1.6.gem` at repo root
predates this session and was left untouched.
