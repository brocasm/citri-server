# Phase 8 — UI-SPEC: switch progress panel in Engine control

Scope: existing `frontend/src/lib/ControlsView.svelte` (Engine control card)
only. No new view, no new component, no new dependency, no new CSS token.
All copy is English and follows `08-CONTEXT.md` Q8.7. Styling is **native HTML
+ existing `frontend/src/app.css` classes**; DaisyUI is not a dependency of
this repo (`frontend/package.json` has bits-ui/tailwind/svelte/vite only —
verified in 07-RESEARCH §2.4), so do not import or install DaisyUI.

## 1. Placement

Inside the existing `<section class="card" aria-label="Engine control"
aria-busy={busy}>` (`ControlsView.svelte:113`):

1. Existing daemon-offline banner / state banner (`:116-138`).
2. Existing Engine unit select hint `<p class="side-line"
   id="controls-backend-hint">` (`:139`).
3. **New** progress panel: `<section class="progress-panel"
   aria-label="Switch progress">` — **no `aria-live`** (1 s poll would spam).
4. Existing error banner (`{#if errorText}` `:141-147`), then existing
   `Backend details` table (`:149-168`), action buttons, Settings, confirm
   dialog, recent actions table (all unchanged).

The plan may place the panel just after the `Backend details` table instead
(Q8.7 allows either); keep it inside the Engine control card and do not add a
second card/view. Recommended: immediately before the `Backend details`
table, as above.

## 2. Data selection

In `<script>` (runes), derive one backend, never an aggregate:

```js
const progressBackend = $derived(
  backends.find((b) => b && isTransientPhase(b.phase)) ||
  backends.find((b) => b && b.backend === selected) ||
  backends.find((b) => b && b.backend === backendName) ||
  null
);
```

- Precedence: transient backend first (so auto-switch/reaper switches are
  visible), then the `Engine unit` selection (`selected`, local `$state`,
  values `qwen4`/`muse`), then the active backend hint (`backendName`), else
  `null`.
- `selected` stays the existing local state (`ControlsView.svelte:6`); the
  select remains the existing fixed `qwen4`/`muse` selector (do not extend
  it; `mock` and other supervisor-only engines are shown through the table
  and the panel when transient).
- `journal` = `Array.isArray(progressBackend?.journal) ? progressBackend.journal
  : []`; `phase` = `progressBackend?.phase`; `logTail` =
  `typeof progressBackend?.log_tail === 'string' ? progressBackend.log_tail :
  ''` (only shown when `phase === 'failed'`, per server contract).
- Visibility: hide the panel when `progressBackend` is `null`, or when
  `journal.length === 0 && logTail === ''`. Show as soon as a journal entry
  exists (during/after an operation) and keep showing the last journal after
  `ready`/`stopped` and plus `log_tail` after `failed`. On first load with no
  operation, no verbose empty state.
- `phase_elapsed` comes only from the server field (`progressBackend
  .phase_elapsed`), never from the browser clock; format with existing
  `fmtUptime()` (`EM_DASH` when absent). `journal[].ts` is epoch seconds and
  is formatted with existing `timeLabel(e.ts)`.

## 3. Markup contract

Inside the panel (in this order):

```svelte
{#if progressBackend && (journal.length > 0 || logTail !== '')}
  <section class="progress-panel" aria-label="Switch progress">
    <p class="progress-title">Switch progress — {progressBackend.backend}</p>
    <p class="side-line num">Phase: {enginePhaseLabel(progressBackend.phase)} · {fmtUptime(progressBackend.phase_elapsed)}</p>
    <ol class="progress-steps">
      {#each journal as e (e.ts + e.step)}
        <li class="num">
          {timeLabel(e.ts)} {stepLabel(e.step)}{e.detail ? ` — ${e.detail}` : ''}
        </li>
      {/each}
    </ol>
    {#if progressBackend.phase === 'failed' && logTail !== ''}
      <pre class="log-tail">{logTail}</pre>
    {/if}
  </section>
{/if}
```

Requirements and exact copy:

- `section.progress-panel` with `aria-label="Switch progress"`; no
  `aria-live`, no `role="status"`, no auto-scroll.
- Title: `Switch progress — {backend}` (em dash separator).
- Phase line: `Phase: {enginePhaseLabel(phase)} · {fmtUptime(phase_elapsed)}`
  (middle dot `·`; `fmtUptime` already returns `EM_DASH` for missing/invalid
  elapsed).
- Journal list: one item per entry, keyed `e.ts + e.step` as in CONTEXT;
  item text `{timeLabel(e.ts)} {stepLabel(e.step)}` and, only when `e.detail`
  is non-empty, ` — {e.detail}`. All text from whitelisted helpers, never raw
  server strings as labels/classes.
