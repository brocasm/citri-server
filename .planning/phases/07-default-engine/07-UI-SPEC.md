# Phase 7 — UI-SPEC: Default engine select in Settings

Scope: `frontend/src/lib/ControlsView.svelte` Settings section only. No new
view, no new component, no new CSS tokens, no new dependency. All copy is
English and the help text is locked in `07-CONTEXT.md` Q7.5 (copied verbatim
below).

## 1. Placement

Inside the existing `<section class="settings-section" aria-label="Settings"
aria-busy={busy}>`, in this order:

1. `<h2>Settings</h2>` (existing).
2. Strict mode toggle block (existing).
3. Auto-switch toggle block (existing).
4. **New** default-engine block: label + native `<select>`, then its hint
   paragraph.
5. Existing `{#if settingsErrorText}<p class="side-line" role="alert">...`
   block (reused unchanged; shows errors for all settings, including this
   one).
6. Existing bottom `.side-line` paragraph, text replaced (see §4).

## 2. Control markup contract

- Native `<select>` — do **not** use a bits-ui Select or any DaisyUI component.
  DaisyUI is not a dependency of this repo (`frontend/package.json`), and the
  implementation must reuse the existing `.controls select` styling from
  `frontend/src/app.css:222-225` (native select, `--bg`/`--fg`, border
  `--border`, radius 2px, min-height 24px). Wrap the block in an element that
  carries `controls` (e.g. `<div class="controls" style="margin-top:8px;">`) so
  the label/select density matches the Engine unit select; add no palette
  token and no new colour.
- Label: `<label for="settings-default-engine">Default engine` containing the
  `<select id="settings-default-engine" ...>`, matching the existing Engine
  unit label pattern. Visible label text is exactly `Default engine`.
- Select attributes:
  - `id="settings-default-engine"`
  - `aria-describedby="settings-default-engine-hint"`
  - `disabled={!settingsEnabled}` — **only** the existing daemon gate
    (`settingsEnabled = $derived(!daemonDown)`; `daemonDown = controls.daemonDown
    || !data`). Not gated by `busy`, not gated by any action state, no new
    saving flag.
  - event handler `onchange` (runes style; no `on:change`), reads
    `event.currentTarget.value`, calls
    `controls.setSetting('default_engine', value === '' ? null : value).catch(() => {})`.
  - The displayed selection is authoritative from
    `controls.settings.default_engine` (`null` → the `None` option). No local
    optimistic state that can outlive a refused/failed PUT; after a failed PUT
    the select must show the previous server value again. (The plan picks the
    mechanics: e.g. bind a local value to the server value and restore it in
    the handler/settle, or an effect that resyncs the element; the existing
    Engine unit local `$state` pattern must not be copied as-is because it
    would keep the rejected choice.)

### Option list (in this order, no enrichment)

1. `<option value="">None</option>` — always first.
2. One option per `catalog` entry, label = bare name, value = name:
   `{#each catalog as name (name)}<option value={name}>{name}</option>{/each}`
   (`catalog` = server array, already sorted; no engine/models text).
3. Ghost option **only** when `default_engine` is non-null and not present in
   `catalog`: `<option value={default_engine} disabled>{default_engine} (not installed)</option>`,
   selected while it is the current value. It is disabled so the user can only
   stay on it or choose `None` / a catalog entry.

### Derived values (names are plan-level, values are fixed)

- `defaultEngine = settings?.default_engine ?? ''` (string, or `''` for null).
- `defaultEngineMissing = settings?.default_engine && !catalog.includes(settings.default_engine)`.
- `catalog = Array.isArray(settings?.catalog) ? settings.catalog : []`.

Edge cases:
- `settings` null (loading) → select shows `None`, enabled per `settingsEnabled`;
  no separate loading state.
- Empty catalog → only `None` (+ ghost if stored value unknown).
- Stored value equals a catalog entry → that option selected once.

## 3. Help text (exact, locked — copy verbatim)

The hint paragraph gets `id="settings-default-engine-hint"` and the existing
`side-line` class (`<p class="side-line" id="settings-default-engine-hint">`).
Single paragraph, no added wording:

> Default engine — starts when citri-server next boots; not applied now. Saving
> replaces any multi-entry autostart list (e.g. from install --autoup). Use
> Engine unit + Switch to change the running engine immediately. Engines outside
> the two Engine unit controls (e.g. mock) start at boot but cannot be started
> or stopped from here.

## 4. Existing Settings bottom line (exact, locked)

Replace `Hot toggles — applied immediately and persisted to the server conf.`
with:

> Toggles apply immediately; the default engine applies at the next citri-server
> start. All are persisted to the server conf.

## 5. Error display

- Reuse the existing `<p class="side-line" role="alert">{settingsErrorText}</p>`
  inside the Settings section (no new alert element, no toast, no modal).
- The message comes from `controls.settingsError` via `setSetting`: on a
  refused/failed PUT it reads `settings default_engine failed: <code>` when the
  server returned a `code` (e.g. `invalid_settings`, `conf_write_failed`), else
  the existing fallback `settings default_engine failed` (Q7.8). A later
  successful load clears it (existing `loadSettings` behavior).
- On error the select returns to the server value (no optimistic retention).

## 6. Explicitly absent (do not build)

- No confirm dialog, no "apply now" button, no indicator/banner for
  "default ≠ mounted engine", no second select, no per-option metadata, no
  explanation popover, no new CSS file/token, no DaisyUI.

## 7. Accessibility & states

- Native select keyboard behavior; label associated via `for`;
  help linked via `aria-describedby`; error is `role="alert"` in the existing
  block; `aria-busy={busy}` remains on the section.
- Disabled states:
  - select disabled when `!settingsEnabled` (daemon unreachable or no status
    data yet) — same as the two toggles; remains enabled during an in-flight
    engine action (`busy` true does not disable Settings, Q7.7/S3).
  - ghost option individually `disabled`; all options available otherwise.
- No extra disable during PUT (parity with toggles, no saving flag).

## 8. Acceptance checks (static, plan-time tests)

Extend `frontend/test/page-controls.test.js` and keep existing checks green:

- `id="settings-default-engine"` present; label text `Default engine` with
  `for="settings-default-engine"`; `aria-describedby="settings-default-engine-hint"`.
- First option `value=""` labelled `None`; dynamic `{#each catalog}` options;
  no option labels other than None/catalog names/`<name> (not installed)`.
- Hint element has `id="settings-default-engine-hint"` and contains
  `next boots`, `multi-entry`, `mock`, `Engine unit + Switch`.
- Bottom line contains `the default engine applies at the next citri-server`.
- Ghost option markup exists with `disabled` and `(not installed)`.
- Select disabled expression uses `settingsEnabled` and `settingsEnabled`
  derives from `!daemonDown` only (no `busy`).
- No `apply now` text, no new confirm dialog near Settings.
- Update the existing "exactly two options qwen4 and muse" assertion to scope
  its `<option value="...">` scan to `#controls-backend-select` (the Settings
  select adds `value=""`), per `07-CONTEXT.md`.
- In `ControlsView.svelte`: no `on:change`, no `<slot>` (existing runes test).
- In `frontend/test/controls.test.js`: settings shape/error messages per
  `07-RESEARCH.md` §3.2 (DOM-free).
