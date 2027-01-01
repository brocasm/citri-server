<!-- generated-by: gsd-doc-writer -->

# Architecture

## System overview

`citri-server` is a Ruby gem (Ruby `>= 3.2`) plus a static SvelteKit dashboard that wraps a Citri engine (`citri >= 0.1.4`). One executable, `exe/citri-server`, packages three things: a unified HTTP router that fronts one or more locally supervised engine children, an observe surface (`/metrics`, `/metrics/stream`, `/monitor*`) rendered by a prebuilt static dashboard, and a control plane that starts, stops, switches, restarts and updates engines.

Inputs are OpenAI-compatible HTTP requests (`/v1/models`, `/v1/chat/completions`), operator commands over `/control/*` (or the loopback unix-socket daemon protocol), and per-engine `config_*.ru` files discovered on disk. Outputs are completions relayed from the engine child, JSON metrics snapshots and SSE frames, the static dashboard, and a JSONL audit log.

Architecturally it is a layered Rack monolith: one process serves the public port through WEBrick (`rackup`), engine children run as supervised subprocesses on loopback ports, and every OS boundary (spawn, kill, reap, log, sleep, clock, HTTP) is injected so the state machine is testable without real processes. A second, engine-side mode exists for single-engine setups: `Citri::Dashboard::Middleware` (or its `Publisher` subclass) can be mounted directly in front of an engine app, as in `examples/config.ru`.

## Component diagram

The monolith (`citri-server serve`) wires the following components:

```mermaid
graph TD
    CLI["exe/citri-server<br/>(Server.cli: serve|install|remove)"] --> RS["Router::Server<br/>lib/citri/router.rb"]
    CLI --> DM["Control Daemon + Bridge<br/>dashboard/server.rb"]
    DM -->|unix socket, 0600| BR["Server::Bridge"]
    BR --> RS

    RS --> SES["Router::Session<br/>bearer / cookie auth"]
    RS --> SUP["Router::Supervisor<br/>child state machine"]
    RS --> FWD["Router::Forwarder<br/>Net::HTTP relay"]
    RS --> LG["Router::LoopGuard<br/>ingress + egress"]
    RS --> PRX["Dashboard::Proxy<br/>/monitor static + relay"]

    SUP -->|spawn rackup -s webrick| ENG["Engine child<br/>config_*.ru + Middleware/Recorder"]
    FWD -->|127.0.0.1:reserved port| ENG
    ENG --> REC["Dashboard::Recorder<br/>snapshot / SSE"]
    RS -->|/monitor* static files| UI["Prebuilt SvelteKit build<br/>lib/citri/dashboard/build"]
    PRX --> UI
```

Engine-side mode (single engine, no monolith) is the same `Recorder` behind `Middleware` or `Publisher`:

```mermaid
graph LR
    A["Rack app (Citri::Server.app)"] --> B["Dashboard::Middleware / Publisher"]
    B -->|/metrics, /metrics/stream, /monitor*| C["Dashboard::Recorder + StaticBuild"]
    B -->|everything else| A
```

## Data flow

### 1. Completion request

A client `POST /v1/chat/completions` on the public port reaches `Citri::Router::Server#call` (`lib/citri/router.rb`):

