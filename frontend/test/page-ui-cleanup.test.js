import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const page = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');
const badges = page.split('<div class="head-badges">')[1]?.split('</div>')[0] || '';

test('header exposes the engine model with an em-dash fallback', () => {
  assert.match(page, /const modelLabel = \$derived\(live\.snapshot\?\.engine\?\.model \|\| EM_DASH\)/);
  assert.match(badges, /class="badge secondary">Model: \{modelLabel\}</);
});

test('header links to settings with an accessible name', () => {
  assert.match(page, /<a class="ui-btn" href="\/monitor\/settings" aria-label="Open settings">Settings<\/a>/);
  assert.equal((badges.match(/<span class=/g) || []).length, 3);
});
