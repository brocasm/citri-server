# Changelog

All notable changes to this project are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

## v0.1.19 — 2027-01-01

## v0.1.18 — 2027-01-01

## v0.1.17 — 2027-01-01

### Added
- Settings batch writes are atomic: `Config.set_keys` stages every key and commits
  the whole batch with a single tmp write + rename, so a mid-batch failure leaves
  the conf file byte-identical and the runtime unchanged (the `500
  conf_write_failed` response is now truthful).
- Static route hardening: undecodable percent-encoded `/monitor` paths (invalid
  UTF-8 such as `%FF`/`%C3`) return 404 before the containment check instead of
  raising; dot-segment, dotfile, and containment defenses unchanged.

### Added
- Recorder snapshot gains an additive `active` list: bounded (max 64) in-flight
  requests with a `progressing` flag (`false` until the first `:progress`).
- Live and active views expose `predicted_n`/`predicted_ms`, set only from
  explicit decode progress fields (valid values only; `null` until observed).

### Changed
- `live` no longer shows a waiting (pre-progress) request: a request becomes
  live only after its first `:progress`; the FIFO fallback was removed.
- `cached_tokens` is `null` when no cache measurement was observed (history and
  `engine_lost` rows); the cumulative cold-cache counter still only counts an
  explicitly observed numeric zero.
- Decode UI copy says "pieces", not "tokens" (output_pieces is a piece count).

### Fixed
- `:resume` and `:checkpoint` events are consumed safely: no warning, no state
  change, no finish, and no fabricated cache identity.
- Loop-guard badges now correlate on the guarded request's own response id
  instead of the next live snapshot id; the guarded-id ring is bounded at 50
  with an observable `overflow` on `/control/status` `loop_guard.attribution`.
- Fragmented SSE/JSON egress frames are reassembled across writes and trailing
  fragments are flushed at stream end. Honest limits unchanged: buffered
  completions are never interrupted (annotate/detect only), and a streaming stop
  closes the relay with synthetic stop frames — no upstream cancellation.