1. `RackSupport::HostGuard#local_authority?` accepts loopback `Host` headers plus any authority configured in `CITRI_ALLOWED_HOST`; anything else gets `400` before routing.
2. `Router::Session#call` allows the route on a `Bearer` token (`CITRI_API_KEY`) or a valid `citri_session` cookie; `/v1/*` additionally admits loopback peers. Denials are `401` JSON or a `302` to `/dashboard/login` for HTML clients.
3. `Server#completions` reads the body once, extracts `model`, and applies the `busy_strict` rule: a ready engine serving a different model returns `409 {"code":"busy"}`. With nothing mounted it returns `503 model_not_loaded`.
4. `backend_for(model)` maps the model to a catalog backend; if that engine is `ready` it is used, else with `auto_switch` the router calls `Supervisor#switch` (stops other running engines, starts the target); otherwise the currently mounted engine serves the request with a warning.
5. `routed_forward` runs the loop guard (`LoopGuard::Ingress` appends a system message when the same prompt repeats and returns the guarded verdict), counts and brackets the request on the supervisor (`count_request`, `begin_request` / `end_request`), then `Forwarder#forward` POSTs to the engine's reserved loopback port.
6. The response passes `guard_egress` (`LoopGuard::Egress` reassembles fragmented SSE/JSON frames across chunks — a trailing fragment is flushed at stream end — and stops repetitive tool calls or text windows). Non-JSON-looking residuals (including a write split inside a `data: ` prefix) are still processed eagerly as plain text; only JSON-looking residuals are buffered. The badge is attributed from the guarded response's own request `id` (recorded in a bounded guarded-id ring), never from the next live snapshot id. `end_request(cut:)` records a lost-request event if the engine died mid-flight.

### 2. Metrics snapshot

`GET /metrics` calls `relay_metrics`, which asks the supervisor for the serving backend (last routed `ready` engine, else the mounted one). Nothing ready yields a degraded `200` payload with nulls (`degraded_metrics`). Otherwise the request is relayed to the engine port and the JSON is projected through `apply_overlay`, adding `instance`, `serving_backend`, `metrics_backend`, `metrics_backend_mismatch`, `engine_state`, `phase_since` and `lost`; its `project_loop_guard` step sets `loop_guarded: true` on `live` and on any `requests` row whose id matches a recorded guarded response id. The bounded guarded-id ring holds 50 entries (oldest evicted on overflow); `/control/status` exposes `loop_guard.attribution` with `{limit, tracked, overflow}` so the cap and evictions are observable. The guard is not a hard stop: buffered `/v1/chat/completions` responses are annotated/detected only and returned unchanged, and a streaming stop emits a synthetic `finish_reason: stop` frame plus `data: [DONE]` and closes the relay connection — there is no upstream cancellation API, so the engine keeps generating.

### 3. SSE stream

`GET /metrics/stream` streams from the engine through `Forwarder` with `Kernel.proc` bodies; `StreamOverlaySink` buffers partial chunks and rewrites each `data:` frame with the same overlay. On the engine side, `Recorder#snapshot` builds the payload under one mutex plus a `ConditionVariable`; `Dashboard::Middleware#stream` coalesces to at most one frame per `min_interval` (0.1 s), sends keepalives every 15 s, and caps subscribers at 8 (`503 too many subscribers`).

### 4. Control action

A dashboard action hits `Router::Server#server_route` (`POST /control/action` requires a JSON content type and a body of at most 1024 bytes). The injected `server_handler` — `Server::Bridge` in production — writes one JSON line to the daemon unix socket with the token read from `CITRI_SERVER_TOKEN_FILE`. `Server::Daemon` validates the token in constant time, allowlists the action (`status start stop restart switch update`), enforces `confirm: true` for `stop restart switch update`, and takes the busy mutex. It then delegates to `SupervisorRunner`, a thin adapter over `Router::Supervisor`, mapping supervisor states to the daemon vocabulary (`active`, `activating`, `inactive`, `failed`). Replies are mapped to HTTP: `invalid_*` → 400, `busy` → 409, `timeout` → 504, others → 502.

`/control/settings` (`GET`/`PUT`) exposes hot-mutable flags (`busy_strict`, `auto_switch`, `default_engine`, loop-guard settings). A `PUT` validates every field, persists the submitted changes in **one batch** through the injected writer (`Config.set_keys`), and only then mutates runtime state, so a failed write leaves both the conf file and the process unchanged.

### 5. Supervision

