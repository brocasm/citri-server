# Phase 7 — Research: default engine at boot

Research only (no production code). Branch `feat/default-engine-switch-ux`.
Sources read: `07-CONTEXT.md`, `BRAINSTORM-phases-7-8-2026-12-26.md`,
`REVIEW-CONTEXT.md`, `lib/citri/router.rb`, `lib/citri/router/catalog.rb`,
`lib/citri/router/supervisor.rb`, `lib/citri/dashboard/config.rb`,
`lib/citri/dashboard/server.rb`, `frontend/src/lib/controls.js`,
`controls.svelte.js`, `ControlsView.svelte`, `frontend/src/app.css`,
`frontend/package.json`, and the pinned tests.

## 1. Backend code today

### 1.1 `Router::Server#initialize` (`lib/citri/router.rb:40-63`)

Keywords today: `catalog:, supervisor:, dashboard:, forwarder: nil,
server_handler: nil, allowed_host: nil, busy_strict: false, auto_switch: false,
session: nil, settings_persist: nil, engine_host: '127.0.0.1'`.
Stores `@catalog`, `@busy_strict`, `@auto_switch`, `@settings_persist`.
No `default_engine` keyword or accessor exists yet. `attr_accessor
:busy_strict, :auto_switch` at line 31.

### 1.2 `settings_route` (`lib/citri/router.rb:151-187`)

- Dispatched from `server_route` before the `@server_handler.nil?` 503 guard
  (`router.rb:115-118`), so settings work without a control handler.
- `GET`/`HEAD` (line 153-154): `json(200, { busy_strict: @busy_strict,
  auto_switch: @auto_switch })` — only 2 keys.
- `PUT`:
  1. non-JSON content type → 415 `unsupported_media_type` (line 156).
  2. body read; `> MAX_SETTINGS_BODY` (1024, line 27) → 413 `{error:'body too
     large'}` (line 159).
  3. `JSON.parse` failure or non-Hash → 400 `{error:'body must be a JSON
     object'}` (lines 160-165) — note: no `code`.
  4. flags validated: `busy.nil? || [true,false].include?(busy)` and same for
     `auto` (lines 167-170) → else 400 `{error:'invalid settings',
     code:'invalid_settings'}`.
  5. **Mutation happens BEFORE persistence**: `@busy_strict = busy if !busy.nil?`
     and `@auto_switch = auto if !auto.nil?` (lines 172-173).
  6. `flags = { busy_strict: @busy_strict, auto_switch: @auto_switch }` (174)
     and `@settings_persist.call(flags)` if set (175-182). Any `StandardError`
     → warn + 500 `{error:'conf write failed', code:'conf_write_failed'}`
     (178-181).
  7. 200 returns `flags` (the 2-key hash, line 183).
- Other methods → 405, `allow: GET, HEAD, PUT` (184-186).
- `json` helper sets `content-type: application/json; charset=utf-8`,
  `cache-control: no-store`, `x-content-type-options: nosniff` (261-267).

### 1.3 `build_router` and persist lambda (`lib/citri/dashboard/server.rb:858-881`)

- Signature: `build_router(conf, supervisor, paths, handler: nil, conf_path: nil)`.
- `catalog = Catalog.discover(Config.config_dir(conf))` (868).
- `persist = if conf_path` lambda taking one `flags` hash; it **unconditionally**
  writes both keys on every PUT (869-874):
  ```ruby
  Config.set_key(conf_path, 'CITRI_BUSY_STRICT', flags[:busy_strict] ? 'true' : 'false')
  Config.set_key(conf_path, 'CITRI_AUTO_SWITCH', flags[:auto_switch] ? 'true' : 'false')
  ```
  No `CITRI_AUTOUP_BACKENDS` write, and not conditional on key presence.
- `Server.new(...)` (875-880) wires `catalog:`, `supervisor:`, `dashboard:`,
  `server_handler:`, `session:`, `allowed_host:`, `busy_strict:` (`conf[...] ==
  'true'`), `auto_switch: Config.truthy?(...)`, `settings_persist: persist`.
  No `default_engine:` passed.
- `serve` loads `conf = conf_with_overrides(Config.load(opts['conf']),
  opts['set'])` (624) and passes the resolved `conf` + `conf_path:
  opts['conf']` to `build_router` (650). `conf_with_overrides`
  (`server.rb:737-747`) merges `--set KEY=VALUE`, so a `--set
  CITRI_AUTOUP_BACKENDS=...` override is already visible in the `conf` passed
  to `build_router`. `build_router` reading `conf.fetch('CITRI_AUTOUP_BACKENDS',
  '')` therefore gets the CLI-precedence value, matching CONTEXT Q7.6.