- Failure log: only when `phase === 'failed'` and `log_tail` is non-empty,
  `<pre class="log-tail">{log_tail}</pre>`; escaped text, no client-side
  truncation (server already bounds to `LOG_TAIL_BYTES` = 2048), scrollable
  within `max-height: 12rem`.
- `Backend details` table stays unchanged, including its raw daemon `state`
  cell and columns. The panel is the only place showing the fine supervisor
  phase/journal.
- No raw `b.phase`/`e.step` used as a CSS class or as text outside
  `enginePhaseLabel`/`stepLabel`.

## 4. Labels (in `frontend/src/lib/derive.js`, whitelists)

New names (B1 correction; existing `PHASE_LABELS`/`phaseLabel`
`derive.js:76,188` are the live `prefill|thinking|writing|tool_call`
vocabulary and must not be reused):

`ENGINE_PHASE_LABELS` (frozen, 7 keys):

| phase | label |
|---|---|
| `stopped` | `Stopped` |
| `stopping` | `Stopping` |
| `starting` | `Starting` |
| `waiting_ready` | `Waiting for readiness` |
| `restarting` | `Restarting` |
| `ready` | `Ready` |
| `failed` | `Failed` |

`enginePhaseLabel(phase)` → `ENGINE_PHASE_LABELS[phase] || EM_DASH`.

`stepLabel(step)` from a frozen whitelist of the 10 journal steps (same
English labels as the phase labels; unknown → `EM_DASH`):

| step | label |
|---|---|
| `stopping` | `Stopping` |
| `terminating` | `Terminating` |
| `exited` | `Exited` |
| `restarting` | `Restarting` |
| `starting` | `Starting` |
| `spawning` | `Spawning` |
| `waiting_ready` | `Waiting for readiness` |
| `ready` | `Ready` |
| `stopped` | `Stopped` |
| `failed` | `Failed` |

Also in `derive.js`:

- `TRANSIENT_PHASES = stopping, starting, waiting_ready, restarting`;
  `isTransientPhase(phase)` → true only for those strings;
  `isTransient(backends)` → true when any entry's `phase` (or `state` when
  `phase` is absent) is transient; empty/non-array/null → false. Used by
  `engineState` and imported by `controls.js` for poll cadence (single
  definition; do not duplicate the list in ControlsView).
- `ENGINE_STATE_VARIANT` becomes a frozen 6-key whitelist:
  `running:'success'`, `stopped:'secondary'`, `starting:'warning'`,
  `stopping:'warning'`, `restarting:'warning'`, `unknown:'danger'`. The badge
  in ControlsView still uses `ENGINE_STATE_VARIANT[state] || 'secondary'` and
  renders `{state}` (whitelist origin), now including `restarting`.
- `engineState()` precedence changes per Q8.4; ControlsView imports the same
  function unchanged. `failed` remains `unknown`; `stopping` is now visible
  from `phase` without busy.

## 5. CSS

Add at most two selectors to `frontend/src/app.css` (inside the existing
style block, near `.settings-section`/`.err-banner`), reusing existing
tokens and classes:

- `.progress-panel` — card-in-card panel consistent with the existing rail
  treatment: `margin-top: 12px; padding: 12px 14px; border: 1px solid
  var(--border); border-left: 4px solid var(--info); background: var(--card);
  border-radius: 2px;` (same geometry as `.settings-section` / `.inline-confirm`).
  Title uses existing text conventions (e.g. `.progress-title` optional
  inline style or reuse `<strong>`); step list can be plain `<ol>`/`<li>`
  with `font-size: 12px`, muted time, tabular numerals via `.num`; panel
  phase line uses existing `.side-line`.
- `.log-tail` — `margin: 10px 0 0; padding: 8px 10px; border: 1px solid
  var(--border); background: var(--bg); font-size: 11px; line-height: 1.4;
  overflow: auto; max-height: 12rem; white-space: pre-wrap; word-break:
  break-word;` — no client truncation, scrollable.

Do not add palette tokens, do not add DaisyUI, do not use Tailwind utility
classes as a substitute for existing classes, no CSS transitions required.
Light and dark themes inherit the existing `--bg/--card/--fg/--muted/--border/
--info` variables; verify both visually in the PO gate captures.

## 6. States and edge cases

- **Daemon down / no data**: `backends` is `[]`; panel hidden; existing
  offline banner/disablement untouched. `progressBackend` null → hidden.
- **No operation yet / never-started backend**: no `journal`/`log_tail` →
  hidden (no verbose empty state). Backend absent from supervisor table has
  no `phase`; panel hidden unless another precondition.