### Added
- Auto-update (phase 17 / Gitea #27): the update journal now names the gem on
  every step, compares the locally installed version + cached `.gem` SHA-256
  against the RubyGems target, and skips download + install when identical
  (new `unchanged` step). Failure reasons are whitelisted tokens (`http_404`,
  `timeout`, `network_error`, …) — never exception text, so no URL/host leaks.
- Partial restart: when at least one gem was installed but another fails (or a
  timeout hits after a `ready` gem), the service still restarts to activate the
  installed gems; the reply carries `restart: true` + `installed` + `failed`.
  A success with only unchanged gems does not restart (`Already up to date`).
- `/control/status` `update` block gains an additive `duration` (seconds since
  update start); the UI phase line disambiguates total run time from time
  since failure (`Phase: Failed · ran 3m 24s · failed 1m 2s ago`).

### Fixed
- Auto-update failure entries are no longer duplicated, and every failure now
  carries a bounded, scrubbed `log_tail` (synthesized from gem + code/reason
  when no process log exists). The HTTP layer preserves the daemon's error
  string end to end, so the toast names the failing gem.
- Update journal cap raised 20 → 64 entries.

## v0.1.16 — 2027-01-01

## v0.1.15 — 2027-01-01

## v0.1.14 — 2026-12-30

### Added
- HF25 Recorder `engine_lost`: closing the engine child with a request still
  in flight now appends a visible `finish: 'engine_lost'` history entry
  (zero usage, never fabricated) instead of dropping the request silently.
- HF25 metrics/serving correlation: `/metrics` and `/control/status` expose
  `metrics_backend` + `metrics_backend_mismatch` (metrics relayed from a
  backend other than the mounted engine); the Live view notes the mismatch.
- HF25 reject logging (citri-core): 400 `ArgumentError` rejections are now
  `warn`-logged in engine logs (message carries prompt_tokens/context_size).

### Added
- Dashboard settings page at `/monitor/settings` with server-side persistence
  of the live settings (no browser storage).
- Router loop guard (ingress/egress): repeated similar prompts are annotated,
  repeated engine responses are stopped, and guarded live/request rows are
  tagged `loop_guarded` with a `loop guarded` badge in Requests and WIP.
- Loop-guard settings `CITRI_LOOP_GUARD_ENABLED`,
  `CITRI_LOOP_GUARD_THRESHOLD`, and `CITRI_LOOP_GUARD_SIMILARITY`, exposed
  and updated through `/control/settings`.

### Changed
- Live view: removed the redundant Model, live tok/s, and Queued KPI cards;
  model now appears in the header next to a Settings link.
- WIP queue drops are muted except the first, and the WIP card frosts over
  when a cold-cache prefill is active.
- Requests rows show a ❄ marker for cold-cache (zero cached tokens) rows.
- The Live view shows one cumulative `Cold: N` count. The `/metrics` snapshot
  exposes it as `totals.cold_cache_total`; it accumulates since recorder boot
  and only counts requests with an explicitly observed zero cache measurement.

### Added
- HF25 Recorder `engine_lost`: closing the engine child with a request still
  in flight now appends a visible `finish: 'engine_lost'` history entry
  (zero usage, never fabricated) instead of dropping the request silently.
- HF25 metrics/serving correlation: `/metrics` and `/control/status` expose
  `metrics_backend` + `metrics_backend_mismatch` (metrics relayed from a
  backend other than the mounted engine); the Live view notes the mismatch.
- HF25 reject logging (citri-core): 400 `ArgumentError` rejections are now
  `warn`-logged in engine logs (message carries prompt_tokens/context_size).

### Added
- Oracomputing Muse-Glimmer-1.5-30B-Ora (3.1bpw) backend: `examples/config_ora.ru`
  resolves the model, DFlash-2 drafter and INT4 vision projector through
  `Citri::HFCache` (download + resume on first start); discoverable as backend
  `ora` / `Muse-Glimmer-1.5-30B-Ora-3.1bpw` (`recode: false`: the 3.1bpw
  scales vary within 256 weights, so the fast Q4_K recode raises RecodeError).
- Switch progress: fine supervisor phases (`stopping`/`waiting_ready`/`restarting`), `/control/status` step journal + `log_tail` on failure, 1 s/5 s adaptive polling with `busy` held until stable, and the Engine control progress panel.
- Settings default-engine select: choose the engine started at the next citri-server boot (or None) via `CITRI_AUTOUP_BACKENDS`; `/control/settings` now exposes `default_engine` + `catalog`, and settings errors surface the server error code.
- Update progress: per-gem step journal in `/control/status` (`phase`/`journal`/`log_tail` on failure), 1 s polling with `busy` held until terminal, and the Info update progress panel.
- Engine-loss visibility: supervisor `lost` tracking, `/metrics` snapshot overlay (`instance`/`serving_backend`/`engine_state`/`lost`) with degraded 200, LiveView engine-status trace card and `engine_lost` filter in RequestsView.

### Changed
- Update logging is explicit in the service log: per-step `update gem=… step=…`
  lines, per-gem `outcome=installed/failed` lines with `duration_ms` and a
  2048-byte stderr tail, and terminal `update ok` / `update failed` lines. The
  UI update toast now surfaces the server `code`/`error` (e.g.
  `Update failed (busy)`) instead of a generic message. `audit.jsonl` stays
  code-only.
- Recorder history: a `:start` arriving before the previous request's `:finish`
  no longer discards that request — superseded active requests are buffered
  until their real `:finish` completes the entry (or `close` flushes them as
  `engine_lost`), so history, totals, stats and finish counts keep every
  treated request without fabricating usage values.
- WIP header: the text "x in flight at the router" is replaced by one lemon
  drop per request waiting for the engine slot (`queuedExtra`), and
  `queuedExtra` is clamped to a non-negative integer.
- Control daemon plan now follows the discovered catalog (boot-time
  `Catalog.discover` injected into the daemon): any discovered backend —
  e.g. `ora` — is reportable via `/control/status` and controllable via
  `/control/action`, instead of the frozen `qwen4`/`muse` allowlist.
  Status and action replies drop the `unit` field (backend names only),
  and the Controls select lists the discovered backends.

### Fixed
- WIP card no longer jumps to the last received request: the Recorder keeps a
  bounded FIFO pool (cap 64) of in-flight requests instead of one `@active`
  slot, so `live` stays on the request that emitted the latest `:progress`
  (the slot holder) with a FIFO fallback before the first `:progress`, and a
  queued `:start` no longer hides or freezes the processing request. `close`
  flushes every queued request as `engine_lost`.
- Auto-update restart hardening: the INT/TERM trap now calls `exit!(0)` in an
  `ensure` (even when `stop` raises, after a best-effort engine shutdown), so
  systemd `Restart=always` / OpenRC `supervise-daemon` reliably reloads the new
  gem. The production `serve` path now wires the trap's graceful engine
  shutdown (`on_shutdown` → supervisor `shutdown!`, blocking mode only), which
  was previously never passed and never ran. OpenRC templates now supervise the
  process (`supervisor=supervise-daemon`,
  `respawn_delay=3`, `respawn_max=0`) instead of `command_background=false`,
  and the boot log gains `(citri-server <VERSION>)` plus a restart-requested
  line (`control restart requested: TERM self pid=...`) before TERM.
- Restart after dashboard update: the production serve path now installs a
  terminating INT/TERM trap (`serve_thread` → `stop` + `exit!`) — the daemon
  previously swallowed TERM (closing only its unix socket), leaving a live
  ruby process with no HTTP listener, so systemd `Restart=always` never
  fired after an update and even a manual `systemctl restart` hung until the
  wedged process was force-killed.
- Supervisor reaper polls the non-blocking `reap` probe (WNOHANG in production)
  instead of treating one `false` as child death — a live, still-loading engine
  was wrongly marked `engine_exited` ~0.5 s after spawn.
- Switch/start now gates on VRAM before spawning: polls AMD sysfs
  `mem_info_vram_used` up to `CITRI_VRAM_WAIT` (120 s) for used VRAM at or
  below `CITRI_VRAM_MAX_USED_MB` (2048 MB, hand-edited conf only), re-sends
  KILL to unreaped engine pids at the deadline, and fails `vram_busy` instead
  of spawning into a full GPU. All spawned engine pids are tracked so TERM/KILL
  escalation reaches leaked rackup children.
- `/control/action` read deadline raised from 30 s to 300 s (matching
  `Server::ACTION_TIMEOUT`) and the daemon/Bridge read loops now keep polling
  past an empty 50 ms `wait_readable` instead of breaking on the first miss:
  a switch that stops the active engine, waits for VRAM and boots the target
  previously reported `timeout` while the daemon completed it in the background.

## v0.1.9 — 2026-12-26

### Changed
- Executable renamed `citri-control` → `citri-server`: the `exe/citri-server`
  binstub, the `Citri::Dashboard::Server` module (was `Control`), `CITRI_SERVER_*`
  conf keys (was `CITRI_CONTROL_*`), and all `citri-control` paths (runtime
  dir, socket, audit log). Existing installs re-run `citri-server install` to
  regenerate the unit/conf with the new names and paths.

### Fixed
- `install` creates the audit log's parent directory (default
  `/var/lib/citri-server`) and hands it to the install user — the daemon
  previously hit ENOENT on every audit write and lost history.
