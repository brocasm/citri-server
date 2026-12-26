# Phase 7 — Default engine at boot — PLAN

Base: `feat/default-engine-switch-ux` (citri-server / citri-dashboard).
Two serial waves (backend then frontend), one worktree per task, single-slot
execution (`omniroute/combo-coding-local`). Requirements: R-33, R-34, R-35.

## Goal

From the Controls Settings section, choose which engine starts by default when
`citri-server` boots (exactly one catalog name, or none), persist it in
`~/.config/citri-server/server.conf` through the existing
`CITRI_AUTOUP_BACKENDS` key, and read it back on the next boot. No hot-apply:
the immediate path stays the existing Engine unit select + Switch.

Success criteria (from `07-CONTEXT.md`):

- `GET /control/settings` returns `{ busy_strict, auto_switch, default_engine, catalog }`.
- `PUT /control/settings` accepts `default_engine` (catalog name, `null`/`''` for
  none), validates the whole body first, persists to `CITRI_AUTOUP_BACKENDS`,
  and mutates runtime state only after persistence succeeds.
- Invalid PUT → `400 { error: "invalid settings", code: "invalid_settings" }`,
  nothing persisted, nothing mutated.
- Persistence failure → `500 { error: "conf write failed", code: "conf_write_failed" }`,
  runtime unchanged, including `busy_strict` / `auto_switch`.
- Settings UI has a native `<select>` "Default engine" (None + runtime catalog +
  disabled ghost option when needed), a "next boot" hint, and shows the server
  error code.
- `CITRI_AUTOUP_BACKENDS` stays the only boot source of truth; boot parsing is
  unchanged (`split(',').map(&:strip).reject(&:empty?)`).

## Verified facts (do not re-search)

Backend:

- `Citri::Router::Server#initialize` (`lib/citri/router.rb:40-63`) has no
  `default_engine` keyword; `attr_accessor :busy_strict, :auto_switch` (l.31).
- `settings_route` (`lib/citri/router.rb:151-187`):
  - GET/HEAD returns `{ busy_strict:, auto_switch: }` only.
  - PUT: JSON content-type check (415), body > `MAX_SETTINGS_BODY` 1024 (413),
    `JSON.parse` failure/non-Hash (400 `body must be a JSON object`), boolean
    flags only (400 `invalid_settings`), then **mutates flags before calling
    `@settings_persist.call(flags)`**, returns the 2-key hash.
- `build_router` (`lib/citri/dashboard/server.rb:858-881`): `catalog =
  Catalog.discover(Config.config_dir(conf))`; `persist` lambda unconditionally
  writes both `CITRI_BUSY_STRICT` and `CITRI_AUTO_SWITCH` when `conf_path` is
  set; `Server.new` wiring has no `default_engine:`. `serve` passes `conf`
  already merged with `--set` (`conf_with_overrides`, `server.rb:737`).
- Boot autoup parsing (`server.rb:654`):
  `conf.fetch('CITRI_AUTOUP_BACKENDS', '').to_s.split(',').map(&:strip).reject(&:empty?)`.
- `Config::OPTIONAL` already contains `CITRI_AUTOUP_BACKENDS`
  (`config.rb:31`); `Config.set_key` accepts optional keys (l.110-134), writes
  `"#{key}='#{value}'\n"` with **no quote escaping**, atomic per key, raises
  `Config::Error` on write failure. **No change to `config.rb`.**
- `Catalog.discover(dir)` (`router/catalog.rb:44-62`) returns a Hash keyed by
  string backend names taken from `config_*.ru` (`config_dashboard.ru` skipped),
  sorted by filename; `MODELS = [...]` single-line makes an entry valid.
- `Router::Session` (`router/session.rb:30-54`): empty `CITRI_API_KEY` lets every
  route through; non-empty requires cookie or `Authorization: Bearer <token>`.
  `HostGuard` requires loopback `Host`.

Frontend:

- `controls.js` state `settings = null`, `settingsError = null`; `emit()` and
  `state` getter expose both. `loadSettings()` (`controls.js:148-167`) maps only
  `{ busy_strict, auto_switch }` and sets `settingsError = 'settings unavailable'`
  on failure without touching `daemonDown`. `setSetting()` (`controls.js:171-189`)
  PUTs `{[name]: value}`, throws generic `settings PUT non-2xx`, then
  `return loadSettings()`; catch sets `settings ${name} failed`. `action()` and
  `update()` are out of scope.
