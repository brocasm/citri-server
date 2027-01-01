# Phase 16 — Static route hardening + docs reconciliation : SUMMARY

- **Phase**: 16-static-route-docs
- **Branch**: `feat/phase16-static-route` (worktree `.worktrees/phase16-static-route`)
- **Base**: `2c09046` (dev) — plan HEAD `a3b82df`
- **Executed**: 2027-01-01, serial, Ruby via Docker `ruby:3.3` only (`minitest:5.25.5 rake rack rackup webrick`)
- **Requirements**: R-68 (static route hardening), R-69 (docs reconciliation)

## Commits (atomic, explicit pathspecs)

| Task | Commit | Message |
|------|--------|---------|
| 16-01 | `318e855` | `fix(static): reject undecodable monitor paths before containment` |
| 16-02 | `38574b1` | `docs: reconcile settings batch and static route contracts` |
| 16-03 | `32122e4` | `docs: reconcile test counts and suite references` |

## 16-01 — R-68: `monitor` rescues `ArgumentError` before containment

### Audit correction (F8)

The extensionless `.html` fallback and the null-byte `ArgumentError` rescue
already exist at HEAD via `7d664de` (`feat(12-08)`); they are **not** only in the
unmerged PR #30. The one real remaining gap: `decoded.split('/')` at
`rack_support.rb:92` ran **outside** the `begin … rescue ArgumentError`
(`:96-103`), so percent-encoded invalid UTF-8 (`/monitor/%FF`, `/monitor/%C3`)
raised `ArgumentError: invalid byte sequence in UTF-8` out of `monitor`
(`Middleware#call` has no rescue around it, `middleware.rb:35-55`). The six
docs add/add conflicts no longer reproduce either:
`git merge-tree --write-tree origin/main 2803262` exits 0. PR #30 untouched.

### RED evidence (observed, before the production change)

Docker `ruby:3.3`, gems installed in-container (no bundler, gemspec not
evaluated):

`ruby -Ilib -Itest test/static_build_test.rb` →
`4 runs, 43 assertions, 0 failures, 2 errors, 0 skips` — the 2 new tests fail
with the expected reason:

```
1) Error: StaticBuildTest#test_null_byte_and_invalid_utf8_rejected_before_containment_check:
ArgumentError: invalid byte sequence in UTF-8
    lib/citri/dashboard/rack_support.rb:92:in `split'
2) Error: StaticBuildTest#test_invalid_utf8_percent_encoded_paths_return_404_not_raise:
ArgumentError: invalid byte sequence in UTF-8
    lib/citri/dashboard/rack_support.rb:92:in `split'
```

`ruby -Ilib -Itest test/middleware_test.rb -n '/invalid_utf8/'` (with placeholder
`lib/citri/dashboard/build/index.html`) → `1 runs, 0 assertions, 0 failures,
1 errors, 0 skips` — same `ArgumentError` via `middleware.rb:53`.

Empirical probe (Docker, rack 3.2.9): `Rack::Utils.unescape_path('/%FF')` does
**not** raise (returns `"/\xFF"`, `valid_encoding=false`); it is `split` that
raises. Null bytes (`/%00`, `/sub%00.txt`, `/x%00y`) → 404 with
`containment_calls=0` pre-change (characterization). `File.extname` on null-byte
strings raises `path name contains null byte` — inside the guarded block after
the fix.

Characterization locks pass pre-change (reported honestly, not RED):
extensionless resolution, explicit `.html`, missing path, directory-like path,
traversal/dotfile/symlink containment.

### GREEN evidence (after the fix)

- `test/static_build_test.rb` → **4 runs, 57 assertions, 0 failures, 0 errors**
- `test/middleware_test.rb` (placeholder build) → **26 runs, 309 assertions, 0
  failures, 0 errors** (baseline 25 + 1 new invalid-UTF-8 test)
- Regressions: `router_test` **94 runs / 542 assertions** 0F 0E; `config_test`
  **30 runs / 225 assertions** 0F 0E; `server_test` **127 runs / 549
  assertions** 0F 0E
- Placeholder `lib/citri/dashboard/build/` removed after each run; `git status`
  clean of build artifacts.

The fix is the locked smallest change: `monitor` wraps decode → split →
dot-segment guard → extensionless probe in one `begin … rescue ArgumentError`
returning `not_found`; `contained_in_build_root?` stays after it, unchanged.
`rack_support.rb` diff is only the `monitor` restructure (12 lines).

## 16-02 — R-69: ARCHITECTURE + CONFIGURATION reconciliation (docs, non-TDD)

Edits applied per the locked wording contracts, verified against source
(`config.rb` set_key/set_keys, `server.rb:1041-1053` batch persist lambda,
`router.rb:239-259` persist-before-mutate):

- `docs/ARCHITECTURE.md` :71 `/control/settings` sentence → batch
  `Config.set_keys`, persist-before-mutate, failed write leaves conf + process
  unchanged; :90 `Config` row → per-key `set_key` **and** batch `set_keys`
  (single tmp write + rename, `Config::Error`, conf byte-identical); :92
  `StaticBuild` → dot-segment/dotfile rejection, extensionless `<path>.html`,
  `ArgumentError` (null bytes / invalid UTF-8) before containment, symlink
  containment vs build-root realpath.