`Router::Supervisor#start` reserves an ephemeral loopback port (`Router::Ports.reserve`), optionally waits for the VRAM gate (`CITRI_VRAM_WAIT`, `CITRI_VRAM_MAX_USED_MB` against AMD sysfs), spawns `rackup -s webrick -o 127.0.0.1 -p <port> <config>.ru`, and polls TCP readiness until the deadline. A reaper thread per child detects death, records losses and restarts with backoff 2/5/10 s up to 3 attempts, refusing abort-class log tails (`model not found`, `draft not found`). `stop`/`switch`/`restart` send TERM, wait for the real exit, and escalate to KILL after a grace period.

## Key abstractions

| Abstraction | Location | Role |
| --- | --- | --- |
| `Citri::Router::Server` | `lib/citri/router.rb` | Unified Rack dispatcher: HostGuard → Session → `/monitor*` → `/dashboard` redirect → `/metrics*` relay → `/v1/models` → `/v1/chat/completions` → `/control/*` → 404. Also owns the loop-guard sinks and the status/value overlays. |
| `Citri::Router::Supervisor` | `lib/citri/router/supervisor.rb` | Sole owner of engine children: spawn, readiness probe, reaper thread, restart policy, VRAM gate, per-backend status table (`state`, `phase_since`, `journal`, `lost`). |
| `Citri::Router::Catalog` | `lib/citri/router/catalog.rb` | No-eval discovery of `config_*.ru` in the config dir: parses single-line `MODELS = [...]` and `engine = Citri::Launcher.load_engine(...)`; duplicate models across files are fatal. |
| `Citri::Router::Session` | `lib/citri/router/session.rb` | Stateless auth hook: `Bearer` token or HMAC-SHA256 cookie (`citri_session`, 24 h), `/dashboard/login` and `/dashboard/logout`, loopback exemption for `/v1/*`. Empty `CITRI_API_KEY` passes every route with a warning. |
| `Citri::Router::Forwarder` | `lib/citri/router/forwarder.rb` | Hardened Net::HTTP relay to an engine port: 5 s open, 60 s streaming / 600 s buffered read timeouts, hop-by-hop headers stripped, upstream `>= 500` collapsed to `503 {"error":"engine unavailable"}`. |
| `Citri::Router::LoopGuard` | `lib/citri/router/loop_guard.rb` | Pure, clock-free detectors: `Ingress` fingerprints message text and compares Jaccard similarity against a bounded window; `Egress` reassembles fragmented SSE/JSON frames through a carry buffer, extracts the first response `id` (`request_id`), stops repeated tool calls or text blocks, and flushes held fragments at stream end; `Stopped` aborts a relay. |
| `Citri::Dashboard::Recorder` | `lib/citri/dashboard/recorder.rb` | Observe bridge: registers one `engine.observe` block, keeps bounded history (500), totals, live state, stats percentiles, RAM attribution and RubyGems update status behind one mutex + ConditionVariable. |
| `Citri::Dashboard::Middleware` / `Publisher` | `lib/citri/dashboard/middleware.rb`, `publisher.rb` | Engine-side Rack surface for `/metrics`, `/metrics/stream`, `/monitor*`; `Publisher` restricts the metrics routes to loopback peers. |
| `Citri::Dashboard::Proxy` | `lib/citri/dashboard/proxy.rb` | Dashboard-side Rack app: serves `/monitor*` from the static build, forwards `/metrics*` to the publisher URL, and translates `/control/*` to daemon socket exchanges. |
| `Citri::Dashboard::Config` | `lib/citri/dashboard/config.rb` | Strict conf reader/writer (regex over known keys, no eval), plus atomic per-key `set_key` and batch `set_keys` (all keys staged in memory, single tmp write + rename; a failure raises `Config::Error` and leaves the conf byte-identical). |

Shared Rack helpers live in `lib/citri/dashboard/rack_support.rb` (`HostGuard` for loopback/allow-list authority checks; `StaticBuild` for the `/monitor` build — it rejects dot segments and dotfiles, resolves extensionless paths to `<path>.html` when that file exists, rescues `ArgumentError` from decoded null bytes or invalid UTF-8 before the containment check, and enforces symlink containment against the realpath of the build root), and chained INT/TERM handling lives in `lib/citri/dashboard/shutdown.rb`.

