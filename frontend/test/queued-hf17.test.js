import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
// HF17: router queued-requests counter. The counter rides /control/status
// (the metrics snapshot is engine-owned; the real queue lives upstream in
// citri-core — see .planning/upstream-queue-issue.md). Phase 12 keeps the
// counter for WIP drops but removes the redundant KPI card.
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const page = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');

test('LiveView does not render the redundant queued KPI card', () => {
  assert.doesNotMatch(liveView, /\{#if queuedValue !== null\}/);
  assert.doesNotMatch(liveView, />Queued</);
});

test('+page.svelte feeds the queued counter from control status data', () => {
  assert.match(page, /queued=\{controls\.data \? controls\.data\.queued : null\}/);
});