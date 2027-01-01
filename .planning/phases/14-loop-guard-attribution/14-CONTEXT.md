# Phase 14 — Loop guard attribution + fragmented egress : Context

date: 2027-01-01
source: PR #30 read-only audit (PO autonomy grant 2027-01-01)
audience: PM and future implementation planner/child

## Confirmed findings (from the audit, head 8e0905e evidence)

### F1 — Badge attribution by "next arbitrary live ID"

`prepare_loop_guard_request` increments a global `@loop_guard_pending` counter.
`project_loop_guard` consumes that counter by attributing it to whatever request
ID is next in the snapshot `live` view. Concrete interleaving: a guarded request
A finishes ingress counting, then B (unguarded) becomes the live request → B is
mis-badged `loop_guarded` and A never gets its badge. The existing test seeds
pending + a matching ID manually, so it cannot catch the interleaving. The
50-ID pending cap can silently discard attribution when exceeded.

### F2 — Fragmented payload parsing in egress

`LoopGuard::Egress#payloads_in` parses each current chunk line independently,
with no carry buffer. A JSON or SSE payload split across two writes (a common
case for large generations) is skipped entirely — lines are neither completed
nor queued. Existing tests only feed complete frames, so the gap is invisible.

### F3 — Honest limits of "stop" semantics

- Buffered `/v1/chat/completions` path: the guard detects and annotates, but the
  response is returned unchanged — no interruption is possible.
- Streaming path: `LoopGuardSink#write` emits a synthetic
  `data: {"choices":[{"delta":{},"finish_reason":"stop"}]}` + `data: [DONE]`,
  sets `@stopped`, raises `Stopped`; `Router#guard_egress` rescues/ensures around
  `body.call(...)`. This closes the relay connection to the client; there is no
  upstream cancellation API in citri v0.2.6, so the engine keeps generating.

Therefore the phase must scope itself as annotation/detection with honest
limits, or a real cancellation contract would have to come from upstream. The
PO-facing documentation must not describe the guard as a hard stop.

## Scope (locked)

- R-63: request-ID correlation for loop-guard attribution (ingress carries the
  request ID, or an explicit guard event names the ID) — never infer from the
  next live ID. The 50-ID cap must be bounded and its overflow observable.
- R-64: `payloads_in` carry buffer across chunk boundaries so fragmented
  SSE/JSON frames are parsed correctly; incomplete trailing fragments are held
  until completed or the stream ends.
- R-65: tests — concurrent/interleaved guarded + unguarded requests (A guarded,
  B live, B not badged, A badged); fragmented chunks (payload split across two
  writes); cap-overflow behavior documented and asserted.

## Non-goals

- No hard-stop / cancellation semantics (no upstream API exists; would need an
  upstream contract change — PO/upstream gate).
- No changes to loop-guard detection thresholds or constants
  (TOOL_WINDOW 10 / TOOL_REPS 3 / TEXT_WINDOW 24 / TEXT_REPS 4 stay).
- No frontend badge redesign beyond consuming correct attribution.
- No deploy, live verification, push, PR, merge, tag, release.

## Files (expected)

- `lib/citri/router/loop_guard.rb`
- `lib/citri/router.rb`
- `test/router_loop_guard_test.rb`, `test/router_test.rb`
- Frontend badge consumers only if attribution shape changes (`frontend/src/lib/**`).

## Verification

Ruby via Docker `ruby:3.3` only (no host Ruby); dependency-install failure is a
blocker. Frontend tests via `node --test` if touched.