## Directory structure rationale

```
lib/citri/
  dashboard/          engine-side observation, dashboard serving, control plane and installer
    build/            prebuilt SvelteKit output (generated, gitignored — copied from frontend/build)
    templates/        systemd and openrc controller unit templates rendered by `install`
  router/             unified router: catalog, ports, supervisor, forwarder, session, loop guard
exe/                  the single CLI entry point (`citri-server serve|install|remove`)
frontend/             SvelteKit 5 static frontend (adapter-static, base path /monitor)
  src/routes/         pages: dashboard (`+page.svelte`), `/login`, `/settings`
  src/lib/            views (LiveView, RequestsView, StatsView, ControlsView, InfoView),
                      views' pure helpers (derive.js), SSE client (live.js), controls/settings
  test/               node --test suites for the frontend modules
examples/             runnable `config_*.ru` templates per engine backend plus launcher scripts
test/                 Minitest suites for every Ruby module (config, router, supervisor, recorder, ...)
scripts/              release and repository automation (.mjs) with their own node --test suites
docs/                 generated documentation
```

The split follows the two deployment realities: `lib/citri/router/**` is the monolith's routing and process supervision, while `lib/citri/dashboard/**` is the observation/uniform serving layer that also works standalone as a Rack middleware. The frontend lives outside the gem as a separate source tree because it is a static build: `frontend/build` is copied into `lib/citri/dashboard/build`, which is gitignored and rebuilt by CI (a tracked build fails CI, and `citri-server.gemspec` aborts the build when `build/index.html` is missing). Config lives in a directory outside the checkout (`~/.config/citri-server` by default, or `CITRI_CONFIG_DIR`) so `git pull` cannot clobber production settings, and `examples/` stays the template source.

## Configuration and deployment surface

The install conf (`~/.config/citri-server/server.conf`, written by `citri-server install`) has seven required keys — `CITRI_USER`, `CITRI_DIR`, `CITRI_ALLOWED_HOST`, `CITRI_PUBLISHER_URL`, `CITRI_SERVER_SOCKET`, `CITRI_SERVER_TOKEN_FILE`, `CITRI_SERVER_AUDIT_LOG` — plus optional keys (`CITRI_AUTOUP_BACKENDS`, `CITRI_API_KEY`, `CITRI_BUSY_STRICT`, `CITRI_AUTO_SWITCH`, `CITRI_PORT`, `CITRI_CONFIG_DIR`, `CITRI_VRAM_MAX_USED_MB`, `CITRI_VRAM_WAIT`, `CITRI_LOOP_GUARD_ENABLED`, `CITRI_LOOP_GUARD_THRESHOLD`, `CITRI_LOOP_GUARD_SIMILARITY`). Nothing is read from the environment by `lib/`; the port resolves as CLI `--port`/`--set` > `CITRI_PORT` > `8080`, and the bind address follows `CITRI_ALLOWED_HOST` (non-loopback entries bind `0.0.0.0`). See `README.md` for the full key reference.

`citri-server install` renders a single controller unit (`[systemd]` `citri-server.service` or `[openrc]` `/etc/init.d/citri-server`) from `lib/citri/dashboard/templates/`, creates the daemon token (0600, never overwritten), generates `CITRI_API_KEY` when absent, and writes the conf. Production runs the monolith under that unit on a dedicated GPU host.

The CI workflow builds and tests the frontend with Node 22, copies the build into the gem tree, runs the Ruby suite in a `ruby:3.3` container after installing `minitest:5.25.5 rake rack rackup webrick` with `rake test`, fails if `lib/citri/dashboard/build` is tracked, and runs the release-script tests under `node:22 --test`. Reproduce these steps locally with the commands documented in `CONTRIBUTING.md`.
