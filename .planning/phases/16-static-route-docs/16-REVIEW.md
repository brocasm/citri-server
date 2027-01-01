# Phase 16 — Code Review (execute:post gate)

- **Scope reviewed**: `git diff 2c09046..b2d8989` (production: `rack_support.rb` +12/-, `static_build_test.rb` new, `middleware_test.rb` +12; docs: CONTRIBUTING, ARCHITECTURE, CONFIGURATION, DEVELOPMENT, TESTING). Planning artifacts used as context only.
- **Reviewer**: GSD code-review sub-agent, review-only, 2027-01-01.
- **Verification basis**: PM independent run already green on Docker ruby:3.3 (static_build 4/57, middleware 26/309, router 94/542, config 30/225, server 127/549); RED was independently confirmed by the plan checker. This review re-derives correctness from source and re-ran static checks (counts, doctrine grep) but does not repeat the Docker runs.

## Verdict: APPROVE WITH NOTES

No blockers. One watch item must be resolved before merge (W1, pre-existing worktree artifact, not part of the diff).

## Security correctness (R-68)

**Preserved.** For every decodable path the defense order is unchanged: decode → `split('/')` → dot-segment/dotfile guard (`rack_support.rb:96`) → extensionless probe → `contained_in_build_root?` (`:104`) → serve. The restructure only *moved* `unescape_path` / `split` / dot-guard / extname+`File.file?` probe inside the existing `rescue ArgumentError`; nothing was removed or reordered for decodable inputs.

The only inputs that now take the rescue exit are undecodable ones (invalid UTF-8 from lone percent-octets like `%FF`/`%C3`, and null bytes). For that class: they 404 at `:102` **before** the dot-segment guard and before containment, so no input class can reach `contained_in_build_root?` without having passed the dot-segment guard. The dot-guard being "inside" the rescue therefore weakens nothing — a segment-checked path and an un-decodable path are disjoint sets, and only the former ever reaches containment.

404-on-ArgumentError leak check: `not_found` is a fixed `text/plain` `File not found\n` body — no stack trace, no exception message, no filesystem oracle (missing path and undecodable path are indistinguishable). No leak.

## Behavior parity

- `/monitor/%00` → 404 pre- and post-change; post-change via rescue at `:102` with **zero** containment calls (locked by `static_build_test` assertion `containment_calls == 0`; pre-change it was also 0 because `File.extname` raises on null bytes inside the begin). Parity held.
- `/monitor/%FF`, `/monitor/%C3`, `/monitor/sub%FF`, `/monitor/foo%FF.html` → 404 (previously raised `ArgumentError: invalid byte sequence in UTF-8` out of `monitor` — the audit-F8 gap, fixed).
- `/monitor/settings`, `/monitor/sub/page`, explicit `.html`, `plain`, missing → characterization-locked at 200/404 with correct content-type, charset, cache-control, nosniff. Parity held.
- Containment runs after the rescue block for decodable paths — confirmed at `:104`.
- Traversal / dot-segment / dotfile / symlink-escape (`escape/`, `outside.html`) all still 404 with the outside marker refuted — locked in `test_traversal_and_symlink_containment_preserved`.

## Test quality

- Genuine RED: `test_invalid_utf8_percent_encoded_paths_return_404_not_raise` and the `%FF` entries of `test_null_byte_and_invalid_utf8_rejected_before_containment_check` error pre-change at `rack_support.rb:92 in 'split'` (checker-verified; SUMMARY pins that `unescape_path` itself does *not* raise on `/%FF` — the comment in the test is accurate).
- Honesty: the two characterization locks (`extensionless_path_resolves_to_html…`, `traversal_and_symlink_containment_preserved`) are explicitly labeled as passing pre-change. No undeclared pass-on-old-code test found. The middleware-level regression test (`/monitor/%FF` etc. through `Middleware#call`, with leak refutation) is RED pre-change (`1 runs, 0 assertions, 1 errors`) — honest.
- The `Harness` with a counting `contained_in_build_root?` override is justified: it makes rescue-ordering (404 before containment) directly observable rather than incidental.

## Docs accuracy (R-69)

- `CONFIGURATION.md` batch contract vs `config.rb:144-176`: validates all keys against `KEYS + OPTIONAL` before touching the file, missing-conf refusal, one `readlines(r:UTF-8)` read, single tmp write + single rename, `ensure` removes tmp, `Config::Error` on `SystemCallError`/`IOError`, "empty batch is a no-op after validation" — all match.
- `ARCHITECTURE.md` settings sentence vs `server.rb` persist lambda + `router.rb:184-263`: validate-every-field → batch persist → mutate runtime; failed write leaves conf byte-identical *and* runtime unchanged — matches persist-before-mutate exactly. 400 `invalid_settings`, 500 `conf_write_failed`, 415, 1024-byte cap all present in source (`router.rb:122,180,194-236,246`).
- `ARCHITECTURE.md` `StaticBuild` sentence matches the new `monitor` + `contained_in_build_root?` semantics verbatim.
- Test counts: `ls test/*_test.rb | wc -l` → **23**; `ls frontend/test/*.test.js | wc -l` → **26**. TESTING.md `23 files` / `26 files` (3 spots) correct; stale 21/17 gone.
- Suite terminology: TESTING.md documents three suites (Ruby / frontend / release scripts); CONTRIBUTING "all test suites" and DEVELOPMENT "the Ruby and frontend test suites" (directly above the two shown commands) are both accurate in context.
- Doctrine grep re-run by reviewer over all six docs (`gitea|grevire|netbird|RFC1918|cachyos|private repo/infra/host`) → clean, exit 1.

## Deviations

1. **TESTING.md count 23 vs plan's literal 22 — accepted.** Verified: 23 actual files at HEAD, the delta being `test/static_build_test.rb` created by 16-01 itself. The plan contract predates 16-01; intent (count matches HEAD) honored. Documented in SUMMARY.
2. **No CHANGELOG.md entry** (deviation 2 in SUMMARY): flagged for the dev→main gate; main doctrine requires an entry under `## Unreleased` — must be added (or PO waives) before the dev→main PR.
3. `GETTING-STARTED.md` verified read-only, no drift — no edit needed. Correct.

## Findings

- **W1 (WARNING, pre-merge gate)** — `git status`: uncommitted `M Gemfile.lock` (citri-server 0.1.6 → 0.1.15), a bundle-install artifact, same watch item as Phase 14's W1. Not part of the reviewed diff, but **revert before merge/PR**: `git checkout -- Gemfile.lock`. `rack_support.rb:—`
- **I1 (INFO)** — `test/static_build_test.rb` lacks a trailing newline at EOF. Cosmetic; fix in passing if the file is ever touched again.
- **I2 (INFO, ponytail)** — `contained_in_build_root?` still rescues `ArgumentError` for null bytes (`rack_support.rb:131`), now unreachable from `monitor` (null bytes 404 earlier). Harmless defense-in-depth against future callers; deletable per ponytail but not worth a dedicated change. No action required.
- **I3 (INFO)** — Full `rake test` without a real frontend build shows the known build-dependent failures (DashboardBuild/Proxy/build-root check), pre-existing and documented as an environment caveat in SUMMARY. The five targeted gates are green (PM-verified). Not a phase regression.

## Gate

Ready for PO merge `feat/phase16-static-route` → `dev` via PR **after W1 is resolved** and with the CHANGELOG `## Unreleased` entry added at dev→main time (or explicitly waived).
