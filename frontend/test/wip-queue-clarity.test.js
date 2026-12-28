import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
// phantom-requests-count-mismatch fix: the WIP card and the Queued card must
// tell the truth about what they count. The Queued counter is the router's
// in-flight count (accepted, handler not returned) — it INCLUDES the request
// being processed; the engine queue behind the single SLOT is invisible
// upstream (citri-core, see .planning/upstream-queue-issue.md). The WIP card
// shows the processed request (Recorder @active) and must correlate the
// in-flight count so a queue jam is explained, not read as a stuck WIP.
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');

test('Queued card states router semantics (includes processed; engine queue invisible)', () => {
  assert.match(liveView, /includes the request being processed/);
  assert.match(liveView, /engine queue is invisible upstream/);
});

test('WIP card correlates the router in-flight count with the processed request', () => {
  assert.match(liveView, /in flight at the router/);
  assert.match(liveView, /waiting for the engine slot/);
});