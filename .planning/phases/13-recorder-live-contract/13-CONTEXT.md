# Phase 13 — Recorder/live contract correction : Context

date: 2027-01-01
source: PO-approved Stage 1 following the PR #30 read-only audit
audience: PM and future implementation child

## Decision

Stage 1 is an independent observability-contract correction cut from current `dev` (`8e0905e5becdf01af518f7f99491a08669689119`). It is not a PR #30 merge and must not import unrelated loop-guard, auto-update, settings-persistence, documentation, or `.planning` changes from that 107-file branch.

The dashboard remains the metrics integration point. Core v0.2.6 exposes observer/timing contracts but no built-in `/metrics`, `/monitor`, or Prometheus endpoint in the inspected source. The existing Recorder, middleware/publisher, SSE path, and static dashboard stay.

## Confirmed source problems

1. `Recorder#snapshot` selects `@queue.find { |e| e[:id] == @live_id } || @queue.first`. Because `:start` precedes slot acquisition, the FIFO fallback can display a waiting request as live/prefill before its first `:progress`. With parallel requests, the last progressing request is only an approximation, not exclusive slot ownership.
2. `handle_finish` converts missing cache usage to `cached_tokens = 0`; `handle_engine_lost` also records zero. `isColdRow` treats numeric zero as cold, producing false cold rows despite the cumulative counter correctly ignoring missing observations.
3. PR #30's loop-guard pending counter can be attributed to the next arbitrary live request, not the guarded request. Exact attribution needs explicit request correlation or an upstream scheduling event.
4. Settings persistence is atomic per key, not per batch; a later-key failure can leave earlier keys written while runtime state is unchanged.

Findings 3 and 4 belong to separate reviewed changes, not Stage 1.

## Stage 1 scope

- Add additive active-request tracking while retaining the existing `live` compatibility field.
- Remove the pre-progress FIFO misidentification.
- Preserve bounded memory and the existing shutdown `engine_lost` behavior.
- Preserve unknown cache measurements as `nil`; increment cumulative cold-cache count only for explicit observed zero.
- Handle live and final timing fields explicitly and map resume/checkpoint observations without inventing cache-session identity.
- Keep JSON and SSE snapshot shape parity.
- Add focused regression tests for concurrent interleaving, waiting-before-progress, missing versus zero usage, cache lineage, JSON/SSE parity, and close behavior.

## Explicit non-goals

- No loop-guard implementation or badge fix.
- No settings persistence changes.
- No auto-update changes.
- No new upstream core metrics port.
- No cache identity fabrication.
- No deploy, live verification, push, PR, merge, tag, release, or production engine change.
- NemoChonk remains excluded as early WIP.

## Verification environment

Host has no Ruby. Ruby tests must run in Docker `ruby:3.3`. The current image has Ruby 3.3.14 and bundled minitest 5.20.0 but lacks project Rack dependencies. A previous dependency installation failed because rubygems.org timed out. Do not claim tests passed without running them.

Frontend dependencies are not installed in the temporary analysis clone. Existing PR #30 claims of 540 Ruby tests, 247 frontend tests, and a successful build remain independently unverified.

## Implementation handoff

This file is research/context, not a decision-complete implementation plan. A formal GSD plan must turn this scope into exact file-level changes, acceptance criteria, and RED/GREEN commands before execution.