- Boot autoup parse (`server.rb:654`):
  `conf.fetch('CITRI_AUTOUP_BACKENDS', '').to_s.split(',').map(&:strip).reject(&:empty?)`.
  `serve` computes it after `build_router` (654 after 650); autoup thread calls
  `sup.autoup!(names, logger:)` (665).
- `Supervisor#autoup!` (`lib/citri/router/supervisor.rb:158-168`): unknown name
  → `logger.warn("... unknown backend #{name.inspect} - skipped")`, continues;
  failed start warns too. Warn-skip conservation confirmed.

### 1.4 `Config` (`lib/citri/dashboard/config.rb`)

- `OPTIONAL = %w[CITRI_AUTOUP_BACKENDS CITRI_API_KEY CITRI_BUSY_STRICT
  CITRI_AUTO_SWITCH CITRI_PORT CITRI_CONFIG_DIR]` (line 31). `CITRI_AUTOUP_BACKENDS`
  is already allowed for read and write → no config.rb change needed.
- `Config.load` (57-94): required keys checked, optional absent-tolerant,
  strips one wrapping pair of single quotes (`raw[/\A'(.*)'\z/, 1] || raw`,
  line 83).
- `Config.set_key(path, key, value)` (110-134):
  - rejects key outside `KEYS + OPTIONAL` (111-113);
  - requires existing file (114-116);
  - line written verbatim as `"#{key}='#{value}'\n"` — **no quote escaping**
    (118) → justifies the Q7.3 rejection of `'`, `"`, `\r`, `\n` (and `,`);
  - replaces first/any line matching `/\A#{key}=/` (120-125), else inserts after
    the last `^[A-Z][A-Z0-9_]*=` line;
  - atomic per key (tmp + `File.rename`, 127-129); any `SystemCallError`/`IOError`
    → `Config::Error` (130-131). Not a multi-key transaction.
  - Empty string writes `KEY=''`; consumers treat `''` as absent.

### 1.5 Catalog (`lib/citri/router/catalog.rb`)

- `Catalog.discover(dir)` (44-62): `Dir.glob(File.join(dir, 'config_*.ru')).sort`,
  name = basename minus `config_`/`.ru`, skips `config_dashboard.ru`; entry
  `{ ru:, models: (nil if no MODELS), engine: engine_in(ru) }`; duplicate model
  across files raises `Catalog::Error`.
- Keys are **strings**, sorted by glob sort (basename order). `@catalog` is a
  plain Hash frozen at build time; no live rescan.
- `@catalog.keys.map(&:to_s).sort` is the CONTEXT catalog list; `mock` appears
  only if `config_mock.ru` exists.
- Production discovers the same dir twice at boot: `build_router` (`server.rb:868`)
  and `production_supervisor` (`server.rb:822`).

### 1.6 `serve` flow relevant to phase 7

- `conf = conf_with_overrides(...)` (624) → `build_router` (650) → autoup parsed
  from the same `conf` (654) → autoup thread (665). No other consumer of
  `CITRI_AUTOUP_BACKENDS` in `lib/`.

## 2. Frontend pattern today

### 2.1 `frontend/src/lib/controls.js`

- State vars `settings = null`, `settingsError = null` (24-25); `emit()` sends
  the full state object including both (32) and `state` getter returns them (216).
- `loadSettings()` (148-167):
  - sets `stopped = false` (149) — side effect: calling it keeps late replies
    alive; it is why `loadSettings()` before `start()` is tested.
  - `fetchImpl(settingsUrl, { cache: 'no-store' })`; non-ok → throw; `.json()`;
  - if stopped return; **maps to `{ busy_strict: value.busy_strict === true,
    auto_switch: value.auto_switch === true }`** (158) — drops any other fields;
  - `settingsError = null`; emit; failure → `settingsError = 'settings
    unavailable'` (164), emit; never touches `daemonDown`.
- `setSetting(name, value)` (171-189):
  - PUT `settingsUrl`, `cache: 'no-store'`, `content-type:
    application/json`, body `JSON.stringify({ [name]: value })` (174-179);
  - non-ok → throw generic `settings PUT non-2xx` (182) — **body/`code` not
    parsed**;
  - on ok → `return loadSettings()` (183);
  - catch → `settingsError = \`settings ${name} failed\`` (186), emit. No error
    code today. Swallows its own rejection (returns resolved promise).