- `docs/CONFIGURATION.md` :84-96 parser rules → `set_key` single-key + `set_keys`
  batch contract (validate all keys against `KEYS + OPTIONAL`, one UTF-8 read,
  single tmp write + rename, `Config::Error` byte-identical, empty batch no-op);
  :145-148 loop-guard note → batch via `Config.set_keys`; :249 runtime-settings
  intro → validate → batch persist → mutate; :254-256 persistence failure →
  `500 conf_write_failed`, conf byte-identical + runtime unchanged.

Verification (no Ruby test claims): `grep -n "Config.set_keys"` present in both
docs (ARCHITECTURE :71; CONFIGURATION :87, :147, :249); `Config.set_key` remains
only at CONFIGURATION.md:84 (intentional single-key mention); doctrine grep
**exit 1** (no output); diff limited to the 2 authorized docs (6 + 18 lines).

## 16-03 — R-69: test counts + suite terminology; doctrine sweep (docs, non-TDD)

- `docs/TESTING.md` :21 Ruby test files, :57 and :119 frontend test files —
  stale `21`/`17` gone.
- `CONTRIBUTING.md` :5 "both test suites" → "all test suites" (TESTING documents
  Ruby, frontend, release-script suites).
- `docs/DEVELOPMENT.md` :69 "both test suites" → "the Ruby and frontend test
  suites" (the two commands below).
- `docs/GETTING-STARTED.md` **verified read-only, no edit**: error strings match
  source (`server.rb:907` `invalid CITRI_PORT ...: must be an integer 1-65535
  (0 = ephemeral)` at :115; `citri-server.gemspec:9` `gem build aborted:
  lib/citri/dashboard/build/index.html is missing` at :44/:111); public links
  only (`https://github.com/brocasm/citri-server` ×2); `git status` untouched.

Verification: `ls test/*_test.rb | wc -l` → **23**; `ls frontend/test/*.test.js
| wc -l` → **26**; stale `21 files|17 files|22 files` grep → no output;
`23 files`/`26 files` present at TESTING.md :21/:57/:119; `both test suites`
grep → no output; doctrine grep **exit 1**; public links present; diff limited
to the 3 authorized docs (2 + 2 + 6 lines).

**Deviation (documented):** the plan's wording contract said Ruby count 22, but
that count predates 16-01's new `test/static_build_test.rb`. The actual count at
this phase's HEAD is **23**, so TESTING.md was written as 23 — the contract's
intent (counts match actual HEAD) is honored over the literal stale number.

## Doctrine sweep (all six docs, final state)

```
grep -rniE "gitea|grevire|netbird|172\.(1[6-9]|2[0-9]|3[01])\.|192\.168\.|10\.[0-9]+\.[0-9]+\.[0-9]+|cachyos|private (repo|repository|infra|host)" \
  CONTRIBUTING.md docs/ARCHITECTURE.md docs/CONFIGURATION.md docs/DEVELOPMENT.md docs/GETTING-STARTED.md docs/TESTING.md
```
→ **no output, exit 1** (clean across all six docs, before and after 16-03).

## Full Ruby suite (final gate) — honest caveat

`rake test` (Docker `ruby:3.3`, no frontend build): **585 runs, 3414
assertions, 7 failures, 4 errors**. Every failure/error belongs to the three
build-dependent suites and is **pre-existing, not a phase gate**:

- `DashboardBuildTest` ×8 (missing `lib/citri/dashboard/build/index.html`)
- `ProxyTest` ×2 (same missing build)
- `MiddlewareTest` ×1 (`test_default_build_root_is_lib_citri_dashboard_build`,
  404 instead of 200 without the build tree)

The targeted gates are fully green: `static_build_test` (build-tree-free) and
`middleware_test` (placeholder build) both 0F/0E, plus router/config/server
regressions green. A real frontend build was not produced in the container
(placeholder is insufficient for the full suite); this is the documented
environment caveat, not a regression introduced by this phase.

## Final scope check

`git diff --stat 2c09046..HEAD` lists exactly the authorized files:

```
 .planning/phases/16-static-route-docs/16-PLAN.md | 715 +
 CONTRIBUTING.md                                  |   2 +-
 docs/ARCHITECTURE.md                             |   6 +-
 docs/CONFIGURATION.md                            |  18 +-
 docs/DEVELOPMENT.md                              |   2 +-
 docs/TESTING.md                                  |   6 +-
 lib/citri/dashboard/rack_support.rb              |  12 +-
 test/middleware_test.rb                          |  12 +
 test/static_build_test.rb                        | 133 +
```

- `git diff 2c09046 -- frontend/ README.md CHANGELOG.md` → **empty**
- `git merge-tree --write-tree origin/main 2803262` → **exit 0** (PR #30 untouched)
- `git status` clean after placeholder removal

## Deviations summary

1. TESTING.md Ruby count written as **23** (actual HEAD after 16-01), not the
   plan's literal 22 (which predated the new test file) — intent honored.
2. No CHANGELOG.md entry for this phase (outside CONTEXT expected-files list) —
   **flagged for PO/PM** at dev→main time.
3. Null-byte assertions in the new tests were already passing pre-change
   (characterization); the genuine RED is the invalid-UTF-8 path, reported
   honestly.
4. `docs/GETTING-STARTED.md` verified read-only (no drift) — no edit, as planned.