- `controls.svelte.js` already forwards `settings`, `loadSettings`, `setSetting`;
  no change.
- `ControlsView.svelte`: Settings derived values (l.83-87):
  `settings = $derived(controls.settings)`, `settingsErrorText`,
  `busyStrictOn`, `autoSwitchOn`, `settingsEnabled = $derived(!daemonDown)` with
  `daemonDown = $derived(controls.daemonDown || !data)`. `$effect` calls
  `controls.loadSettings()`. Settings markup is l.168-196: two Switch.Root
  blocks, error `<p class="side-line" role="alert">`, bottom line `Hot toggles —
  applied immediately and persisted to the server conf.` Engine unit select
  pattern is l.121-130.
- No DaisyUI dependency (`frontend/package.json`); style is custom `app.css`.
  `.controls select` exists (`app.css:222-225`); `.controls`, `.side-line`,
  `.settings-section`, `.drops-control` are existing classes. No new CSS/token.

Tests:

- `test/router_test.rb`: `CATALOG` keys `'muse'`, `'qwen4'` (l.10-13);
  `build_server(**opts)` passes unknown kwargs to `Server.new` (l.142-149);
  `env_for` always sets JSON content-type (l.151-160);
  `test_control_settings_get_returns_flags` exact 2-key hash (l.402-407);
  `test_control_settings_put_changes_flags_hot_and_persists` PUT body flags,
  follow-up GET exact 2-key hash l.420, `persisted == [{busy_strict: true,
  auto_switch: true}]` l.421; 500 test l.434-440 checks error string only.
- `frontend/test/controls.test.js`: settings tests l.256-357, exact deepEqual at
  l.275, 295, 328, 356; failure test l.331-357 returns `{error:'conf write
  failed'}` with no `code`.
- `frontend/test/page-controls.test.js`: l.27-33 scans all
  `<option value="([^"]+)"` across the component and expects `['qwen4','muse']`
  — must be scoped to `#controls-backend-select`; l.103-111 two Switch.Root;
  l.113-120 controls.settings/setSetting/loadSettings wiring.
- `test/server_test.rb`: no direct `build_router` test; `setup` (l.781-797)
  writes a conf with the seven required keys + `CITRI_API_KEY` in a tmpdir
  (`@conf`, `@dir`); `serve` tests use `FakeSupervisor` and leave the server
  running. A direct `build_router` harness is added in Wave 1 (see below).

Contract / data flow (locked, `07-CONTEXT.md` Q7.1–Q7.8):

- `GET /control/settings` 200 shape (order irrelevant):
  `{ "busy_strict": bool, "auto_switch": bool, "default_engine": string|null, "catalog": [string, ...] }`.
  - `default_engine`: catalog name string or `null`; **never `''` in GET**.
  - `catalog`: `@catalog.keys.map(&:to_s).sort` (names only; `mock` included iff
    `config_mock.ru` exists).
  - `default_engine` may be a stored value absent from the current catalog; it
    is returned raw.
- PUT body: unknown keys ignored; absent key = unchanged.
  - `busy_strict` / `auto_switch`: absent or `null` = unchanged; `true`/`false`
    = change; any other type = 400.
  - `default_engine`: absent = unchanged; `null` = clear; string:
    1. **Before trimming**, reject if it contains any of `,` `'` `"` `\r` `\n`
       → 400. (Required so `"qwen4\n"` is refused even though `String#strip`
       would remove the newline.)
    2. `strip`; if empty → clear (persist `''`); otherwise must be a key of
       `@catalog` (`@catalog.key?(name)`) → else 400.
    3. Any other type (boolean, number, array, object) → 400.
  - Any validation failure → `400 { error: "invalid settings", code: "invalid_settings" }`;
    nothing persisted, nothing mutated.
- PUT processing order (hard requirement): parse JSON → validate all fields →
  build `changes` hash containing only present/normalized keys (`:busy_strict`
  bool, `:auto_switch` bool, `:default_engine` string with `''` for none) →
  if `changes` non-empty and `@settings_persist` set, call
  `@settings_persist.call(changes)` (rescue `StandardError` → warn + 500
  `{ error: "conf write failed", code: "conf_write_failed" }`, return **without
  mutating memory**) → mutate memory (`@default_engine` becomes `nil` when the
  normalized value is `''`) → return 200 with the full 4-key GET shape.
- Empty/no-op body (`{}` or all keys null/absent): `settings_persist` is **not**
  called; 200 current 4-key state.
