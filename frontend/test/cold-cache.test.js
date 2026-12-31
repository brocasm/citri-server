import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');

test('Cumulative tokens counts cold-cache requests with an empty-state fallback', () => {
  assert.match(liveView, /coldCount\(snapshot \? snapshot\.requests : null\)/);
  assert.match(liveView, /cold\.total === 0 \? EM_DASH : `Cold: \$\{cold\.cold\} of \$\{cold\.total\} kept`/);
});

test('WIP card frosts only during cold-cache prefill', () => {
  assert.match(liveView, /isColdRow\(live\)/);
  assert.match(liveView, /live && live\.busy && live\.state === 'prefill' && isColdRow\(live\)/);
  assert.match(liveView, /class=\{activeCold \? 'card wip-frost' : 'card'\}/);
  assert.match(appCss, /\.wip-frost::after\s*\{[^}]*backdrop-filter:\s*blur\(2px\);[^}]*transition:\s*opacity 300ms ease;/s);
});
