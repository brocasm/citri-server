<!-- generated-by: gsd-doc-writer -->

# Getting Started

`citri-server` is a Ruby gem (`citri-server`, Ruby `>= 3.2`) plus a static
SvelteKit dashboard in `frontend/`. The gem ships an executable,
`exe/citri-server`, that runs as a Rack monolith in front of a Citri engine
(`citri >= 0.1.4`). This guide covers the prerequisites, a working checkout,
and the first commands to run from a clean clone.

## Prerequisites

| Requirement | Version | Needed for |
|-------------|---------|------------|
| Ruby | `>= 3.2` | The gem (`citri-server.gemspec` declares `required_ruby_version = '>= 3.2'`). The documented workflow uses the `ruby:3.3` Docker image instead of a host Ruby install. |
| Ruby gems | `rack ~> 3.0`, `rackup`, `webrick` | Runtime dependencies (`citri-server.gemspec`). Development also uses `minitest 5.25.5` and `rake`. The test commands install these inside the container. |
| Node.js | `22.x` | Building and testing the dashboard (`frontend/`). CI pins Node 22 (`.gitea/workflows/ci.yml`); `@sveltejs/kit@3.6.0` declares `>=22.17` and `vite@8.4.5` declares `^20.19.0 || >=22.12.0`. |
| Docker | any recent version | The documented Ruby test path runs the suite in `ruby:3.3`; CI also runs Node work in `node:22`. Optional if you have the matching Ruby/Node versions on the host. |
| Git | any | Cloning the repository. |

Running the server itself against a real model additionally needs a Citri
engine (`citri >= 0.1.4`) and an engine gem (for example
`citri-qwen4-rx7900xtx` or `citri-museglimmer15-rx7900xtx`). Those live outside
this repository and are only required for the full monolith, not for building,
testing, or previewing the dashboard.

There is no `.env`, `.env.example`, or `.env.sample` in the repository.
Application configuration is a single file on disk,
`~/.config/citri-server/server.conf`, written by `citri-server install` — see
`docs/CONFIGURATION.md` for every key.

## Installation steps

1. Clone the repository and enter it (the primary remote is Gitea; GitHub is a
   mirror of `main`):

   ```sh
   git clone https://gitea.grevire.dev/Grevire/citri-server.git
   cd citri-server
   ```

2. Build the SvelteKit dashboard into the gem tree. The static build is
   gitignored (`lib/citri/dashboard/build/`), so a fresh clone does not contain
   it, and `gem build citri-server.gemspec` aborts while
   `lib/citri/dashboard/build/index.html` is missing:

   ```sh
   cd frontend
   NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm ci
   NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm run build
   rm -rf ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build
   cp -R build/. ../lib/citri/dashboard/build/
   cd ..
   ```

   `NPM_CONFIG_CACHE` points npm at a writable cache, which is required where
   the default npm cache (for example `/root/.npm`) is read-only.

3. Dependencies for the Ruby side do not need a host install: the documented
   test command below installs `minitest`, `rake`, `rack`, `rackup`, and
   `webrick` inside a `ruby:3.3` container.

To use the published gem instead of a checkout, install it from RubyGems
(`gem install citri-server`) or from the GitHub release asset
(`gem install https://github.com/brocasm/citri-server/releases/latest/download/citri-server.gem`).
The gem ships the dashboard build, so no Node step is needed for that path.

## First run

The monolith does not start from a clean checkout on its own:
`citri-server serve` reads `~/.config/citri-server/server.conf`, which is
written by `citri-server install` (root), and it spawns engine gems that are not
part of this repository. The blocked server path is documented under
[Common setup issues](#common-setup-issues); the working first run from a fresh
clone is the test suite, after the dashboard build above:

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

The frontend has its own test suite (Node's built-in test runner):

```sh
cd frontend
npm test
```

To see the dashboard in a browser without an engine or an install conf, run the
test-only visual harness. It serves the real middleware with a synthetic engine
on port `18080` and rewrites `Host` to loopback for its own requests only:

```sh
docker run --rm -p 127.0.0.1:18080:18080 -v "$PWD":/repo -w /repo \
  ruby:3.3 sh -c "gem install --no-document rack rackup webrick >/dev/null && \
                  ruby -Ilib test/support/visual_harness.rb"
```

Open `http://127.0.0.1:18080/monitor`. The harness exposes control routes
`GET /__harness/reset`, `GET /__harness/state?name=idle|populate|prefill|thinking|writing|tool_call|error`,
and `GET /__harness/mode?stream=live|delayed|closed&metrics=ok|fail`.

## Common setup issues

- **`citri-server serve` exits with "missing ... - run: citri-server install --allowed-host <hosts>"** — the install conf does not exist. The monolith requires the conf file written by the installer:

  ```sh
  sudo citri-server install --allowed-host <hosts>
  ```

  `install` refuses to run as a non-root user for the real `/` prefix (`install must run as root (use --root for a test prefix)`), and `--allowed-host` is required. See `docs/CONFIGURATION.md` for the generated keys.
- **`/monitor` returns 404, or `gem build` aborts** — `lib/citri/dashboard/build/` is gitignored. Run the frontend build in [Installation steps](#installation-steps); `citri-server.gemspec` raises `gem build aborted: lib/citri/dashboard/build/index.html is missing` until it exists.
- **`npm ci` / `npm run build` fails on Node version** — the dashboard dependencies require Node 22 (`@sveltejs/kit@3.6.0` declares `>=22.17`); CI uses Node 22. On a host with a newer/intermediate Node (for example `20.19.x`), upgrade to Node 22, or run the build inside `node:22`.
- **npm cache write errors** — on images where `/root/.npm` is read-only, set `NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache` for `npm ci` and `npm run build`.
- **Ruby tests fail on an unknown constant or missing build file** — the Ruby contract tests (`test/dashboard_build_test.rb`, `test/proxy_test.rb`) read `lib/citri/dashboard/build/`; build the dashboard first, then rerun the suite in the `ruby:3.3` container.
- **`serve` fails on the listen port** — `CITRI_PORT` (or `--port`) must be an integer `1-65535`; anything else fails startup with `invalid CITRI_PORT ...: must be an integer 1-65535 (0 = ephemeral)`. Precedence is `--port`/`--set CITRI_PORT=` over the conf over the `8080` default.
- **Launcher refuses to start** — `examples/run_citri.sh` and `examples/run_dashboard.sh` read `$HOME/.config/citri-server/server.conf`; `run_citri.sh` fails if `CITRI_DIR` in the conf does not equal the checkout path (`server.conf CITRI_DIR=... but this checkout is ... - re-run citri-server install`).
- **Engine is down** — `/metrics` answers `503 {"error":"engine unavailable"}` while `/monitor` keeps serving; this is expected engine downtime, not a dashboard failure.
- **Requests get `400` on dashboard routes** — without `allowed_host:` only loopback `Host` authorities (`localhost`, `127.0.0.1`, `::1`) are served; non-loopback hosts need to be listed in `CITRI_ALLOWED_HOST` (or the middleware's `allowed_host:` option for a hand-written `config.ru`).

## Next steps

- `README.md` — route summary, middleware options, the `server.conf` keys, and the release workflow.
- `docs/ARCHITECTURE.md` — component layout of the monolith, middleware, router, and dashboard.
- `docs/CONFIGURATION.md` — every `server.conf` key, its default, and how the file is parsed.