- **Explicit behavior change (PO-acknowledged via S5, REVIEW-CONTEXT F4):**
  previously a 500 from `settings_persist` occurred *after* `@busy_strict` /
  `@auto_switch` had been mutated; now persistence happens before mutation, so
  a 500 leaves all runtime fields unchanged. This is intentional and pinned by
  a new test. Toggle semantics on success are unchanged.
- **Deviation from ROADMAP R-33 wording (REVIEW-CONTEXT F5, brainstorm S5/S6):**
  `default_engine` is read from the conf once at boot in `build_router` (using
  the already `--set`-merged `conf`) into `@default_engine`; GET returns the
  in-memory value and a successful PUT updates memory after persisting. There
  is no live re-read of the conf file on GET.

## Waves and tasks

> Single-slot coding model: waves run one after another, one worktree each, no
> parallel coding. The two tasks touch disjoint files, but Wave 2 is sequenced
> after Wave 1 so the backend contract is merged before the UI track starts.

### Wave 1 — Backend contract and persistence (`07-default-engine-backend` worktree)

Task 1: `Router::Server` + `build_router` — `lib/citri/router.rb`,
`lib/citri/dashboard/server.rb`, `test/router_test.rb`,
`test/server_test.rb`. Branch from `feat/default-engine-switch-ux`.

TDD order:

1. **RED — tests only** (`test/router_test.rb`, `test/server_test.rb`):
   - `test/router_test.rb`:
     - Update `test_control_settings_get_returns_flags` to assert exact
       `{ 'busy_strict' => true, 'auto_switch' => false, 'default_engine' => nil,
       'catalog' => ['muse', 'qwen4'] }`.
     - Update `test_control_settings_put_changes_flags_hot_and_persists`: keep
       PUT body/persisted assertions; change follow-up GET to exact 4-key hash
       with `'default_engine' => nil` and `'catalog' => ['muse', 'qwen4']`.
     - Update/keep `test_control_settings_persistence_refusal_maps_to_500`:
       assert `code == 'conf_write_failed'` and a follow-up GET is unchanged
       (e.g. PUT `{"busy_strict": true}` on a server with `busy_strict: false` →
       500, then GET `busy_strict == false`).
     - New tests (use `build_server(default_engine: 'qwen4')` etc.):
       1. GET with `default_engine: 'qwen4'` returns `'qwen4'`; default returns
          `nil`; full 4-key exact hash both times.
       2. PUT `{"default_engine":"qwen4"}` → 200 **exact full 4-key body**
          (`busy_strict:false, auto_switch:false, default_engine:'qwen4',
          catalog:['muse','qwen4']`), persisted `[{default_engine: 'qwen4'}]`,
          follow-up GET `'qwen4'`. (REVIEW-CONTEXT F6 response-shape assertion.)
       3. PUT `{"default_engine":null}` and `{"default_engine":""}` and
          `{"default_engine":"   "}` (start from `default_engine: 'qwen4'`) →
          200, persisted `[{default_engine: ''}]`, GET `nil`.
       4. PUT `{"default_engine":"ghost"}` → 400
          `{error:'invalid settings', code:'invalid_settings'}`, `persisted`
          empty, GET unchanged.
       5. PUT `{"default_engine":"qwen4,muse"}`, `{"default_engine":"q'wen4"}`,
          `{"default_engine":"qwen4\n"}` → 400, nothing persisted.
       6. Mixed `{"busy_strict":true,"default_engine":"ghost"}` → 400, no
          persist, GET keeps prior `busy_strict` and `default_engine`.
       7. Wrong types `{"default_engine":123}`, `{"default_engine":true}`,
          array/object → 400.
       8. Toggle-only PUT `{"busy_strict":true}` on a server with
          `default_engine: 'qwen4'` → persisted `[{busy_strict: true}]` (no
          `:default_engine` key), `default_engine` unchanged; `{}` and
          `{"auto_switch":null}` → 200, `persisted` empty.
       9. Persist failure `build_server(default_engine: 'muse',
          settings_persist: ->(changes){ raise
          Citri::Dashboard::Config::Error, 'read-only' })`, PUT
          `{"busy_strict":true,"auto_switch":true,"default_engine":"qwen4"}` →
          500 `code 'conf_write_failed'`; follow-up GET keeps
          `busy_strict:false, auto_switch:false, default_engine:'muse'`.
     - Run targeted test and confirm RED (old code fails on unknown keyword
       `default_engine:`, GET hash, and the reorder assertions). Commit:
       `test(07-01): pin default_engine settings contract`.
   - `test/server_test.rb` (direct `build_router` harness):
     - Add helpers (test class setup tmpdir already exists):
       - Create a temp catalog dir under `@dir` with minimal
         `config_muse.ru` (`MODELS = ['muse']`) and `config_qwen4.ru`
         (`MODELS = ['qwen3-32b']`), so `Catalog.discover` is deterministic and
         does not read `~/.config/citri-server`.
       - Create a dedicated conf file (e.g. `@router_conf =
         File.join(@dir, 'router.conf')`) containing the seven required keys
         (same values as `setup`), `CITRI_CONFIG_DIR='<catalog dir>'`,
         `CITRI_API_KEY='tok-aaaa-1234'`, and
         `CITRI_AUTOUP_BACKENDS='qwen4,muse'`. Load with `Config.load`.
       - `build_router` call:
         `Citri::Dashboard::Server.build_router(conf, @supervisor,
         { socket_path: File.join(@dir, 's.sock'), token_path:
         File.join(@dir, 'token') }, handler: ->(*_args) { { 'ok' => true } },
         conf_path: @router_conf)`.
       - Rack env helper with `REQUEST_METHOD`, `PATH_INFO`, `QUERY_STRING`,
         `HTTP_HOST => '127.0.0.1:8082'`, `CONTENT_TYPE =>
         'application/json'`, `HTTP_AUTHORIZATION => 'Bearer tok-aaaa-1234'`,
         `rack.input => StringIO.new(body)`, `rack.errors => StringIO.new`.
     - New tests:
       1. GET `/control/settings` → 200, `default_engine: 'qwen4'`,
          `catalog` includes `['muse','qwen4']`, flags false.
       2. PUT `{"default_engine":"muse"}` → 200 response
          `default_engine:'muse'`; `Config.load(@router_conf)
          ['CITRI_AUTOUP_BACKENDS'] == 'muse'`; other conf keys intact
          (`CITRI_BUSY_STRICT` / `CITRI_AUTO_SWITCH` absent, not written).
       3. PUT `{"default_engine":null}` → 200, conf
          `CITRI_AUTOUP_BACKENDS == ''`, GET `default_engine nil`.
       4. Toggle-only PUT `{"busy_strict":true}` → conf keeps
          `CITRI_AUTOUP_BACKENDS == 'qwen4,muse'`, writes
          `CITRI_BUSY_STRICT == 'true'`.
     - Run and confirm RED (build_router does not pass `default_engine`, persist
       writes unconditional keys). Commit tests with the same RED commit or a
       second test commit (`test(07-01): pin build_router default engine wiring`).
