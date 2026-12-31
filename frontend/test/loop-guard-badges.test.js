import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { LOOP_GUARD_LABEL, mapRequestRow } from '../src/lib/derive.js';

const read = (path) => readFileSync(new URL(path, import.meta.url), 'utf8');
const requests = read('../src/lib/RequestsView.svelte');
const live = read('../src/lib/LiveView.svelte');

test('LOOP_GUARD_LABEL is the single label source', () => {
  assert.equal(LOOP_GUARD_LABEL, 'loop guarded');
});

test('mapRequestRow maps loop_guarded strictly', () => {
  assert.equal(mapRequestRow({ loop_guarded: true }).loopGuarded, true);
  assert.equal(mapRequestRow({}).loopGuarded, false);
  assert.equal(mapRequestRow({ loop_guarded: 1 }).loopGuarded, false);
});

test('RequestsView renders the warning badge inside the finish cell', () => {
  assert.match(requests, /\{#if r\.loopGuarded\}[\s\S]*?<span class="badge warning">\{LOOP_GUARD_LABEL\}<\/span>[\s\S]*?<span class="sr-only">/);
  const finishCell = requests.match(/<td><span class=\{`badge \$\{r\.finishVariant\}`\}>\{r\.finish\}<\/span>([\s\S]*?)<\/td>/)?.[1] ?? '';
  assert.match(finishCell, /LOOP_GUARD_LABEL/);
  assert.doesNotMatch(requests, /<th[^>]*>loop guarded<\/th>/);
});

test('LiveView renders the warning badge in the WIP header only when live.loop_guarded', () => {
  assert.match(live, /\{#if live\?\.loop_guarded === true\}[\s\S]*?<span class="badge warning">\{LOOP_GUARD_LABEL\}<\/span>/);
});
