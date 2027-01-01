import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
const citron = readFileSync(new URL('../src/lib/Citron.svelte', import.meta.url), 'utf8');

test('Cumulative tokens displays one cumulative cold-cache count', () => {
  assert.match(liveView, /const coldCacheTotal = \$derived\(fmtInt\(snapshot\?\.totals\?\.cold_cache_total\)\);/);
  // Cold + Drafts live in the cum-grid like the other fields (same label
  // above, same big monospace value below), not as side-lines below it.
  assert.match(liveView, /<div><span class="label">Cold<\/span><span class="value num">\{coldCacheTotal\}<\/span><\/div>/);
  assert.match(liveView, /<div><span class="label">Drafts<\/span><span class="value num">\{draftsView\(totals\)\}<\/span><\/div>/);
  assert.doesNotMatch(liveView, /side-line num">Cold:/);
  assert.doesNotMatch(liveView, /side-line num">Drafts:/);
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

test('Citron animation: juice drops by default, snowflakes only while cold cache is active', () => {
  // Both animation groups ship in the component: juice drops (default) and
  // snowflakes (cold cache).
  assert.match(citron, /class="drop"/);
  assert.match(citron, /class="flake"/);
  assert.match(citron, /@keyframes dr\s*\{/);
  assert.match(citron, /@keyframes sf\s*\{/);
  // a26aaa4 regression: the conditional state was removed and flakes went
  // permanent. PO correction (2027-01-01): drops are the default, the
  // cold-cache frost swaps them for snowflakes, and drops return when the
  // frost ends.
  assert.match(citron, /dropsActive/);
  assert.match(citron, /activeCold/);
  assert.match(citron, /--drop-state/);
  assert.match(citron, /--flake-state/);
  // Drops run only while busy and NOT in a cold prefill; flakes only while
  // the cold-cache frost is active.
  assert.match(citron, /dropsActive && !activeCold/);
  assert.match(citron, /activeCold \? 'visible' : 'hidden'/);
});

test('LiveView gates drops on busy and passes both states to Citron', () => {
  assert.match(liveView, /const dropsActive = \$derived\(!!\(live && live\.busy\)\);/);
  assert.match(liveView, /\{dropsActive\}/);
  assert.match(liveView, /\{activeCold\}/);
  // No preference switch: dropsActive is state, not a user preference
  // (the Juice drops plumbing stays removed — page-v1 V-1).
  assert.doesNotMatch(liveView, /Juice drops/);
  assert.doesNotMatch(liveView, /drops-control/);
});