2. **GREEN — implementation**:
   - `lib/citri/router.rb`:
     - Add keyword `default_engine: nil` to `initialize`; store
       `@default_engine = default_engine.nil? || default_engine.to_s.empty? ? nil : default_engine`
       (never `''` in memory/GET; ghost strings preserved).
     - Add private helper `settings_payload` returning
       `{ busy_strict: @busy_strict, auto_switch: @auto_switch,
       default_engine: @default_engine, catalog: @catalog.keys.map(&:to_s).sort }`.
     - In `settings_route`:
       - GET/HEAD returns `json(200, settings_payload)`.
       - PUT keeps existing 415/413/400 `body must be a JSON object` guards.
       - Validate ALL fields before any side effect; implement checks per
         contract above (boolean flags; default_engine raw forbidden-char check
         before trim, trim, empty→clear, catalog membership; unknown keys
         ignored). Invalid → 400 `{ error: 'invalid settings', code:
         'invalid_settings' }`.
       - Build `changes` with only present/normalized keys. If `changes` is
         empty, skip persistence; otherwise call `@settings_persist.call(changes)`
         only if `@settings_persist` is set; rescue `StandardError` → warn and
         return 500 `{ error: 'conf write failed', code: 'conf_write_failed' }`
         **before mutating**.
       - After successful persist, apply `changes` to `@busy_strict`,
         `@auto_switch`, `@default_engine` (empty string → `nil`).
       - Return `json(200, settings_payload)`.
     - Keep 405/allow header and all other router behavior unchanged.
   - `lib/citri/dashboard/server.rb` (`build_router`):
     - Compute `default_engine = conf.fetch('CITRI_AUTOUP_BACKENDS',
       '').to_s.split(',').map(&:strip).reject(&:empty?).first` and pass
       `default_engine: default_engine` to `Citri::Router::Server.new`.
     - Change `persist` lambda to write only keys present in `changes`:
       `if changes.key?(:busy_strict)` write `CITRI_BUSY_STRICT`
       (`'true'`/`'false'`); `if changes.key?(:auto_switch)` write
       `CITRI_AUTO_SWITCH`; `if changes.key?(:default_engine)` write
       `CITRI_AUTOUP_BACKENDS` with the string value (`''` for none).
     - Add `ponytail:` comment: `Config.set_key` is atomic per key, not per
       batch; a failure on a later key leaves earlier keys written while
       memory stays unchanged; upgrade path is a multi-key atomic rewrite if
       partial conf writes matter.
   - Run targeted tests then full Ruby suite. Commit:
     `feat(07-01): expose and persist default engine settings`.
   - F4/F5 notes: commit message or PR description must mention the
     persist-before-mutate behavior change (S5) and the boot-time-read deviation
     from R-33 wording.

