import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');

test('Phase 12 removes the redundant Model, live tok/s, and queued KPI cards', () => {
  assert.doesNotMatch(liveView, /label">Model</);
  assert.doesNotMatch(liveView, /tok\/s \(live\)/);
  assert.doesNotMatch(liveView, /Queued/);
});

test('.ui-btn styles buttons and links alike (header Settings is an <a>)', () => {
  // The selector must not be scoped to button elements: the Settings link
  // in the header is an anchor and must carry the same instrument-button
  // treatment.
  assert.match(appCss, /(^|\n)\s*\.ui-btn \{/);
  assert.doesNotMatch(appCss, /button\.ui-btn/);
});

test('Live tok/s remains in the WIP body (exactly once) and queued drops use a muted class', () => {
  assert.match(liveView, /<div class="wip-body">[\s\S]*liveTokS/);
  // The gauge well shows the big live tok/s; the phase row must not repeat
  // the same readout twice inside one card.
  assert.equal(
    (liveView.match(/<div class="tok num">\{liveTokS\} <small>tok\/s<\/small><\/div>/g) || []).length,
    1
  );
  assert.match(liveView, /class=\{i === 0 \? 'queue-drop' : 'queue-drop queued'\}/);
  assert.match(appCss, /\.queue-drop\.queued\s*\{[^}]*fill:\s*var\(--muted\);[^}]*stroke:\s*var\(--muted\);[^}]*opacity:\s*0\.55;/s);
});