- `install` preserves `CITRI_API_KEY` from a legacy conf (pre-rename
  `CITRI_CONTROL_*` keys) the new parser rejects, instead of silently
  generating a fresh key and rotating the live credential.
- Update action no longer reports `install_failed` on engine gems: per-gem
  install budget raised 180 s → 900 s and `UPDATE_TIMEOUT` to outlive the
  whole gem list (engine gems compile llama.cpp from source on install).
  Installed versions are now visible to the running process (gem cache
  refresh after each install).

## v0.1.8 — 2026-12-26

## v0.1.7 — 2026-12-26

### Added
- Info tab update button: manually install available updates for the
  dashboard, `citri` and catalog backends from RubyGems (SHA-256 verified), then
  restart the service; no background auto-update.
- Release workflow pushes `citri-server` to RubyGems (idempotent,
  token only as `GEM_HOST_API_KEY` in an ephemeral container).

### Fixed
- Gem build now hard-requires `lib/citri/dashboard/build/index.html` (build stays gitignored; the gate prevents shipping a dashboard-less gem).
- Engine gem versions/update badges resolve gems whose extension lives
  under `ext/citri/engine/`; dashboard update status now uses RubyGems instead
  of the rate-limited GitHub API.

## v0.1.6 — 2026-12-26

### Fixed
- `Supervisor#stop`/`#switch`/`#restart` now wait for the engine child's real exit (TERM, grace, then KILL): a dying engine can hold its GPU memory tens of seconds past TERM, and the next engine's boot-time memory plan (muse 0.3.2) aborted with "GPU memory is full" when switch booted it too early.

## v0.1.5 — 2026-12-26

## v0.1.4 — 2026-12-26

### Added
- Gitea release workflow publishes `citri-server.gem` + `SHA256SUMS` on Gitea and the GitHub mirror; Keep a Changelog notes promoted by CI.
- Release scripts: `scripts/release-notes.mjs` (changelog promotion + commit fallback) and `scripts/publish-release.mjs` (idempotent Gitea + GitHub Release publishing).

### Fixed
- Update check uses numeric version comparison, follows redirects and targets the `citri-server` repo.
