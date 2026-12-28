import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Regression pin for V-1 (02-VERIFICATION.md): +page.svelte must pass the
// reactive `drops` $state to <LiveView>, not the imported `dropsEnabled`
// function (always truthy → drops never paused/hidden while busy, preference
// lost on reload).
const src = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');

test('V-1: LiveView receives reactive drops state, not the dropsEnabled function', () => {
  assert.match(src, /dropsEnabled=\{drops\}/);
  assert.doesNotMatch(src, /(?<![=])\{\s*dropsEnabled\s*\}/);
});

// 10-04 §E: header badge via engineStatus; single sr-only region extended
// with engineAnnouncement, no new aria-live.
test('header badge consumes engineStatus(live.snapshot) — no raw phaseBadge/phaseVariant', () => {
  assert.match(src, /engineStatus\(live\.snapshot\)/);
  assert.doesNotMatch(src, /phaseBadge\(/);
  assert.doesNotMatch(src, /phaseVariant\(/);
  assert.match(src, /class=\{`badge \$\{engineState\.variant\}`\}>\{engineState\.label\}<\/span>/);
});

test('single sr-only region: exactly one role="status" and one aria-live, extended with engineAnnouncement', () => {
  assert.equal((src.match(/role="status"/g) || []).length, 1);
  // `aria-live` occurs once in the template; the explanatory comment above it
  // also names it — count the attribute form only.
  assert.equal((src.match(/aria-live=/g) || []).length, 1);
  assert.match(src, /\{transportLabel\}\{phaseAnnouncement\}\{engineAnnouncement\}/);
  assert.match(src, /engineAnnouncement[\s\S]*engineState\.active/);
  assert.match(src, /engineAnnouncement[\s\S]*engineState\.label/);
});

test('header never renders raw reason / engine_state strings', () => {
  assert.doesNotMatch(src, /\.reason/);
  assert.doesNotMatch(src, /engine_state/);
});