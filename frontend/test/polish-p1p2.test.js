import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { compile } from 'svelte/compiler';
import { fmtAge, idleLine } from '../src/lib/derive.js';

// Impeccable polish P1/P2 — source assertions (2027-01-01 critique).
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const infoView = readFileSync(new URL('../src/lib/InfoView.svelte', import.meta.url), 'utf8');
const controlsView = readFileSync(new URL('../src/lib/ControlsView.svelte', import.meta.url), 'utf8');
const confirmJs = readFileSync(new URL('../src/lib/confirm.js', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');

// --- 1. P1 KPI grouping ------------------------------------------------------

test('P1: the three RAM cards merge into one Memory card with three sub-values', () => {
  assert.doesNotMatch(liveView, /class="label">RAM available</);
  assert.doesNotMatch(liveView, /class="label">Server RAM \(dashboard\+router\)/);
  assert.doesNotMatch(liveView, /class="label">Engine RAM \(child\)/);
  const memory = liveView.match(/<div class="card memory">([\s\S]*?)\n  <\/div>/);
  assert.ok(memory, 'merged Memory card must exist');
  assert.match(memory[0], /class="label">Memory</);
  assert.match(memory[0], /class="value main num">\{ram\.available\} <small>\{ram\.percent\}<\/small>/);
  assert.match(memory[0], /class="side-line num">process \{ram\.process\} · engine \{ram\.engine\}<\/p>/);
  // No new color or second type family: only existing tokens/classes.
  for (const needle of ['value main num', 'side-line num']) {
    assert.ok(memory[0].includes(needle), `Memory card keeps ${needle}`);
  }
});

test('P1: Decode tok/s and Wall time are first-rank KPIs, marked in markup', () => {
  assert.match(liveView, /<div class="card kpi-primary">[\s\S]*?class="label">Decode tok\/s/);
  assert.match(liveView, /<div class="card kpi-primary">[\s\S]*?class="label">Wall time/);
  const rail = appCss.match(/\.card\.kpi-primary \{([\s\S]*?)\}/);
  assert.ok(rail, 'app.css must define .card.kpi-primary');
  assert.match(rail[1], /border-left: 4px solid var\(--info\)/);
  assert.match(rail[1], /background: var\(--card\)/);
});

// --- 2. P1 stale banner ------------------------------------------------------

test('P1: fmtAge renders short second ages, EM_DASH when unknown', () => {
  assert.equal(fmtAge(42), '42s');
  assert.equal(fmtAge(3599), '3599s');
  assert.equal(fmtAge(null), '—');
  assert.equal(fmtAge(undefined), '—');
});

test('P1: LiveView shows the stale banner when status is not live, absent when live', () => {
  const banner = liveView.match(/\{#if status !== 'live'}([\s\S]*?)\n\{\/if\}/);
  assert.ok(banner, 'status banner conditional must exist');
  assert.match(banner[0], /class=\{`state-banner status-banner \$\{status === 'offline' \? 'rail-danger' : 'rail-warning'\}`\} role="status"/);
  assert.match(banner[0], /badge \$\{status === 'offline' \? 'danger' : 'warning'\} big-badge/);
  assert.match(banner[0], /\{TRANSPORT_LABELS\[status\] \|\| TRANSPORT_LABELS\.connecting\}/);
  assert.match(banner[0], /last reading \{fmtAge\(ageSec\)\} ago/);
  assert.match(liveView, /const ageSec = \$derived\(!live \|\| live\.updatedAt === null \? null : Math\.max\(0, Math\.floor\(\(Date\.now\(\) - live\.updatedAt\) \/ 1000\)\)/);
  // Banner sits above the KPI grid and renders nothing while status is live.
  assert.ok(liveView.indexOf("{#if status !== 'live'}") < liveView.indexOf('<section class="grid cards"'));
});

// --- 3. P2 shared confirm pattern --------------------------------------------

test('P2: confirm.js exposes the shared focus-on-open + Escape-cancel pattern', () => {
  assert.match(confirmJs, /export function focusConfirm\(id\) \{/);
  assert.match(confirmJs, /requestAnimationFrame\(\(\) => \{\s*const el = document\.getElementById\(id\);\s*if \(el\) el\.focus\(\);\s*\}\)/);
  assert.match(confirmJs, /export function confirmEscape\(event, cancel\) \{/);
  assert.match(confirmJs, /if \(event\.key === 'Escape'\) cancel\(\);/);
});

test('P2: InfoView confirm handles focus + Escape via the shared pattern', () => {
  assert.match(infoView, /from '#lib\/confirm\.js'/);
  assert.match(infoView, /focusConfirm\('info-update-confirm-go'\)/);
  assert.match(infoView, /<svelte:window onkeydown=\{\(event\) => confirmEscape\(event, cancelConfirm\)\} \/>/);
  assert.match(infoView, /function cancelConfirm\(\) \{\s*confirming = false;\s*\}/);
});

test('P2: ControlsView confirm uses the same shared pattern', () => {
  assert.match(controlsView, /from '#lib\/confirm\.js'/);
  assert.match(controlsView, /focusConfirm\('controls-confirm-go'\)/);
  assert.match(controlsView, /confirmEscape\(event, cancelConfirm\)/);
  assert.doesNotMatch(controlsView, /event\.key === 'Escape'/, 'Escape handling must live in the shared helper');
});

// --- 4. P2 WIP idle -----------------------------------------------------------

test('P2: idleLine is a single muted line; EM_DASH when the last run is unknown', () => {
  assert.equal(idleLine(null), 'Idle — last run —');
  assert.equal(idleLine(2.5), 'Idle — last run 2.50 s');
  assert.equal(idleLine(2.5, 12), 'Idle — last run 2.50 s · 12s ago');
});

test('P2: idle collapses prefill/decode rows; busy keeps the full rows', () => {
  assert.match(liveView, /const busy = \$derived\(!\(!live \|\| !live\.busy\)\)/);
  assert.match(liveView, /\{#if busy\}[\s\S]*?class="fg-info">prefill[\s\S]*?class="fg-success">decode[\s\S]*?\{\/if\}/);
  const idleRow = liveView.match(/<div class="wip-row muted idle">([\s\S]*?)<\/div>/);
  assert.ok(idleRow, 'single idle row must exist');
  assert.match(idleRow[0], /\{idleLine\(newest \? newest\.duration_s : null\)\}/);
  // The idle row replaces the two counter rows, not adds to them.
  assert.ok(liveView.indexOf('wip-row muted idle') > liveView.indexOf('{#if busy}'));
});

test('P2: components compile cleanly under Svelte 5 after the polish', () => {
  assert.doesNotThrow(() => compile(liveView, { filename: 'LiveView.svelte', generate: 'client' }));
  assert.doesNotThrow(() => compile(infoView, { filename: 'InfoView.svelte', generate: 'client' }));
  assert.doesNotThrow(() => compile(controlsView, { filename: 'ControlsView.svelte', generate: 'client' }));
});