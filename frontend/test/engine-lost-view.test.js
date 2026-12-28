import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const liveSrc = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const requestsSrc = readFileSync(new URL('../src/lib/RequestsView.svelte', import.meta.url), 'utf8');

// 10-04 §E: LiveView engine-status trace card (supervisor `lost` + engine_state).
test('LiveView imports engineStatus and timeLabel from derive.js', () => {
  assert.match(liveSrc, /from '#lib\/derive\.js'/);
  assert.match(liveSrc, /engineStatus/);
  assert.match(liveSrc, /timeLabel/);
});

test('LiveView shows the Engine status trace card behind showTrace', () => {
  assert.match(liveSrc, /aria-label="Engine status"/);
  assert.match(liveSrc, /\{#if showTrace\}/);
  assert.match(liveSrc, /Engine lost — \{fmtInt\(lostTotal\)\} request/);
});

test('LiveView finish line counts engine lost via finishCounts(snapshot.lost)', () => {
  assert.match(liveSrc, /finishCounts\(\s*snapshot \? snapshot\.finish_counts : null,\s*snapshot \? snapshot\.lost : null\s*\)/);
  assert.match(liveSrc, /engine lost \{fc\.engine_lost\}/);
});

test('LiveView passes engine_state to progressbarAttrs', () => {
  assert.match(liveSrc, /progressbarAttrs\(live,\s*snapshot \? snapshot\.engine_state : null\)/);
});

test('LiveView renders lastLoss time/backend/pid/prompt from the wire event', () => {
  assert.match(liveSrc, /timeLabel\(lastLoss\.at\)/);
  assert.match(liveSrc, /\{lastLoss\.backend\}/);
  assert.match(liveSrc, /fmtInt\(lastLoss\.pid\)/);
  assert.match(liveSrc, /fmtInt\(lastLoss\.prompt_tokens\)/);
});

test('LiveView adds no aria-live and never renders raw server strings', () => {
  assert.doesNotMatch(liveSrc, /aria-live/);
  assert.doesNotMatch(liveSrc, /\.reason/);
  assert.doesNotMatch(liveSrc, /class=\{`[^`]*engine_state/);
  assert.doesNotMatch(liveSrc, /class=\{`[^`]*lastLoss\.reason/);
  assert.doesNotMatch(liveSrc, /class=\{`[^`]*lost\./);
});

// 10-04 §E: RequestsView engine_lost filter + lost rows.
test('RequestsView offers the engine_lost filter and imports lostRows', () => {
  assert.match(requestsSrc, /<option value="engine_lost">engine lost<\/option>/);
  assert.match(requestsSrc, /lostRows/);
});

test('RequestsView concatenates lostRows before filterRequests/searchRequests', () => {
  assert.match(requestsSrc, /filterRequests\(\s*\[\.\.\.lostRows\(lost\), \.\.\.requests\.map\(mapRequestRow\)\],\s*finish\s*\)/);
});

test('RequestsView each key is unique with index and countLabel suffixes lost count', () => {
  assert.match(requestsSrc, /\{#each rows as r, i \(/);
  assert.match(requestsSrc, /lostCount > 0/);
  assert.match(requestsSrc, /` · \$\{fmtInt\(lostCount\)\} lost`/);
});
