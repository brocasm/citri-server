import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { compile } from 'svelte/compiler';

// wip-queue-frozen-progress: the WIP header must replace "x in flight" text
// with one lemon drop per waiting request (queuedExtra), while WIP progress
// continues to come only from the active request (snapshot.live / Recorder
// @active — the sole request holding the engine SLOT).
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
const head = liveView.split('<section class="grid pair">')[1].split('<div class="wip-body">')[0];

test('WIP header shows one lemon drop per waiting request instead of "in flight" text', () => {
  assert.doesNotMatch(head, /in flight at the router/);
  assert.match(head, /role="img"/);
  assert.match(head, /aria-label=\{`\$\{fmtInt\(queuedExtra\)\} waiting for the engine slot`\}/);
  assert.match(head, /\{#each Array\(queuedExtra\) as _, i \(i\)\}/);
  assert.match(head, /class=\{i === 0 \? 'queue-drop' : 'queue-drop queued'\}/);
  assert.match(appCss, /\.queue-drops\s*\{/);
  assert.match(appCss, /\.queue-drop\s*\{/);
});

test('queuedExtra is a safe integer count of waiting requests, leaving active progress untouched', () => {
  assert.match(liveView, /const queuedExtra = \$derived\(\s*queuedValue !== null\s*\? Math\.max\(0, Math\.floor\(queuedValue - \(live\?\.busy \? 1 : 0\)\)\)\s*: 0\s*\)/);
  assert.match(liveView, /const levelPct = \$derived\(\s*live && live\.state === 'decode' \? 100 :\s*live && live\.state === 'prefill' && pre\.pct !== null \? pre\.pct : 0\s*\)/);
});

test('LiveView.svelte compiles cleanly under Svelte 5', () => {
  assert.doesNotThrow(() => compile(liveView, { filename: 'LiveView.svelte', generate: 'client' }));
});
