import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createSettings } from '../src/lib/settings.js';

const jsonResponse = (status, body) => ({ ok: status >= 200 && status < 300, status, json: async () => body });

test('settings client loads and saves only server settings', async () => {
  const calls = [];
  const client = createSettings({
    fetchImpl: async (url, init) => {
      calls.push([url, init]);
      if (init?.method === 'PUT') return jsonResponse(200, { loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95 });
      return jsonResponse(200, {
        busy_strict: true, auto_switch: false, loop_guard_enabled: true,
        loop_guard_threshold: 15, loop_guard_similarity: 0.9
      });
    }
  });

  assert.deepEqual(await client.load(), {
    busy_strict: true, auto_switch: false, loop_guard_enabled: true,
    loop_guard_threshold: 15, loop_guard_similarity: 0.9
  });
  assert.deepEqual(await client.save({ loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95 }), {
    loop_guard_enabled: false, loop_guard_threshold: 42, loop_guard_similarity: 0.95
  });
  assert.equal(calls[1][1].method, 'PUT');
  assert.equal(calls[1][1].headers['content-type'], 'application/json');
  assert.equal(calls[1][1].credentials, 'same-origin');
});

test('settings client maps server error codes to readable messages', async () => {
  for (const [status, body, message] of [
    [400, { error: 'invalid settings', code: 'invalid_settings' }, 'Invalid settings'],
    [500, { error: 'conf write failed', code: 'conf_write_failed' }, 'Settings could not be saved'],
    [401, { error: 'unauthorized', code: 'unauthorized' }, 'Not signed in']
  ]) {
    const client = createSettings({ fetchImpl: async () => jsonResponse(status, body) });
    await assert.rejects(client.save({ loop_guard_enabled: true, loop_guard_threshold: 15, loop_guard_similarity: 0.9 }), { message });
  }
  const client = createSettings({ fetchImpl: async () => { throw new Error('network'); } });
  await assert.rejects(client.load(), { message: 'Settings unavailable' });
});

test('settings page uses accessible server-backed controls and no localStorage', () => {
  const page = readFileSync(new URL('../src/routes/settings/+page.svelte', import.meta.url), 'utf8');
  assert.match(page, /href="\/monitor"/);
  assert.match(page, /aria-label="Loop guard enabled"/);
  assert.match(page, /aria-label="Loop guard threshold"/);
  assert.match(page, /aria-label="Loop guard similarity"/);
  assert.match(page, /min="1"/);
  assert.match(page, /max="1000"/);
  assert.match(page, /step="0\.01"/);
  assert.match(page, /onMount\(\(\) => load\(\)\)/);
  assert.doesNotMatch(page, /localStorage/);
  // Save/error feedback is a status side-line, not a filled badge — badges
  // encode engine/request state, not UI feedback (design system: One Signal
  // Rule). Color comes from the fg-utility classes.
  assert.match(page, /role="status" class=\{`side-line \$\{messageKind === 'success' \? 'fg-success' : 'fg-danger'\}`\}/);
  assert.doesNotMatch(page, /class=\{`badge \$\{messageKind/);
});