- `action()` (78-103) ignores HTTP status entirely (`.then(() => null)`), do not
  touch in phase 7. `update()` (110-141) uses only `response.ok`.
- No `requestJson` helper exists yet.
- `settingsUrl` is injectable in options (line 9, default `/control/settings`).

### 2.2 `controls.svelte.js`

- Already exposes getters `settings`, `settingsError` and forwards
  `loadSettings: () => core.loadSettings()`, `setSetting: (name, value) =>
  core.setSetting(name, value)` (49-64). `onChange` copies all state fields
  (17-27). No change expected (CONTEXT confirms).

### 2.3 `ControlsView.svelte`

- Settings derived values (83-87): `settings = $derived(controls.settings)`,
  `settingsErrorText`, `busyStrictOn = settings?.busy_strict === true`,
  `autoSwitchOn`, `settingsEnabled = $derived(!daemonDown)`.
- `daemonDown = $derived(controls.daemonDown || !data)` (line 12). Therefore
  Settings are enabled only once status data exists and the daemon is up;
  `busy` does **not** gate them (matches Q7.7/S3).
- `$effect(() => { controls.loadSettings(); })` (89-91) — load on mount.
- Handlers call `controls.setSetting('busy_strict'|'auto_switch', next).catch(() => {})`
  (93-99) — non-optimistic; UI shows server value on next state emit.
- Settings markup (168-196): `<section class="settings-section"
  aria-label="Settings" aria-busy={busy}>`, `<h2>Settings</h2>`, two
  `.drops-control` blocks each with bits-ui `Switch.Root` (`id="settings-busy-strict"`,
  `id="settings-auto-switch"`, `checked`, `disabled={!settingsEnabled}`,
  `onCheckedChange`, `aria-labelledby` pointing at a sibling `<span
  class="text-muted">` label), then `{#if settingsErrorText}<p class="side-line"
  role="alert">{settingsErrorText}</p>{/if}` (192-194), then bottom line
  `<p class="side-line">Hot toggles — applied immediately and persisted to the
  server conf.</p>` (195).
- Engine unit select pattern (122-127): `<label for="controls-backend-select">Engine
  unit <select id="controls-backend-select" aria-describedby="controls-backend-hint"
  disabled={!selectEnabled} onchange={onSelect}>` with static options
  (`value="qwen4"`, `value="muse"`, `selected={selected === ...}`);
  `onSelect` reads `event.currentTarget.value` (72-78); hint is
  `<p class="side-line" id="controls-backend-hint">` (130).
- `selected = $state('qwen4')` is a local state for the Engine unit; the new
  settings select must instead reflect `controls.settings.default_engine`
  (server-derived). CONTEXT Q7.7 leaves the Svelte mechanics to the plan —
  note the pitfall: with an uncontrolled `<select>` whose DOM value was changed
  by the user, a failed PUT leaves state unchanged, so Svelte may not re-set the
  DOM value; the plan needs a controlled restore (e.g. bind + restore in
  handler/after settle, or key/effect resync). The Engine unit's `selected={...}`
  pattern does not by itself prove reset-on-unchanged-state.

### 2.4 Styling reality (important mismatch with the UI-phase instruction)

- `frontend/package.json` devDeps: svelte 5.63, SvelteKit 3.6, vite, tailwindcss
  4.3.5 + `@tailwindcss/vite`, bits-ui 2.24.3, adapter-static. **No DaisyUI
  dependency**; repo CSS is custom tokens/classes in `frontend/src/app.css`
  (`.controls select, .controls input` at 222-225; `.drops-control` 186;
  `.settings-section` 273-277; `.side-line` 214). Only login page mentions
  Tailwind native without DaisyUI.
- The task brief said "DaisyUI/native select styling only": DaisyUI is not
  installed here, so the correct ladder is **native `<select>` styled by the
  existing `.controls select` rule** (wrap the block in `.controls` or reuse the
  rule); adding DaisyUI is out of scope. `07-UI-SPEC.md` states this.

## 3. Pinned test shapes

### 3.1 `test/router_test.rb`

- `CATALOG` (10-13): `{'muse' => {ru:..., models:['muse']}, 'qwen4' => {..., models:['qwen3-32b']}}`
  → sorted catalog names `['muse','qwen4']`, no `engine` key.
- `build_server(**opts)` (142-149): strips `supervisor`, `forwarder`,
  `dashboard`, `catalog` (defaults) then passes `**opts` straight to
  `Router::Server.new` → new `default_engine:` kwarg is testable directly
  (`build_server(default_engine: 'qwen4')`). A keyword not accepted by
  `Server#initialize` raises `ArgumentError` (so `default_engine:` tests fail
  until the kwarg exists).