### Wave 2 — Frontend Settings select and error codes (`07-default-engine-frontend` worktree)

Task 2: `frontend/src/lib/controls.js`,
`frontend/src/lib/ControlsView.svelte`, `frontend/test/controls.test.js`,
`frontend/test/page-controls.test.js` (+ one-line `CHANGELOG.md` entry).
Branch from `feat/default-engine-switch-ux` after Wave 1 is merged.

TDD order:

1. **RED — tests only**:
   - `frontend/test/controls.test.js`:
     - Update every settings `deepEqual` (l.275, 295, 328, 356) to include
       `default_engine: null, catalog: []` when mocks omit them (l.263/284 etc.).
     - Add tests:
       - `loadSettings` maps `{default_engine:'qwen4', catalog:['muse','qwen4']}`
         → same; absent/`''` `default_engine` → `null`; absent/non-array
         `catalog` → `[]`; non-string catalog entries filtered out.
       - `setSetting('default_engine', null)` PUT body is exactly
         `{"default_engine":null}` then `loadSettings()` re-read runs and
         settings settle to server response.
       - PUT failure with `{error:'invalid settings', code:'invalid_settings'}`
         → `settingsError === 'settings default_engine failed: invalid_settings'`
         and prior settings retained.
       - PUT failure with no `code` (`{error:'conf write failed'}`) →
         `settingsError === 'settings busy_strict failed'` (exact fallback).
       - PUT failure whose error body is non-JSON / `json()` rejects → fallback
         `settings ${name} failed`, no throw.
       - `loadSettings` failure still yields `settingsError === 'settings unavailable'`
         and leaves `daemonDown` false/unset.
   - `frontend/test/page-controls.test.js`:
     - Scope the "exactly two options qwen4 and muse" assertion (l.27-33) to
       the `#controls-backend-select` element (match `<select
       id="controls-backend-select"[\s\S]*?</select>` then scan its
       `<option value="([^"]+)"`), leaving role alertdialog/aria-busy checks.
     - Add static assertions per `07-UI-SPEC.md §8` and REVIEW-CONTEXT F6:
       - `id="settings-default-engine"`, `for="settings-default-engine"` with
         label text `Default engine`, `aria-describedby="settings-default-engine-hint"`.
       - `<option value="">None</option>` first (index before dynamic options),
         dynamic `{#each catalog as name (name)}` with bare `{name}` option
         label, no engine/models metadata in option labels.
       - hint `<p class="side-line" id="settings-default-engine-hint">` contains
         `next boots`, `multi-entry`, `mock`, `Engine unit + Switch`.
       - bottom line contains `the default engine applies at the next
         citri-server`, and old `Hot toggles — applied immediately` is absent.
       - ghost option exists with `disabled` and `(not installed)`, guarded by
         `defaultEngineMissing` derivation (`!catalog.includes(...)`).
       - select uses `disabled={!settingsEnabled}` and
         `settingsEnabled = $derived(!daemonDown)` only (no `busy` gate).
       - no `apply now` text; no new confirm dialog/near-Settings confirmation
         wiring for default_engine (default-engine handler does not call
         `openConfirm`).
       - no `on:change` in ControlsView; select value is driven by
         `defaultEngine` and the handler restores `select.value = defaultEngine`
         after `setSetting` settles (pins the non-optimistic reset).
     - Run frontend tests and confirm RED (old mapping lacks keys, no select
       markup/handler, option scan still unscoped). Commit:
       `test(07-02): pin default engine select and settings error codes`.
