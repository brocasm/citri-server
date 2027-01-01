import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const view = readFileSync(new URL('../src/lib/InfoView.svelte', import.meta.url), 'utf8');
const css = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
const page = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');

test('InfoView imports and calls backendsView (no hardcoded backend/gem names)', () => {
  assert.match(view, /from\s+['"]#lib\/derive\.js['"]/);
  assert.match(view, /backendsView\s*\(/);
  for (const forbidden of ['qwen4', 'muse', 'citri-qwen4', 'citri-muse', 'MuseGlimmer']) {
    assert.ok(!view.includes(forbidden), `InfoView.svelte must not hardcode ${forbidden}`);
  }
});

test('InfoView renders the Backends card with tablist, table and update badges', () => {
  for (const needle of [
    'class="tabs"', 'role="tablist"', 'role="tab"', 'aria-selected', 'aria-label="Backends"',
    'scope="col"', 'scope="row"', 'No backends reported.', 'class="card backends-card"',
    'class={`badge ${row.variant}`}'
  ]) {
    assert.ok(view.includes(needle), `InfoView.svelte missing: ${needle}`);
  }
});

test('Backends tab picker follows the ARIA tabs keyboard pattern', () => {
  // Roving tabindex: only the selected tab is in the tab order.
  assert.match(view, /tabindex=\{row\.name === selectedName \? 0 : -1\}/);
  // Arrow/Home/End navigation lives on the tablist container.
  assert.match(view, /onkeydown=\{onTablistKeydown\}/);
  assert.match(view, /function onTablistKeydown\(event\)/);
  for (const key of ["'ArrowRight'", "'ArrowLeft'", "'Home'", "'End'"]) {
    assert.ok(view.includes(key), `onTablistKeydown missing ${key}`);
  }
});

test('InfoView side-line says the dashboard is checked against RubyGems, not GitHub', () => {
  assert.match(view, /the dashboard against RubyGems/);
  assert.ok(!view.includes('GitHub'), 'InfoView.svelte must not mention GitHub releases');
});

test('InfoView keeps the six existing info cards', () => {
  for (const label of ['citri-core version', 'Backend', 'Dashboard version', 'Mode',
                       'citri-core updates', 'Dashboard updates']) {
    assert.ok(view.includes(label), `InfoView.svelte missing card label: ${label}`);
  }
});

test('app.css defines the full-width backends card', () => {
  assert.ok(css.includes('.card.backends-card'), 'app.css missing .card.backends-card');
});

test('InfoView renders the update card with confirm dialog and live status', () => {
  for (const needle of [
    'hasUpdates(', 'class="card update-card"', 'disabled={!canUpdate}',
    'role="status"', 'aria-live="polite"', 'role="alertdialog"', 'controls.update()',
    'Install available updates for the dashboard, core and backends, then restart the service?'
  ]) {
    assert.ok(view.includes(needle), `InfoView.svelte missing: ${needle}`);
  }
  // No hardcoded gem name in the update card (forbidden backend names already checked above).
  assert.ok(!view.includes('citri-server'), 'update card must not hardcode a gem name');
});

test('+page.svelte passes controls to InfoView', () => {
  assert.match(page, /<InfoView[^>]*controls=\{controls\}/);
});

// --- 09-05: update progress panel (static source assertions, 08-05 precedent) ---

// Phase 17 (B8-S4): the phase line goes through updatePhaseSummary (total
// duration vs since-failure); fmtUptime/updatePhaseLabel no longer imported.
test('09-05: InfoView imports the update progress helpers from derive.js', () => {
  const importLine = view.match(/import\s*\{[^}]*\}\s*from\s*'#lib\/derive\.js'/) || '';
  for (const name of ['updateStepLabel', 'updatePhaseSummary', 'timeLabel', 'EM_DASH']) {
    assert.ok(String(importLine).includes(name), `derive import line missing ${name}`);
  }
  assert.ok(!String(importLine).includes('updatePhaseLabel'), 'updatePhaseLabel must be removed from imports');
  assert.ok(!String(importLine).includes('fmtUptime'), 'fmtUptime must be removed from imports');
});

test('17-04: phase line uses updatePhaseSummary and journal lines carry the gem', () => {
  assert.ok(view.includes('{updatePhaseSummary(updateBlock)}'), 'phase line must render updatePhaseSummary(updateBlock)');
  assert.ok(!view.includes('Phase: {updatePhaseLabel(updateBlock.phase)}'), 'old ambiguous phase line must be gone');
  assert.ok(view.includes('e.gem'), 'journal lines must render the entry gem');
});

test('09-05: InfoView derives the update block, journal and log tail from controls.data', () => {
  assert.match(view, /const updateBlock = \$derived\(/);
  assert.match(view, /controls\.data\.update/);
  assert.match(view, /Array\.isArray\(updateBlock\?\.journal\)/);
  assert.match(view, /typeof updateBlock\?\.log_tail === 'string'/);
});

test('09-05: InfoView renders the update progress panel inside the update card', () => {
  for (const needle of [
    '<section class="progress-panel" aria-label="Update progress">',
    '<ol class="progress-steps">',
    '{#each journal as e, i (e.ts + \':\' + e.step + \':\' + i)}',
    'Update — restarting',
    'updateBlock.phase === \'failed\'',
    '<pre class="log-tail">{logTail}</pre>'
  ]) {
    assert.ok(view.includes(needle), `InfoView.svelte missing: ${needle}`);
  }
});

test('09-05: panel is gated on a visible journal or log tail', () => {
  const gate = view.match(/\{#if updateBlock && \(journal\.length > 0 \|\| logTail !== ''\)\}/);
  assert.ok(gate, 'panel gate must require journal.length > 0 or a non-empty logTail');
});

test('09-05: the progress panel carries no aria-live', () => {
  const start = view.indexOf('<section class="progress-panel"');
  const end = view.indexOf('</section>', start);
  assert.notEqual(start, -1, 'progress panel section not found');
  const section = view.slice(start, end);
  assert.ok(!section.includes('aria-live'), 'progress panel must not use aria-live');
  // The existing updateMessage live region is untouched and stays outside the panel.
  const beforePanel = view.slice(0, start);
  assert.ok(beforePanel.includes('aria-live="polite"'), 'updateMessage aria-live must be preserved');
});

test('app.css defines the full-width update card', () => {
  assert.ok(css.includes('.card.update-card'), 'app.css missing .card.update-card');
});
