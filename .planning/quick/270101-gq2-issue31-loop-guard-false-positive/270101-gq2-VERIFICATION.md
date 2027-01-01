---
quick_id: 270101-gq2
slug: issue31-loop-guard-false-positive
verified_at: 2027-01-01
env: Docker ruby:3.3 (no Ruby on host); `gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q`
---

# Verification: issue31-loop-guard-false-positive

All commands run fresh for this gate. HEAD = 66b1017, base = origin/dev 99c821a.

## 1. Full suite — baseline (origin/dev), extracted read-only via `git archive` to /tmp/issue31-baseline

```
540 runs, 2796 assertions, 7 failures, 4 errors, 0 skips
```
Failures/errors: DashboardBuildTest ×7, ProxyTest ×2, MiddlewareTest ×1 —
all caused by missing `lib/citri/dashboard/build/index.html` (frontend build
not committed in the worktree). Pre-existing, NOT regressions.

## 2. Full suite — HEAD (66b1017)

```
544 runs, 2829 assertions, 7 failures, 4 errors, 0 skips
```

## 3. Failure-list comparison (sorted test names, baseline vs HEAD)

```
== diff head vs baseline ==
IDENTICAL-FAILURE-LIST
```
Same 11 frontend failures/errors on both sides; +4 runs / +33 assertions at
HEAD are the new passing tests. No regressions.

## 4. Targeted tests — HEAD

```
$ ruby -Ilib -Itest test/router_loop_guard_test.rb
10 runs, 52 assertions, 0 failures, 0 errors, 0 skips

$ ruby -Ilib -Itest test/router_test.rb -n /loop_guard/
6 runs, 35 assertions, 0 failures, 0 errors, 0 skips
```

## 5. RED evidence (tests fail without the fix)

HEAD's `test/` copied over a read-only `git archive` extraction of
origin/dev (lib at 99c821a, tests at 66b1017):

```
RouterLoopGuardTest#test_ingress_fingerprint_ignores_system_and_tool_messages:
NoMethodError: undefined method `state' for an instance of
Citri::Router::LoopGuard::Ingress
10 runs, 36 assertions, 1 failures, 2 errors, 0 skips

RouterTest#test_control_status_exposes_loop_guard_state_enabled_and_per_mode:
/control/status must expose loop_guard state (issue #31).
Expected nil to be a kind of Hash, not NilClass.
6 runs, 28 assertions, 1 failures, 0 errors, 0 skips
```

RED (new tests fail against old lib) + GREEN (all pass at HEAD) → the TDD
cycle is evidenced independently of the in-session order attested in SUMMARY.

## 6. Plan done-criteria (frontmatter/§Tasks)

| Criterion | Result |
|---|---|
| Task 1: false-positive test red-then-green; threshold/bounds tests still green | ✅ RED §5, GREEN §4 (10 runs incl. pre-existing tests) |
| Task 2: state/mode tests red-then-green | ✅ RED §5 (`NoMethodError: state`), GREEN §4 |
| Task 3: payload test green; two payload-shape tests updated | ✅ GREEN §4; both shape tests in diff carry the `loop_guard` key |
| Full suite vs baseline | ✅ §1-3, identical failure list |

Caveat carried to REVIEW.md: the Task 3 payload test passes while production
egress wiring is broken (REVIEW.md finding 1) — green here does not certify
egress observability end-to-end.