2. **GREEN — implementation**:
   - `frontend/src/lib/controls.js` (`createControlsCore`):
     - Add internal `requestJson(url, init)` inside the factory (uses
       `fetchImpl`): fetch; if `!response || !response.ok`, attempt
       `response.json()` (tolerate missing `json`/rejection) and extract `code`
       only when the parsed body is an object with a string `code`; throw an
       `Error` carrying `.code` (null when absent/unparseable); on success
       return the parsed JSON.
     - `loadSettings()`: keep its own fetch/error flow and
       `'settings unavailable'` message unchanged; change mapping to
       `{ busy_strict: value.busy_strict === true,
       auto_switch: value.auto_switch === true,
       default_engine: typeof value.default_engine === 'string' &&
       value.default_engine.length > 0 ? value.default_engine : null,
       catalog: Array.isArray(value.catalog) ?
       value.catalog.filter((x) => typeof x === 'string') : [] }`.
     - `setSetting(name, value)`: use `requestJson(settingsUrl, { method:
       'PUT', cache: 'no-store', headers: { 'content-type':
       'application/json' }, body: JSON.stringify({ [name]: value }) })`, then
       `.then(() => loadSettings())`; catch `(err)` sets
       `settingsError = err && err.code ? \`settings ${name} failed: ${err.code}\`
       : \`settings ${name} failed\`` and `emit()`. Do not change `action()` or
       `update()`.
   - `frontend/src/lib/ControlsView.svelte`:
     - Add derived values after existing Settings derivations:
       `catalog = $derived(Array.isArray(settings?.catalog) ? settings.catalog : [])`,
       `defaultEngine = $derived(settings?.default_engine ?? '')`,
       `defaultEngineMissing = $derived(settings?.default_engine && !catalog.includes(settings.default_engine))`.
     - Add handler `onDefaultEngineChange(event)`: capture
       `const select = event.currentTarget; const value = select.value;` then
       `controls.setSetting('default_engine', value === '' ? null : value).catch(() => {}).finally(() => { select.value = defaultEngine; })`.
       No local `$state` for this select; displayed value comes from
       `settings.default_engine`. After a failed PUT the server state is
       unchanged, so the select snaps back to the previous server value; after
       success `loadSettings` updates `settings` and the select shows the new
       value. Disabled state stays `disabled={!settingsEnabled}` (not gated by
       `busy`).
     - Insert in Settings, after the auto-switch `.drops-control` block and
       before the `settingsErrorText` block:
       ```svelte
       <div class="controls" style="margin-top:8px; margin-bottom:0;">
         <label for="settings-default-engine">Default engine
           <select id="settings-default-engine"
                   aria-describedby="settings-default-engine-hint"
                   disabled={!settingsEnabled}
                   value={defaultEngine}
                   onchange={onDefaultEngineChange}>
             <option value="">None</option>
             {#each catalog as name (name)}
               <option value={name}>{name}</option>
             {/each}
             {#if defaultEngineMissing}
               <option value={settings.default_engine} disabled>{settings.default_engine} (not installed)</option>
             {/if}
           </select>
         </label>
       </div>
       <p class="side-line" id="settings-default-engine-hint">Default engine — starts when citri-server next boots; not applied now. Saving replaces any multi-entry autostart list (e.g. from install --autoup). Use Engine unit + Switch to change the running engine immediately. Engines outside the two Engine unit controls (e.g. mock) start at boot but cannot be started or stopped from here.</p>
       ```
       (Exact hint text and option order locked by `07-CONTEXT.md` Q7.4/Q7.5
       and `07-UI-SPEC.md` §2-3; label `Default engine`; first option `None`.)
     - Replace the Settings bottom line with exactly:
       `Toggles apply immediately; the default engine applies at the next citri-server start. All are persisted to the server conf.`
     - Reuse existing `.controls`, `.side-line`, `select` styling; no new
       component, no new CSS, no DaisyUI, no confirm dialog/apply-now, no
       "default ≠ mounted" indicator.
   - `CHANGELOG.md`: add one `## Unreleased` Added line noting the Settings
     default-engine select persisting the boot engine via
     `CITRI_AUTOUP_BACKENDS` and `/control/settings` exposing
     `default_engine` + `catalog` (per AGENTS.md PR convention). Assign to this
     wave so files stay disjoint from Wave 1.
   - Verification: run `npm test` and `npm run build` (compilation check;
     static tests alone do not compile Svelte). Commit:
     `feat(07-02): add default engine select and settings error codes`.

## Edge cases and failure modes

