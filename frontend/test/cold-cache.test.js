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
  // Frost contract: frosted-glass overlay (blur) + themed cold layers that
  // adapt to both palettes (color-mix on --info), sheen animation, frosted rim.
  assert.match(appCss, /\.wip-frost::after\s*\{[^}]*backdrop-filter:\s*blur\(2px\) saturate\(1\.15\);/s);
  assert.match(appCss, /\.wip-frost::after\s*\{[^}]*conic-gradient\(/s);
  assert.match(appCss, /\.wip-frost::after\s*\{[^}]*color-mix\(in srgb, var\(--info\)[^)]*\)/s);
  assert.match(appCss, /\.wip-frost\s*\{[^}]*box-shadow:[^}]*color-mix\(in srgb, var\(--info\)/s);
  assert.match(appCss, /@keyframes frost-sheen\s*\{/);
});