- `env_for` (151-160) always sets `CONTENT_TYPE => 'application/json'`.
- `test_control_settings_get_returns_flags` (402-407): asserts exact hash
  `{'busy_strict' => true, 'auto_switch' => false}` → must become 4 keys
  (`'catalog' => ['muse','qwen4']`, `'default_engine' => nil`).
- `test_control_settings_put_changes_flags_hot_and_persists` (409-422): PUT
  `{"busy_strict":true,"auto_switch":true}`; asserts parsed busy/auto (not
  exact body); follow-up GET exact 2-key hash at 420 → update; `persisted ==
  [{busy_strict: true, auto_switch: true}]` at 421 (CONTEXT: still valid,
  payload contains only present keys and no `:default_engine`).
- `test_control_settings_persistence_refusal_maps_to_500` (434-440): persist
  raises `Citri::Dashboard::Config::Error`; asserts 500 and error string only
  (not `code`). New 500 test should also assert `code == 'conf_write_failed'`
  and unchanged GET state (context test point).
- `test_control_settings_unauthenticated_is_401` (442-448).
- No existing settings test for mixed/unknown types; guard currently rejects
  any non-boolean/non-nil flag as 400 `invalid_settings`.

### 3.2 `frontend/test/controls.test.js`

- Settings tests 256-357. Mock GET bodies only carry `busy_strict` /
  `auto_switch` — after the mapping change, expected settings include
  `default_engine: null, catalog: []` everywhere.
- Exact `deepEqual` assertions at 275, 295, 328, 356 must gain the two keys per
  CONTEXT. Note line 263 returns only `{busy_strict:false}` → normalized
  `{busy_strict:false, auto_switch:false, default_engine:null, catalog:[]}`.
- PUT assertion at 327 checks body `{busy_strict:true}`; failure test at 338
  returns `{error:'conf write failed'}` with **no code** and only checks
  `settingsError` truthy (355). New tests needed for code extraction.

### 3.3 `frontend/test/page-controls.test.js`

- Static source assertions on `ControlsView.svelte` etc.
- **Line 27-33**: gathers `[...controlsView.matchAll(/<option value="([^"]+)"/g)]`
  across the whole component and `assert.deepEqual(options, ['qwen4','muse'])` →
  adding the Settings select's `<option value="">None</option>` breaks this;
  scope to `#controls-backend-select` (or filter), per CONTEXT.
- 42-46 CSS class presence (no select rule asserted).
- 77-87 enablement derivations + offline banner strings.
- 89-100 `controls.svelte.js` no module-scope `$state`, top-level decls empty.
- 103-111 exactly two `Switch.Root` (a select does not change this), ids
  `settings-busy-strict`, `settings-auto-switch`, `onCheckedChange`.
- 113-120 settings rewrite through `controls.settings` / `controls.setSetting(` /
  `controls.loadSettings()` / forwarding in `controls.svelte.js`.
- This file is the natural home for the new static select/hint/ghost assertions
  (including the REVIEW-CONTEXT F6 ghost `(not installed)` assertion).

### 3.4 `test/server_test.rb`

- No direct `build_router` test exists (only a comment at 880). Existing tests
  boot via `serve(supervisor: ..., handler: ...)` with a conf file in a tmpdir
  (setup 781-797; conf lacks `CITRI_CONFIG_DIR`, so `Catalog.discover` reads
  `~/.config/citri-server` unless the test sets it). `serve` leaves the server
  running (`--port 0`).
- For deterministic integration tests, call
  `Citri::Dashboard::Server.build_router(conf_hash, fake_supervisor, paths,
  handler: fake_handler, conf_path: @conf)` directly and invoke `server.call`
  with a Rack env. Needs `conf` hash with all required keys read by
  `build_router` (`CITRI_PUBLISHER_URL`, `CITRI_ALLOWED_HOST`,
  `CITRI_SERVER_SOCKET`, `CITRI_SERVER_TOKEN_FILE`, `CITRI_API_KEY` optional) and
  a `CITRI_CONFIG_DIR` pointed at the tmpdir with `config_*.ru` files if the
  catalog validation is exercised (otherwise catalog is whatever the real
  `~/.config/citri-server` has). A fake handler avoids daemon/socket wiring.
- Conf writer integration: after `build_router` with `conf_path: @conf`, PUT via
  `server.call`, then `Config.load(@conf)` assertions. `Config.set_key` needs
  `@conf` to exist on disk (setup creates it).
