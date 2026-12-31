import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
// Phase 12: the redundant KPI card is gone; the WIP header keeps the waiting
// request count as drops without claiming engine-side queue visibility.
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');

test('WIP header labels the waiting request drops', () => {
  assert.match(liveView, /waiting for the engine slot/);
});