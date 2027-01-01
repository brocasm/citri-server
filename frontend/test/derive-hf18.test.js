import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

import { decodeInfo, progressbarAttrs } from '../src/lib/derive.js';

// Phase 13 replaces HF18's wording: decode counts output PIECES, not tokens.
// Accessibility: visible text and announced text must agree, and must not
// present output_pieces as tokens.

test('decodeInfo: text uses "pieces" not "tokens"', () => {
  const d = decodeInfo({ output_pieces: 37, tok_s: null, state: 'decode', phase: 'writing' });
  assert.ok(d.text.includes('pieces'), `expected "pieces" in text, got: ${d.text}`);
  assert.ok(!d.text.includes('tokens'), `text must not contain "tokens": ${d.text}`);
});

test('decodeInfo: aria uses "pieces" not "tokens"', () => {
  const d = decodeInfo({ output_pieces: 37, tok_s: null, state: 'decode', phase: 'writing' });
  assert.ok(d.aria.includes('pieces'), `expected "pieces" in aria, got: ${d.aria}`);
  assert.ok(!d.aria.includes('tokens'), `aria must not contain "tokens": ${d.aria}`);
});

test('decodeInfo: text and aria both mention "pieces"', () => {
  const d = decodeInfo({ output_pieces: 37, tok_s: null, state: 'decode', phase: 'writing' });
  assert.ok(d.text.includes('pieces'), 'text must use "pieces"');
  assert.ok(d.aria.includes('pieces'), 'aria must use "pieces"');
});

test('progressbarAttrs: decode aria contains "pieces" (via decodeInfo)', () => {
  const bar = progressbarAttrs({ state: 'decode', phase: 'writing', output_pieces: 37 });
  assert.ok(bar.label.includes('pieces'), `progressbar label must contain "pieces": ${bar.label}`);
  assert.ok(!bar.label.includes('tokens'), `progressbar label must not contain "tokens": ${bar.label}`);
  assert.ok(bar.valuetext.includes('pieces'), `progressbar valuetext must contain "pieces": ${bar.valuetext}`);
});

// HF18 (T7 Phase 6): Citron.svelte must derive peel and juice-dark from phaseColor.
// Source assertions: --citron-peel and --citron-juice-dark must reference phaseColor.

test('Citron.svelte: --citron-peel derives from phaseColor, not hardcoded', () => {
  const src = readFileSync(new URL('../src/lib/Citron.svelte', import.meta.url), 'utf8');
  // The inline style must set --citron-peel and --citron-juice-dark from phaseColor
  // (or their derivatives), not just --citron-juice.
  assert.ok(
    src.includes('--citron-peel') && src.includes('phaseColor'),
    'Citron.svelte must connect --citron-peel to phaseColor'
  );
  assert.ok(
    src.includes('--citron-juice-dark') && src.includes('phaseColor'),
    'Citron.svelte must connect --citron-juice-dark to phaseColor'
  );
  // The old hardcoded values must be gone (or at least not the sole source).
  // Check that --citron-peel is not hardcoded to var(--juice) alone.
  const peelMatch = src.match(/--citron-peel:\s*var\(--juice\)/);
  assert.ok(!peelMatch, '--citron-peel must not be hardcoded to var(--juice) only');
});