- `CITRI_CONFIG_DIR` is an OPTIONAL key; `Config.load` may read it; no change
  needed.

## 4. Mismatches / flags vs CONTEXT (for the planner)

1. **Persist writes unconditional keys** — `server.rb:869-874` writes both
   `CITRI_BUSY_STRICT` and `CITRI_AUTO_SWITCH` on every PUT today. Q7.3 requires
   writing only keys present in the payload (so a `default_engine`-only PUT must
   not touch flag keys, and a toggle-only PUT must not touch
   `CITRI_AUTOUP_BACKENDS`). The persist lambda must be made conditional on key
   presence; existing test 421 stays green because its body has both flags.
2. **GET/PUT shape** — today GET/PUT expose/return only 2 keys; adding
   `default_engine` and `catalog` changes the pinned exact hashes (test 406, 420)
   and `loadSettings` mapping (which currently drops unknown fields). CONTEXT
   covers this; no decision change.
3. **Mutation before persist today** (`router.rb:172-181`) — reorder is a real
   behavioral change for toggles (REVIEW-CONTEXT F4: keep, mark in PLAN as
   PO-acknowledged S5 behavior change).
4. **DaisyUI not present** — repo uses custom `app.css` + native `<select>`
   (`.controls select`); do not add DaisyUI or new tokens. The task's
   "DaisyUI/native select" resolves to native select + existing `.controls`
   styling. No new CSS is required if the block is wrapped in `.controls`.
5. **Select reset mechanics** — the existing Engine unit select is driven by
   local `$state`; the new select must be server-driven (`settings.default_engine`)
   and return to the server value after a failed PUT. Q7.7 leaves mechanics to
   the plan; flag that a plain `selected={...}`/uncontrolled select can leave the
   DOM showing the user's rejected choice when state did not change.
6. **`ActionGuard` status/reply shapes** — unaffected (phase 7 does not touch
   `/control/action`).
7. **Ghost option edge case** — a `default_engine` stored outside the current
   catalog (file removed/broken) is returned raw by GET; UI must render it as a
   disabled selected option `<name> (not installed)`. `catalog` is a names-only
   array; option labels are bare names.
8. **REVIEW-CONTEXT F6 additions to carry into the plan tests**: assert PUT 200
   full 4-key body in the new default_engine test; add a static assertion for
   the ghost `(not installed)` option in `page-controls.test.js`.
9. **No `test/server_test.rb` `build_router` harness exists** — the plan must
   create the direct-call helper (see §3.4); avoid depending on the real user
   config dir. Ensure `CITRI_CONFIG_DIR` points at a tmpdir with the needed
   `config_*.ru` files.
10. **Line references in CONTEXT spot-checked and correct** (router.rb 172-181,
    config.rb 31/111, server.rb 654/868/737/822, catalog keys strings, controls.js
    78-103/171-189, ControlsView 87/168/195). No contradiction with locked PO
    decisions found.

## 5. Minimal implementation map (facts only, not code)

- `router.rb`: add `default_engine: nil` kwarg + store; GET returns 4-key shape
  `{busy_strict, auto_switch, default_engine: @default_engine, catalog:
  @catalog.keys.map(&:to_s).sort}`; PUT validate all fields first, build
  `changes` with only present keys (normalize default_engine), call persist
  before mutating memory, then mutate, then return the same 4-key shape.
- `server.rb`: compute `default_engine` from `conf.fetch('CITRI_AUTOUP_BACKENDS',
  '').to_s.split(',').map(&:strip).reject(&:empty?).first`; pass to
  `Server.new`; make `persist` write only present keys
  (`CITRI_BUSY_STRICT`, `CITRI_AUTO_SWITCH`, `CITRI_AUTOUP_BACKENDS` with `''`
  for nil/empty), with a `ponytail:` comment on non-transactional multi-key
  write. `Config`/`Catalog`/`Supervisor` unchanged.
- `controls.js`: internal `requestJson(url, init)` (non-ok → attempt `json()`,
  extract `code`, throw Error with `.code`), map settings 4 fields with
  normalization, have `setSetting` include code in `settingsError`; leave
  `loadSettings` failure message and `action`/`update` unchanged.
- `ControlsView.svelte`: Settings select per `07-UI-SPEC.md`.
- Tests updated/extended as listed in CONTEXT §Points de test + F6.

## Open questions

None blocking; see §4 flags for plan-time choices (Svelte select reset
mechanism, direct `build_router` test harness).
