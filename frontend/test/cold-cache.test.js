import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
const citron = readFileSync(new URL('../src/lib/Citron.svelte', import.meta.url), 'utf8');

test('Cumulative tokens displays one cumulative cold-cache count', () => {
  assert.match(liveView, /const coldCacheTotal = \$derived\(fmtInt\(snapshot\?\.totals\?\.cold_cache_total\)\);/);
  assert.match(liveView, /<p class="side-line num">Cold: \{coldCacheTotal\}<\/p>/);
  assert.doesNotMatch(liveView, /coldCount|cold\.cold|cold\.total| of \$\{cold\.total\} kept/);
});

test('WIP card stays fully readable: frost is scoped to the citron enclosure', () => {
  assert.match(liveView, /isColdRow\(live\)/);
  assert.match(liveView, /live && live\.busy && live\.state === 'prefill' && isColdRow\(live\)/);
  // The WIP card itself is never frosted — PO: the whole-card blur made it
  // illegible. The frost lands on the citron well (citri-col) instead.
  assert.match(liveView, /class=\{activeCold \? 'citri-col wip-frost' : 'citri-col'\}/);
  assert.doesNotMatch(liveView, /card wip-frost/);
  // Frost contract on the enclosure: themed cold layers that adapt to both
  // palettes (color-mix on --info), sheen animation, frosted rim. No
  // backdrop blur — the gauge and tok/s under the frost must stay crisp.
  assert.match(appCss, /\.citri-col\.wip-frost::after\s*\{[^}]*conic-gradient\(/s);
  assert.match(appCss, /\.citri-col\.wip-frost::after\s*\{[^}]*color-mix\(in srgb, var\(--info\)[^)]*\)/s);
  assert.doesNotMatch(appCss, /\.wip-frost[^\n]*\{[^}]*backdrop-filter/s);
  assert.match(appCss, /\.citri-col\.wip-frost\s*\{[^}]*box-shadow:[^}]*color-mix\(in srgb, var\(--info\)/s);
  assert.match(appCss, /@keyframes frost-sheen\s*\{/);
});

test('Citron animation shows falling snowflakes, not drops', () => {
  assert.match(citron, /class="flake"/);
  assert.match(citron, /@keyframes sf\s*\{/);
  assert.doesNotMatch(citron, /class="drop"/);
  assert.doesNotMatch(citron, /\.lemon \.drop/);
  assert.doesNotMatch(citron, /class="rip"/);
  assert.doesNotMatch(citron, /\.lemon \.rip/);
  // PO (2027-01-01): snowflakes are a permanent ambient animation — they are
  // NOT gated by dropsActive / busy / cold cache. No conditional state var,
  // no visibility toggle: the flake keyframes always run.
  assert.doesNotMatch(citron, /dropsActive/);
  assert.doesNotMatch(citron, /--flake-state/);
  assert.match(citron, /animation: sf 1\.5s infinite/);
});

test('Snowflakes are permanent: LiveView has no dropsActive gate or Juice drops switch', () => {
  assert.doesNotMatch(liveView, /dropsActive/);
  assert.doesNotMatch(liveView, /Juice drops/);
  assert.doesNotMatch(liveView, /drops-control/);
});
