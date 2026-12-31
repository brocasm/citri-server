<!-- generated-by: gsd-doc-writer -->

# Contributing to citri-server

`citri-server` is a Ruby gem (Ruby `>= 3.2`) that wraps a Citri engine (`>= 0.1.4`): a Rack middleware plus a monolithic router and control daemon, serving `/metrics`, `/metrics/stream` and a static SvelteKit dashboard built from `frontend/` and shipped inside the gem. Contributions are expected to keep both test suites green and to preserve the configuration and build rules the CI gate enforces.

## Development setup

See [README.md](README.md) for install, run and build instructions, [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how the middleware, router, control daemon and dashboard fit together, and [docs/CONFIGURATION.md](docs/CONFIGURATION.md) for the `server.conf` file the monolith reads.

Prerequisites:

- Ruby `>= 3.2` (`citri-server.gemspec`).
- Node 22 for the frontend tests and build — `.gitea/workflows/ci.yml` pins `node-version: '22'`; the README's source-build notes ask for Node `>= 20.19`.
- `docker` if you run the Ruby suite the way CI does (`ruby:3.3`), since Ruby is not required on the host.

The static dashboard build is not committed (`lib/citri/dashboard/build/` and `frontend/build/` are gitignored), and Ruby contract tests such as `test/dashboard_build_test.rb` and `test/proxy_test.rb` read it. Build it before running those tests:

```sh
cd frontend
npm ci
npm run build
cd ..
rm -rf lib/citri/dashboard/build && mkdir -p lib/citri/dashboard/build
cp -R frontend/build/. lib/citri/dashboard/build/
```

Then run the suites:

```sh
cd frontend && npm test          # node --test "test/*.test.js"
rake test                        # test/*_test.rb, default Rake task
```

CI runs the Ruby suite in a container with the dependencies installed explicitly:

```sh
docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc \
  "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"
```

## Coding standards

- No linter or formatter is configured in this repository: there is no ESLint, Prettier, Biome, RuboCop or `.editorconfig` file, and CI has no lint step. Match the surrounding file — two-space indentation, `# frozen_string_literal: true` as the first line of Ruby files.
- The gate is the test suite. The `ci` workflow (`.gitea/workflows/ci.yml`) runs `npm ci`, `npm run build` and `npm test` in `frontend/`, copies the build into `lib/citri/dashboard/build/`, runs `rake test` in `ruby:3.3`, fails if `lib/citri/dashboard/build` is tracked by git, and runs the release-script tests:
  ```sh
  node --test scripts/release-notes.test.mjs scripts/publish-release.test.mjs scripts/release-workflow.test.mjs
  ```
- Configuration comes from the conf file, never the process environment. `test/no_env_test.rb` fails on any `ENV[` / `ENV.fetch` read in `lib/**/*.rb` or `examples/*.{ru,sh}` (only `SUDO_USER` / `USER` in `lib/citri/dashboard/server.rb` are allowlisted) and on any `Environment=` line in `lib/citri/dashboard/templates/*.service` other than `Environment=GEM_HOME=`.
- Never commit build output: `lib/citri/dashboard/build/`, `frontend/build/`, `frontend/.svelte-kit/` and `node_modules/` are gitignored.

## Pull requests

- Cut branches from `dev` and open the PR against `dev`. `main` is the delivery branch and is never committed to directly; validated work reaches it by PR from `dev`, and `live` is a deployment marker pointing at a validated `main` commit. Existing feature branches follow `feat/*` and `fix/*`.
- Write conventional-commit subjects, as in the history: `feat(scope): ...`, `fix(scope): ...`, `docs(scope): ...`. `chore(release): vX.Y.Z [skip ci]` is written by the release workflow, not by hand.
- Add an entry under `## Unreleased` in [CHANGELOG.md](CHANGELOG.md) with every PR. The file follows Keep a Changelog; the released `## vX.Y.Z — YYYY-MM-DD` sections are promoted only by the release workflow.
- Include tests for behavior changes — Ruby tests are `test/*_test.rb` using helpers from `test/test_helper.rb` (`FakeEngine`, `FakeClock`), frontend tests are `frontend/test/*.test.js`.
- The `ci / gate (pull_request)` check must pass. It runs on pull requests to both `dev` and `main`, and `scripts/apply-branch-protection.mjs` makes it the required status check on `main`.
- Merging to `main` publishes a release: `.gitea/workflows/release.yml` bumps the patch version, promotes the changelog, tags `vX.Y.Z`, mirrors `main` and the tag to the GitHub repository, and pushes `citri-server.gem` to RubyGems. Every push to `main` creates a release, so merge deliberately.

## Issue reporting

The repository lives on Gitea (the `origin` remote) — file issues, bug reports and feature requests there: <https://gitea.grevire.dev/Grevire/citri-server/issues>. <!-- VERIFY: the /issues web path is derived from the origin remote (https://gitea.grevire.dev/Grevire/citri-server.git), not from a file in the repository --> The GitHub repository (<https://github.com/brocasm/citri-server>) mirrors `main` only; changes land on Gitea.

There are no issue templates in the repository, so include:

- Steps to reproduce and what you expected versus what happened.
- Which surface is affected: engine-side middleware (`Citri::Dashboard::Middleware`), the monolith (`citri-server serve`), the control daemon / `/control/*`, or the dashboard UI at `/monitor`.
- Environment: Ruby version, Node version, the engine and its mode, and the relevant `server.conf` keys (never paste the `CITRI_API_KEY` token).
- Evidence: the `/metrics` JSON snapshot, the SSE stream output, or the relevant engine log lines (the control audit log is the JSONL file written by the daemon, mirrored to stderr).