- **Switch/start in progress**: `progressBackend` is the transient backend
  (even if it is not `selected`, e.g. auto-switch/reaper); journal steps grow
  from poll updates; phase/elapsed line updates at each poll. Panel not
  `aria-busy` itself; the enclosing card already has `aria-busy={busy}`.
- **After ready/stopped**: last journal remains (server returns it on stable
  5 s polls); panel stays visible with final phase and elapsed until the next
  operation resets that backend's journal.
- **Failure**: phase `failed` + `log_tail` → panel shows journal and
  `<pre class="log-tail">`; server only sends `log_tail` in `failed`, so it
  disappears when phase leaves failed or is reset on next operation.
  Existing `err-banner` still shows the action error code
  (`action <kind> failed: <code>`) from `controls.js`; the panel does not
  replace it.
- **Supervisor-only backend (e.g. `mock`)**: appears in `backends` via
  `enrich_status`; if transient it is selected by the first predicate even
  though it is not in the Engine unit select; if only selected/active
  fallbacks match qwen4/muse, mock's completed journal is not shown (single
  backend, no aggregate). Not controllable via `/control/action` (existing
  allowlist unchanged).
- **Journal > 20 entries**: server keeps last 20; list shows what arrives.
- **Stable 5 s poll**: journal/log_tail stay present in payload (Q8.8);
  panel must not flicker/disappear when cadence returns to 5 s.
- **`phase_elapsed` absent/non-numeric**: `fmtUptime` renders `EM_DASH`;
  never tick from browser clock and never fabricate 0.
- **Unknown phase/step strings**: helpers return `EM_DASH`; no raw server
  text. `e.detail` is rendered only inside the escaped text line as supplied
  by server whitelist codes (no HTML injection; Svelte escapes expressions).

## 7. Accessibility

- `<section class="progress-panel" aria-label="Switch progress">` gives a
  named region; **no `aria-live`/`role="status"`** (polling at 1 s would
  announce constantly). No focus moves, no confirm change.
- `<pre class="log-tail">` is readable text with native scrolling; ensure
  keyboard focusability is not required (scroll container can be reached by
  keyboard scrolling; no tabindex needed unless the plan wants it).
- Existing `Engine unit` label/hint, error `role="alert"`, confirm
  `role="alertdialog"`, button disablement, `aria-busy` on card remain
  unchanged. New panel must not duplicate ids used by existing elements.
- Text uses existing color tokens; muted secondary text meets existing
  contrast conventions (`.side-line`, `.num`).
- Runes only: no `on:click`, no `<slot>` (static page tests).

## 8. Acceptance checks (static, plan-time tests)

Extend `frontend/test/page-controls.test.js` (keep existing checks green):

- `aria-label="Switch progress"` present in `ControlsView.svelte`;
- `enginePhaseLabel`, `stepLabel`, `fmtUptime`, `timeLabel` referenced from
  `#lib/derive.js` import; `isTransientPhase` referenced for selection;
  `{#each journal as e` present; `log_tail` present; `<pre
  class="log-tail">` present; no `aria-live` in the component.
- No `${b.phase}` / `e.step` interpolated as a class/text label outside the
  whitelist helpers (source check).
- Panel hidden condition contains both `journal` empty and `logTail` checks
  per §2.
- Existing assertions still pass: `#controls-backend-select` exactly two
  options `qwen4`/`muse`; two `Switch.Root`; exact Settings hint/bottom-line
  strings; `settingsEnabled = $derived(!daemonDown)` not busy-gated; no
  `on:click`; no `<slot>`.
- `app.css` contains `.progress-panel` and `.log-tail`, still no new palette
  tokens (no new `--` custom property declarations outside the existing
  token block; existing test can check `.btn`, `.state-banner`, etc. remain).
- `controls.svelte.js` still exposes no new state field (8 fields listed
  in CONTEXT) and no module-scope `$state`.

## 9. Explicitly absent (do not build)

- No SSE, no new endpoint, no separate journal fetch, no log viewer/filter,
  no multi-backend aggregate, no action history beyond existing `recent`
  table.
- No new dependency (no DaisyUI), no new palette token, no new view/card, no
  changes to the `Backend details` table columns or State cell.
- No client-side duration ticking (`setInterval`/rAF), no hard client
  timeout, no poll faster than 1 s, no poll while stable beyond existing
  5 s cadence.
- No changes to Settings (`loadSettings`, `setSetting`, `/control/settings`),
  `update()`, `controls.svelte.js`, `status_reply`, `BACKENDS`, action
  allowlist, or audit log.
