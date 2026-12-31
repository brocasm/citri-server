import test from 'node:test';
import assert from 'node:assert/strict';
import { coldCount, isColdRow, mapRequestRow } from '../src/lib/derive.js';

test('isColdRow requires numeric cached_tokens exactly zero', () => {
  assert.equal(isColdRow({ cached_tokens: 0 }), true);
  assert.equal(isColdRow({ cached_tokens: 5 }), false);
  assert.equal(isColdRow({}), false);
  assert.equal(isColdRow(null), false);
  assert.equal(isColdRow({ cached_tokens: '0' }), false);
});

test('coldCount counts zero-cache rows and tolerates empty or absent arrays', () => {
  assert.deepEqual(coldCount([{ cached_tokens: 0 }, { cached_tokens: 10 }, {}]), { cold: 1, total: 3 });
  assert.deepEqual(coldCount([]), { cold: 0, total: 0 });
  assert.deepEqual(coldCount(null), { cold: 0, total: 0 });
  assert.deepEqual(coldCount({}), { cold: 0, total: 0 });
});

test('mapRequestRow exposes cold and strict loopGuarded flags', () => {
  assert.equal(mapRequestRow({ cached_tokens: 0, loop_guarded: true }).cold, true);
  assert.equal(mapRequestRow({ cached_tokens: 0, loop_guarded: true }).loopGuarded, true);
  assert.equal(mapRequestRow({ cached_tokens: 5 }).cold, false);
  assert.equal(mapRequestRow({ cached_tokens: 5 }).loopGuarded, false);
  assert.equal(mapRequestRow({ loop_guarded: 1 }).loopGuarded, false);
});