| Case | Behavior |
|---|---|
| `CITRI_AUTOUP_BACKENDS='qwen4,muse'` at boot | `default_engine` = first non-empty entry `qwen4`; GET returns `qwen4`; saving `muse` writes `'muse'` (overwrites the list; help text warns); toggle-only PUT does not touch AUTOUP |
| Stored value absent from catalog (removed/broken `.ru`) | GET returns raw name; UI shows extra disabled selected option `<name> (not installed)`; PUT of that unknown name is 400; user can pick None or a catalog entry |
| Empty catalog | Only None (+ ghost if a stored value exists); any non-empty name PUT is 400 |
| `--set CITRI_AUTOUP_BACKENDS=...` | `serve` merges overrides before `build_router`; override wins for the invocation; PUT writes `conf_path` and updates memory |
| Chosen default equals (or differs from) mounted engine | No special behavior; persistence only, no switch/start |
| PUT mixed valid + invalid field | Whole request 400; nothing persisted, nothing mutated |
| PUT `default_engine` types bool/number/array/object | 400 `invalid_settings` |
| PUT string with `,` `'` `"` `\r` `\n` | 400 even if catalog would be permissive; checked before trimming |
| PUT `default_engine` null / `''` / whitespace-only | 200, conf key written `''`, GET `null` |
| Body `{}` / all keys null/absent | 200 current state; persistence not called |
| Conf root-owned / not writable | `Config.set_key` raises `Config::Error` → 500 `conf_write_failed`; runtime flags and `default_engine` unchanged (including toggles) |
| Second key of a mixed persist fails | Conf partially written (per-key atomic only), memory unchanged; documented `ponytail:` ceiling in `server.rb` |
| HTTP errors | 415 non-JSON, 413 oversized body, 400 non-object body, 405 method unchanged; auth/session unchanged |
| Frontend PUT refused (`invalid_settings`) / failed (`conf_write_failed`) | `settingsError` = `settings default_engine failed: <code>`; select returns to previous server value (no optimistic retention); no code → `settings default_engine failed` |
| `loadSettings` fetch failure | `settingsError = 'settings unavailable'`; does not set `daemonDown`; select shows None per server-derived default |
| Settings during an in-flight engine action (`busy`) | Settings remain enabled (`settingsEnabled = !daemonDown`); no locking added; last PUT wins if user changes twice quickly |
| Fast double change | Server processes PUTs in order; final `loadSettings` reflects server state; no client-side queue added |
| `action()` / `update()` | Unchanged in phase 7 (S4 helper wired into `action()` in phase 8, R-38) |

Security notes: no new endpoint/key; validation against `@catalog` and
forbidden-character guard prevent `Config.set_key` quote/comma injection;
validation completes before persistence; auth/session, CSRF JSON-only gate,
body limit and `HostGuard` are unchanged. No ENV reads added in `lib/`.

## Files touched

- Wave 1: `lib/citri/router.rb`, `lib/citri/dashboard/server.rb`,
  `test/router_test.rb`, `test/server_test.rb`.
- Wave 2: `frontend/src/lib/controls.js`,
  `frontend/src/lib/ControlsView.svelte`,
  `frontend/test/controls.test.js`, `frontend/test/page-controls.test.js`,
  `CHANGELOG.md`.
- Planning: `.planning/phases/07-default-engine/07-PLAN.md` (this plan).
- Untouched: `lib/citri/dashboard/config.rb`,
  `lib/citri/router/supervisor.rb`, `lib/citri/router/catalog.rb`,
  daemon / `/control/action`, `frontend/src/lib/controls.svelte.js`,
  `frontend/src/lib/derive.js`, `frontend/src/app.css` (no new CSS/tokens),
  README (in-app help carries behavior; no doc change required).
- No new files in production code; no new dependencies; no CSS/DaisyUI.

## Ponytail scope notes (deliberate skips + upgrade path)

- **No new endpoint, no new conf key, no conf migration**: existing
  `/control/settings` gains two fields; stores one name in
  `CITRI_AUTOUP_BACKENDS` through `Config.set_key`. Upgrade path only if PO
  wants an ordered list or separate key.
- **No hot-apply / apply-now / confirm dialog / "default ≠ mounted" banner**:
  effect is next boot only; help text says how to switch immediately via
  Engine unit + Switch. Add only if PO asks for immediate default switching.
- **No multi-entry preservation/ordered list**: saving a single default
  overwrites an `install --autoup` multi-entry list; stated in the hint.
  Add multi-select only if PO wants it.
