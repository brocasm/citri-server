import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const liveSrc = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
test('LiveView surfaces metrics_backend_mismatch', () => {
  assert.match(liveSrc, /\{#if snapshot\?\.metrics_backend_mismatch\}/);
  assert.match(liveSrc, /Metrics from \{snapshot\.metrics_backend\}, not the mounted engine/);
});
