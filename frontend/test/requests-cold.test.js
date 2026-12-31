import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const requestsView = readFileSync(new URL('../src/lib/RequestsView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');

test('cold cached rows render a labelled snowflake and row-cold class', () => {
  assert.match(requestsView, /r\.cold \? '❄' : r\.cached/);
  assert.match(requestsView, /aria-label=\{r\.cold \? 'no cached prompt tokens' : undefined\}/);
  assert.match(requestsView, /title=\{r\.cold \? 'cold cache' : undefined\}/);
  assert.match(requestsView, /r\.cold \?\s*'row-cold' : ''/);
  assert.match(appCss, /\.row-cold\s*\{[^}]*--info/s);
});

test('cached cell does not hard-code a zero', () => {
  const cachedCell = requestsView.split('<td class="right">{r.cached}</td>').pop();
  assert.doesNotMatch(cachedCell, />\s*0\s*</);
});
