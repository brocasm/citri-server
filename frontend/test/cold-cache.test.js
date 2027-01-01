import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');

test('Cumulative tokens displays one cumulative cold-cache count', () => {
  assert.match(liveView, /const coldCacheTotal = \$derived\(fmtInt\(snapshot\?\.totals\?\.cold_cache_total\)\);/);
  assert.match(liveView, /<p class="side-line num">Cold: \{coldCacheTotal\}<\/p>/);
  assert.doesNotMatch(liveView, /coldCount|cold\.cold|cold\.total| of \$\{cold\.total\} kept/);
});

test('WIP card frosts only during cold-cache prefill', () => {
  assert.match(liveView, /isColdRow\(live\)/);
  assert.match(liveView, /live && live\.busy && live\.state === 'prefill' && isColdRow\(live\)/);
  assert.match(liveView, /class=\{activeCold \? 'card wip-frost' : 'card'\}/);
  assert.match(appCss, /\.wip-frost::after\s*\{[^}]*backdrop-filter:\s*blur\(2px\);[^}]*transition:\s*opacity 300ms ease;/s);
});
