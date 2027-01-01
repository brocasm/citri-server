import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { engineStatus, phaseBadge, phaseVariant } from '../src/lib/derive.js';

// HF12: the header state badge must be an exact copy of the WIP card badge —
// both derive text+variant from the single source of truth in derive.js, and
// the header badges must be pushed to the right of the header row.

const live = (overrides) => ({
  state: 'idle', busy: false, phase: null,
  ...overrides
});

test('phaseBadge/phaseVariant parity: busy decode → same text and variant as card', () => {
  // Card contract: busy → warning; text = phaseLabel(phase) (fallback state).
  const card = { text: phaseBadge(live({ busy: true, state: 'decode', phase: 'writing' })), variant: phaseVariant(live({ busy: true, state: 'decode', phase: 'writing' })) };
  assert.equal(card.text, 'writing');
  assert.equal(card.variant, 'warning');
  // Header consumes the same function — identical output by construction.
  assert.equal(phaseBadge(live({ busy: true, state: 'decode', phase: 'writing' })), card.text);
  assert.equal(phaseVariant(live({ busy: true, state: 'decode', phase: 'writing' })), card.variant);
});

test('phaseBadge/phaseVariant parity: idle → same text and variant as card', () => {
  assert.equal(phaseBadge(live({ busy: false })), 'idle');
  assert.equal(phaseVariant(live({ busy: false })), 'success');
});

test('phaseBadge: busy with unknown phase falls back to state label', () => {
  assert.equal(phaseBadge(live({ busy: true, state: 'prefill', phase: 'weird' })), 'prefill');
  assert.equal(phaseVariant(live({ busy: true, state: 'prefill', phase: 'weird' })), 'warning');
});

test('phaseBadge/phaseVariant: no snapshot → — / secondary', () => {
  assert.equal(phaseBadge(null), '—');
  assert.equal(phaseVariant(null), 'secondary');
});

test('+page.svelte consumes engineStatus — no raw phaseBadge/phaseVariant, no divergent state logic', () => {
  const src = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');
  assert.match(src, /engineStatus/);
  assert.doesNotMatch(src, /phaseBadge\(/);
  assert.doesNotMatch(src, /phaseVariant\(/);
  assert.doesNotMatch(src, /STATE_VARIANT\[live\.snapshot/);
  assert.doesNotMatch(src, /live\.snapshot\?\.live\.state \|\| EM_DASH/);
});

test('LiveView.svelte consumes phaseBadge/phaseVariant for the WIP badge and engineStatus for the trace card', () => {
  const src = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
  assert.match(src, /phaseBadge\(live\)/);
  assert.match(src, /phaseVariant\(live\)/);
  assert.match(src, /engineStatus\(snapshot\)/);
});

test('engineStatus parity: healthy snapshot delegates unchanged to phaseBadge/phaseVariant', () => {
  const liveObj = live({ busy: true, state: 'decode', phase: 'writing' });
  const snap = { live: liveObj, engine_state: 'ready', lost: { total: 0 } };
  assert.deepEqual(engineStatus(snap), { label: phaseBadge(liveObj), variant: phaseVariant(liveObj), active: false });
  const idle = { live: live({ busy: false }), engine_state: 'ready', lost: { total: 0 } };
  assert.deepEqual(engineStatus(idle), { label: phaseBadge(idle.live), variant: phaseVariant(idle.live), active: false });
});

test('engineStatus: engine_lost / non-ready engine_state activates the trace card', () => {
  assert.equal(engineStatus({ live: null, engine_state: 'ready', lost: { total: 2 } }).active, true);
  assert.equal(engineStatus({ live: null, engine_state: 'restarting', lost: { total: 0 } }).active, true);
});

test('app.css pushes header badges to the right and wraps on narrow screens', () => {
  const css = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
  assert.match(css, /\.head\s*\{[^}]*justify-content:\s*space-between/);
  // Header items (title, theme, settings, stacked badges) must wrap instead
  // of overflowing on narrow viewports.
  assert.match(css, /\.head\s*\{[^}]*flex-wrap:\s*wrap/);
});
