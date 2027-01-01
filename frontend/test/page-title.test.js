import test from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';

const dashboardSource = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');
const settingsSource = readFileSync(new URL('../src/routes/settings/+page.svelte', import.meta.url), 'utf8');

test('dashboard route declares its own document title', () => {
  assert.match(dashboardSource, /<svelte:head>\s*<title>Citri — Dashboard<\/title>\s*<\/svelte:head>/);
});

test('settings route keeps a distinct document title', () => {
  assert.match(settingsSource, /<title>Citri — Settings<\/title>/);
});

test('prerendered dashboard emits the dashboard document title', () => {
  const page = new URL('../build/index.html', import.meta.url);
  assert.ok(existsSync(page), 'npm run build must emit build/index.html');
  assert.match(readFileSync(page, 'utf8'), /<title>Citri — Dashboard<\/title>/);
});