- **No live conf re-read / SIGHUP / watcher / catalog rescan**: value is read
  once at boot into memory and updated by PUT. Documented R-33 wording
  deviation (F5). Add file watching only if runtime conf edits must appear
  without restart.
- **No `/control/action` allowlist widening**: `mock` can boot but is not
  controllable from Engine unit; stated in the hint.
- **No audit entry for settings, no unknown-body-key rejection, no generic
  sanitizer, no Settings lock during `busy`**: parity with existing toggles;
  add if security/UX requires.
- **No new CSS/DaisyUI/component**: native `<select>` inside existing
  `.controls`/`.side-line` styling; wraps in `.controls` so `.controls select`
  applies. No new palette tokens.
- **No README update**: behavior is in the Settings hint and tool copy; add
  README section only if users need external docs. One-line CHANGELOG entry
  kept per AGENTS.md.
- **No component/DOM test framework**: existing frontend suite is DOM-free;
  use pure core tests in `controls.test.js` + static source assertions in
  `page-controls.test.js`, plus `npm run build` for Svelte compilation.
- **`requestJson` only in `setSetting` this phase**: `loadSettings` keeps its
  own fetch/message; `action()`/`update()` untouched (phase 8, R-38). Helper
  stays internal to `controls.js`.
- **`Config.set_key` multi-key ceiling**: atomic per key, not per batch;
  `ponytail:` comment in `server.rb` names the ceiling and the upgrade path
  (atomic multi-key rewrite) if partial conf writes matter.
- **No `settings_persist` change for unknown future keys**: lambda handles
  only the three present keys; no generic writer abstraction.

## Verification commands

Ruby (Docker `ruby:3.3`, project convention; no host Ruby):
```bash
# targeted (fast iteration, Wave 1)
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && \
   ruby -Ilib test/router_test.rb && ruby -Ilib test/server_test.rb"

# full suite (final gate, Wave 1)
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```
(If `test/dashboard_build_test.rb` requires a built dashboard, build the
frontend first per README; that prerequisite is unrelated to this phase.)

Frontend (README recipe; run from `frontend/`):
```bash
cd frontend
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test
NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
```
Targeted frontend run: `cd frontend && NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache node --test test/controls.test.js test/page-controls.test.js`
(`package.json` `test` script is `node --test "test/*.test.js"`).

Expected RED evidence before GREEN:
- Wave 1: `ArgumentError` for unknown keyword `default_engine` in
  `build_server(default_engine: ...)`, GET/PUT hash mismatches, 500 reorder
  assertion failure, `build_router` missing default_engine/conditional persist.
- Wave 2: settings mapping deepEqual failures (`default_engine`/`catalog`
  missing), missing select/hint/ghost static assertions, option scan
  `['qwen4','muse']` breakage before scoping.

## Acceptance criteria

- [ ] GET `/control/settings` returns the exact 4-key shape with sorted
      `catalog` and `default_engine` string or `null`.
- [ ] PUT validates all fields first, rejects invalid types/names/forbidden
      characters/mixed bodies with 400 `invalid_settings`, persists only
      present keys (including `CITRI_AUTOUP_BACKENDS`), and mutates memory only
      after successful persistence.
- [ ] Persist failure returns 500 `conf_write_failed` and leaves
      `busy_strict`, `auto_switch`, `default_engine` unchanged; the S5/F4
      behavior change is explicitly recorded in the plan/PR and pinned by test.
- [ ] `build_router` reads first non-empty autoup entry at boot (with
      `--set`-merged conf), passes `default_engine:` to `Server.new`, and the
      persist lambda writes only present keys with the non-transactional
      `ponytail:` comment.
- [ ] Settings UI has the exact native select markup, None + catalog options,
      disabled ghost option, exact locked hint/bottom-line copy, server-derived
      selection with reset after failed PUT, code-bearing error message, and no
      apply-now/confirm/new CSS/tokens.
- [ ] `controls.js` has internal `requestJson`, maps the 4 settings fields with
      normalization, and `setSetting` formats errors as
      `settings <name> failed: <code>` with fallback; `loadSettings` keeps
      `settings unavailable`; `action()`/`update()` unchanged.
- [ ] Tests updated/added in `test/router_test.rb`, `test/server_test.rb`,
      `frontend/test/controls.test.js`, `frontend/test/page-controls.test.js`;
      red→green evidence captured; Ruby Docker suite and frontend tests+build
      pass.
- [ ] No production code outside the listed files; no dependency, endpoint, or
      conf key added; no commits or pushes by the planner.
