import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

import {
  fmt, fmtInt, fmtCount, agg, timeLabel, finishVariant, finishLabel,
  prefillInfo, prefillTiming, elapsedAnchor, decodeInfo, contextInfo, pct, totalsView, draftsView,
  finishCounts, statsRow, mapRequestRow, filterRequests, searchRequests,
  engineStatus, lostRows,
  progressbarAttrs, phaseLabel, tweenDuration, ramInfo, updateBadge, infoValue, backendsView, hasUpdates, TRANSPORT_LABELS,
  STATE_VARIANT, FINISH_VARIANT, FINISH_LABELS, ENGINE_STATUS_LABELS,
  ENGINE_STATE_VARIANT, engineState,
  ENGINE_PHASE_LABELS, enginePhaseLabel, ENGINE_STEP_LABELS, stepLabel,
  TRANSIENT_PHASES, isTransientPhase, isTransient,
  UPDATE_STEP_LABELS, updateStepLabel,
  UPDATE_PHASE_LABELS, updatePhaseLabel, updatePhaseSummary,
  EM_DASH, PLACEHOLDER_ROW_MESSAGES
} from '../src/lib/derive.js';

// --- contract §6.1 sample snapshot (idle, one finished request) ---
function sampleSnapshot() {
  return {
    engine: { model: 'MuseGlimmer15/RX7900XTX', max_context: 131072, images: false },
    live: {
      state: 'idle', busy: false, id: null, elapsed_s: 0.0, prompt_tokens: 2048,
      prompt_processed: 0, prompt_total: 0, max_output_tokens: null,
      output_pieces: 0, tok_s: 0.0, phase: null, park: null
    },
    requests: [{
      id: 'chatcmpl-aaaaaaaaaaaaaaaaaaaaaaaa', time: 1766419200.123, duration_s: 2.345,
      finish: 'stop', prompt_tokens: 2048, cached_tokens: 1000, output_tokens: 42,
      prompt_ms: 250.0, decode_ms: 1000.0, prefill_tok_s: 4192.0, decode_tok_s: 41.0,
      error_class: null, drafts_offered: 7, drafts_accepted: 4,
      cache_key: null, conversation_id: null, cache_session: null, cache_cause: null
    }],
    requests_kept: 1,
    totals: { requests: 1, prompt_tokens: 2048, cached_tokens: 1000, output_tokens: 42,
              prompt_ms: 250.0, decode_ms: 1000.0, drafts_offered: 7, drafts_accepted: 4 },
    stats: {
      decode_tok_s: { mean: 41.0, median: 41.0, p95: 41.0, min: 41.0, max: 41.0, n: 1 },
      prompt_tok_s: { mean: 4192.0, median: 4192.0, p95: 4192.0, min: 4192.0, max: 4192.0, n: 1 },
      wall_s: { mean: 2.35, median: 2.35, p95: 2.35, min: 2.35, max: 2.35, n: 1 }
    },
    finish_counts: { stop: 1 },
    time: 1766419200.123
  };
}

// --- fmt / fmtInt / fmtCount / agg (UI-SPEC §3: tok/s 1 decimal) ---

test('fmt: null/undefined/non-finite → —; else toFixed(d)', () => {
  assert.equal(fmt(null), EM_DASH);
  assert.equal(fmt(undefined), EM_DASH);
  assert.equal(fmt(NaN), EM_DASH);
  assert.equal(fmt(Infinity), EM_DASH);
  assert.equal(fmt(-Infinity), EM_DASH);
  assert.equal(fmt(0), '0');
  assert.equal(fmt(41.0), '41');
  assert.equal(fmt(41.0, 1), '41.0');
  assert.equal(fmt(2.345, 2), '2.35');
  assert.equal(fmt('nope'), EM_DASH);
});

test('fmtInt: integers via toLocaleString, else —', () => {
  assert.equal(fmtInt(1234), '1,234');
  assert.equal(fmtInt(0), '0');
  assert.equal(fmtInt(null), EM_DASH);
  assert.equal(fmtInt(1.5), EM_DASH);
  assert.equal(fmtInt(1e21), EM_DASH);
});

test('fmtCount: Kio/Mio/Bio/Tio compact with one decimal (HF19)', () => {
  assert.equal(fmtCount(999), '999');
  assert.equal(fmtCount(1000), '1.0Kio');
  assert.equal(fmtCount(1234), '1.2Kio');
  assert.equal(fmtCount(3400000), '3.4Mio');
  assert.equal(fmtCount(1e9), '1.0Bio');
  assert.equal(fmtCount(1e12), '1.0Tio');
  assert.equal(fmtCount(null), EM_DASH);
});

test('agg: n > 0 → fmt value; n === 0 → —', () => {
  assert.equal(agg({ mean: 41.0, n: 1 }, 'mean'), '41.0');
  assert.equal(agg({ mean: 2.345, n: 1 }, 'mean', 2), '2.35');
  assert.equal(agg({ mean: 0.0, n: 0 }, 'mean'), EM_DASH);
  assert.equal(agg(null, 'mean'), EM_DASH);
});

// --- timeLabel ---

test('timeLabel: local HH:MM:SS from epoch seconds, else —', () => {
  const epoch = new Date(2026, 0, 2, 13, 45, 5).getTime() / 1000;
  assert.equal(timeLabel(epoch), '13:45:05');
  assert.equal(timeLabel(epoch + 0.123), '13:45:05');
  assert.equal(timeLabel(null), EM_DASH);
  assert.equal(timeLabel('x'), EM_DASH);
});

// --- finish badges ---

test('finishVariant whitelist: error/rejected danger, disconnect warning, stop success, else secondary', () => {
  assert.equal(finishVariant('error'), 'danger');
  assert.equal(finishVariant('rejected'), 'danger');
  assert.equal(finishVariant('disconnect'), 'warning');
  assert.equal(finishVariant('stop'), 'success');
  assert.equal(finishVariant('length'), 'secondary');
  assert.equal(finishVariant(null), 'secondary');
  assert.equal(finishVariant('stop; overflow:hidden'), 'secondary');
});

test('finishLabel: lowercased string or —', () => {
  assert.equal(finishLabel('stop'), 'stop');
  assert.equal(finishLabel(null), EM_DASH);
});

// --- finish whitelists + engine_lost (10-03) ---

test('FINISH_LABELS: frozen whitelist of exactly five finishes', () => {
  assert.deepEqual(FINISH_LABELS, {
    stop: 'stop', error: 'error', disconnect: 'disconnect',
    rejected: 'rejected', engine_lost: 'engine lost'
  });
  assert.equal(Object.isFrozen(FINISH_LABELS), true);
});

test('finishLabel: whitelist only; unknown/toString/number/null/undefined → EM_DASH', () => {
  assert.equal(finishLabel('engine_lost'), 'engine lost');
  assert.equal(finishLabel('stop'), 'stop');
  assert.equal(finishLabel('error'), 'error');
  assert.equal(finishLabel('disconnect'), 'disconnect');
  assert.equal(finishLabel('rejected'), 'rejected');
  assert.equal(finishLabel('bogus'), EM_DASH);
  assert.equal(finishLabel('toString'), EM_DASH);
  assert.equal(finishLabel(42), EM_DASH);
  assert.equal(finishLabel(null), EM_DASH);
  assert.equal(finishLabel(undefined), EM_DASH);
});

test('FINISH_VARIANT.engine_lost is danger', () => {
  assert.deepEqual(FINISH_VARIANT, {
    stop: 'success', error: 'danger', rejected: 'danger',
    disconnect: 'warning', engine_lost: 'danger'
  });
  assert.equal(finishVariant('engine_lost'), 'danger');
  assert.equal(finishVariant('toString'), 'secondary');
});

test('ENGINE_STATUS_LABELS: frozen whitelist of exactly one entry', () => {
  assert.deepEqual(ENGINE_STATUS_LABELS, { restarted: 'Engine restarted' });
  assert.equal(Object.isFrozen(ENGINE_STATUS_LABELS), true);
});

test('engineStatus: precedence — engine_state, then lost.total, then phaseBadge fallback', () => {
  const idleLive = { state: 'idle', busy: false, phase: null };
  const prefillLive = { state: 'prefill', busy: true, phase: 'prefill' };
  assert.deepEqual(engineStatus(null), { label: EM_DASH, variant: 'secondary', active: false });
  assert.deepEqual(engineStatus({ engine_state: 'ready', live: idleLive }),
    { label: 'idle', variant: 'success', active: false });
  assert.deepEqual(engineStatus({ engine_state: 'ready', live: prefillLive }),
    { label: 'prefill', variant: 'warning', active: false });
  assert.deepEqual(engineStatus({ engine_state: 'ready', live: idleLive, lost: { total: 2 } }),
    { label: 'Engine restarted', variant: 'warning', active: true });
  assert.deepEqual(engineStatus({ engine_state: 'restarting', live: idleLive }),
    { label: 'Restarting', variant: 'warning', active: true });
  assert.deepEqual(engineStatus({ engine_state: 'failed', live: idleLive }),
    { label: 'Failed', variant: 'danger', active: true });
  assert.deepEqual(engineStatus({ engine_state: 'stopped', live: idleLive }),
    { label: 'Stopped', variant: 'danger', active: true });
  assert.deepEqual(engineStatus({ engine_state: 'starting', live: idleLive }),
    { label: 'Starting', variant: 'warning', active: true });
  assert.deepEqual(engineStatus({ engine_state: 'waiting_ready', live: idleLive }),
    { label: 'Waiting for readiness', variant: 'warning', active: true });
  assert.deepEqual(engineStatus({ engine_state: 'stopping', live: idleLive }),
    { label: 'Stopping', variant: 'warning', active: true });
  // unknown engine_state never leaks the raw string: fall back to phaseBadge
  assert.deepEqual(engineStatus({ engine_state: 'weird', live: idleLive }),
    { label: 'idle', variant: 'success', active: false });
  // absent engine_state: today's behaviour
  assert.deepEqual(engineStatus({ live: idleLive }),
    { label: 'idle', variant: 'success', active: false });
  // engine_state outranks a busy live; lost.total non-numeric is ignored
  assert.deepEqual(engineStatus({ engine_state: 'restarting', live: prefillLive }),
    { label: 'Restarting', variant: 'warning', active: true });
  assert.deepEqual(engineStatus({ engine_state: 'ready', live: idleLive, lost: { total: '2' } }),
    { label: 'idle', variant: 'success', active: false });
});

// --- prefill / decode / context ---

test('prefillInfo: n / d tokens; pct rounded; total 0 or absent → —', () => {
  assert.deepEqual(prefillInfo({ prompt_processed: 512, prompt_total: 2048 }),
    { text: '512 / 2,048 tokens', pct: 25 });
  assert.equal(prefillInfo({ prompt_processed: 1, prompt_total: 3 }).pct, 33);
  assert.deepEqual(prefillInfo({ prompt_processed: 0, prompt_total: 0 }),
    { text: '0 / 0 tokens', pct: null });
  assert.equal(prefillInfo({ prompt_processed: 0, prompt_total: -1 }).pct, null);
  assert.equal(prefillInfo(null).pct, null);
});

test('decodeInfo: pieces, % always —, tok_s null → —', () => {
  const d = decodeInfo({ output_pieces: 37, tok_s: null, state: 'decode', phase: 'writing' });
  assert.deepEqual(d, {
    text: '37 pieces / —', pct: null, tok_s: EM_DASH,
    aria: 'writing, 37 pieces, percentage unavailable'
  });
  assert.ok(d.text.includes('pieces'), 'decode text uses "pieces" (Phase 13)');
  const idle = decodeInfo({ output_pieces: 0, tok_s: 0.0, state: 'idle', phase: null });
  assert.equal(idle.text, '0 pieces / —');
  assert.equal(idle.pct, null);
  assert.equal(idle.tok_s, '0.0');
});

test('contextInfo: prompt_tokens / max_context; missing denominator → —', () => {
  assert.equal(contextInfo({ prompt_tokens: 2048 }, { max_context: 131072 }), '2,048 / 131,072');
  assert.equal(contextInfo({ prompt_tokens: 2048 }, { max_context: 0 }), `2,048 / ${EM_DASH}`);
  assert.equal(contextInfo({ prompt_tokens: 2048 }, {}), `2,048 / ${EM_DASH}`);
  assert.equal(contextInfo(null, null), `${EM_DASH} / ${EM_DASH}`);
});

// --- prefillTiming: elapsed in any busy state, ETA prefill-only ---

test('prefillTiming: prefill → elapsed 1-decimal s + ETA from live tok/s', () => {
  assert.deepEqual(
    prefillTiming({ state: 'prefill', busy: true, elapsed_s: 12.4, tok_s: 100, prompt_processed: 242, prompt_total: 1072 }),
    { elapsed: '12.4 s', eta: 'ETA 8.3 s' });
});

test('prefillTiming: decode (busy) → elapsed shown, eta — (prefill-gated)', () => {
  const live = { state: 'decode', busy: true, phase: 'writing', elapsed_s: 12.4, tok_s: 100, prompt_processed: 0, prompt_total: 100 };
  assert.deepEqual(prefillTiming(live), { elapsed: '12.4 s', eta: EM_DASH });
});

test('prefillTiming: idle → both —', () => {
  const live = { state: 'idle', busy: false, elapsed_s: 0 };
  assert.deepEqual(prefillTiming(live), { elapsed: EM_DASH, eta: EM_DASH });
});

test('prefillTiming: tok_s 0 or null → eta —, elapsed still shown', () => {
  const base = { state: 'prefill', busy: true, elapsed_s: 5.0, prompt_processed: 100, prompt_total: 200 };
  assert.deepEqual(prefillTiming({ ...base, tok_s: 0 }), { elapsed: '5.0 s', eta: EM_DASH });
  assert.deepEqual(prefillTiming({ ...base, tok_s: null }), { elapsed: '5.0 s', eta: EM_DASH });
});

test('prefillTiming: missing/non-finite elapsed_s → elapsed —', () => {
  const base = { state: 'prefill', busy: true, tok_s: 100, prompt_processed: 100, prompt_total: 200 };
  assert.equal(prefillTiming({ ...base }).elapsed, EM_DASH);
  assert.equal(prefillTiming({ ...base, elapsed_s: NaN }).elapsed, EM_DASH);
});

test('prefillTiming: remaining ≤ 0 → eta —', () => {
  const base = { state: 'prefill', busy: true, elapsed_s: 3.0, tok_s: 100 };
  assert.equal(prefillTiming({ ...base, prompt_processed: 200, prompt_total: 200 }).eta, EM_DASH);
  assert.equal(prefillTiming({ ...base, prompt_processed: 250, prompt_total: 200 }).eta, EM_DASH);
});

test('prefillTiming: live null → both —', () => {
  assert.deepEqual(prefillTiming(null), { elapsed: EM_DASH, eta: EM_DASH });
});

// --- elapsedAnchor: tick anchor for the WIP elapsed display (any busy state) ---

test('elapsedAnchor: busy with finite elapsed_s → { base, at }', () => {
  const before = Date.now();
  const anchor = elapsedAnchor({ state: 'prefill', busy: true, elapsed_s: 12.4 });
  assert.equal(anchor.base, 12.4);
  assert.ok(Number.isFinite(anchor.at) && anchor.at >= before && anchor.at <= Date.now());
});

test('elapsedAnchor: decode (busy) → { base, at }; idle → null', () => {
  const anchor = elapsedAnchor({ state: 'decode', busy: true, phase: 'writing', elapsed_s: 12.4 });
  assert.equal(anchor.base, 12.4);
  assert.ok(Number.isFinite(anchor.at));
  assert.equal(elapsedAnchor({ state: 'idle', busy: false, elapsed_s: 0 }), null);
});

test('elapsedAnchor: missing/non-finite elapsed_s → null', () => {
  assert.equal(elapsedAnchor({ state: 'prefill', busy: true }), null);
  assert.equal(elapsedAnchor({ state: 'prefill', busy: true, elapsed_s: NaN }), null);
  assert.equal(elapsedAnchor({ state: 'prefill', busy: true, elapsed_s: Infinity }), null);
});

test('elapsedAnchor: live null → null', () => {
  assert.equal(elapsedAnchor(null), null);
});

test('pct: one decimal, — on zero denominator', () => {
  assert.equal(pct(1000, 2048), '48.8%');
  assert.equal(pct(5, 0), EM_DASH);
  assert.equal(pct(null, 10), EM_DASH);
});

// --- totals / drafts / finish counts ---

test('totalsView: total, prefilled = prompt − cached, cache usage 1-decimal %', () => {
  const t = totalsView(sampleSnapshot().totals);
  assert.equal(t.total, fmtCount(2090));
  assert.equal(t.prefilled, fmtCount(1048));
  assert.equal(t.cached, fmtCount(1000));
  assert.equal(t.decoded, fmtCount(42));
  assert.equal(t.cacheUsage, '48.8%');
  assert.equal(totalsView({ prompt_tokens: 0, cached_tokens: 0, output_tokens: 0 }).cacheUsage, EM_DASH);
  assert.equal(totalsView(null).total, EM_DASH);
});

test('draftsView: acceptance % only (single value, like Cold)', () => {
  assert.equal(draftsView({ drafts_accepted: 4, drafts_offered: 7 }), '57%');
  assert.equal(draftsView({ drafts_accepted: 0, drafts_offered: 0 }), EM_DASH);
  assert.equal(draftsView({ drafts_accepted: 3, drafts_offered: 0 }), EM_DASH);
  assert.equal(draftsView({ drafts_accepted: 3 }), EM_DASH);
  assert.equal(draftsView(null), EM_DASH);
});

test('finishCounts: missing keys → 0', () => {
  assert.deepEqual(finishCounts({ stop: 2 }), { stop: 2, error: 0, disconnect: 0, rejected: 0, engine_lost: 0 });
  assert.deepEqual(finishCounts(null), { stop: 0, error: 0, disconnect: 0, rejected: 0, engine_lost: 0 });
  assert.deepEqual(finishCounts(null, { total: 3 }), { stop: 0, error: 0, disconnect: 0, rejected: 0, engine_lost: 3 });
  assert.deepEqual(finishCounts(null, null), { stop: 0, error: 0, disconnect: 0, rejected: 0, engine_lost: 0 });
  assert.deepEqual(finishCounts({ stop: 1 }, { total: 2 }), { stop: 1, error: 0, disconnect: 0, rejected: 0, engine_lost: 2 });
});

// --- lostRows (10-03) ---

test('lostRows: newest first, same shape as mapRequestRow, finish engine_lost', () => {
  const epoch = new Date(2026, 0, 2, 13, 45, 5).getTime() / 1000;
  const lost = { total: 2, events: [
    { id: 'chatcmpl-aaaa111122223333', at: epoch, prompt_tokens: 73000 },
    { id: null, at: epoch + 60, prompt_tokens: null }
  ] };
  const rows = lostRows(lost);
  assert.equal(rows.length, 2);
  assert.deepEqual(Object.keys(rows[0]).sort(), Object.keys(mapRequestRow({})).sort());
  assert.equal(rows[0].idShort, EM_DASH);
  assert.equal(rows[0].idFull, EM_DASH);
  assert.equal(rows[0].time, timeLabel(epoch + 60));
  assert.equal(rows[0].prompt, EM_DASH);
  assert.equal(rows[1].idShort, 'aaaa11112222');
  assert.equal(rows[1].idFull, 'chatcmpl-aaaa111122223333');
  assert.equal(rows[1].time, timeLabel(epoch));
  assert.equal(rows[1].prompt, fmtCount(73000));
  for (const row of rows) {
    assert.equal(row.finish, 'engine lost');
    assert.equal(row.finishVariant, 'danger');
    assert.equal(row.cached, EM_DASH);
    assert.equal(row.output, EM_DASH);
    assert.equal(row.prefillTokS, EM_DASH);
    assert.equal(row.decodeTokS, EM_DASH);
    assert.equal(row.wall, EM_DASH);
    assert.equal(row.errorClass, EM_DASH);
  }
});

test('lostRows: null/absent/non-array events → []; non-object events filtered', () => {
  assert.deepEqual(lostRows(null), []);
  assert.deepEqual(lostRows(undefined), []);
  assert.deepEqual(lostRows({ total: 1 }), []);
  assert.deepEqual(lostRows({ events: 'nope' }), []);
  assert.deepEqual(lostRows({ events: [null, 'x', 42] }), []);
  const rows = lostRows({ events: [null, { id: 'chatcmpl-zzz999', at: 1, prompt_tokens: 5 }] });
  assert.equal(rows.length, 1);
  assert.equal(rows[0].idShort, 'zzz999');
});

test('lostRows: filterRequests/searchRequests keep engine_lost rows by raw key', () => {
  const lost = { total: 1, events: [{ id: 'chatcmpl-deadbeefcafe', at: 1766419200, prompt_tokens: 10 }] };
  const rows = lostRows(lost);
  assert.equal(filterRequests(rows, 'engine_lost').length, 1);
  assert.equal(filterRequests(rows, 'stop').length, 0);
  assert.equal(searchRequests(rows, 'DEADBEEF').length, 1);
});

// --- stats table rows ---

test('statsRow: all cells — when n === 0; n shown as integer', () => {
  const empty = statsRow({ mean: 0.0, n: 0 });
  assert.deepEqual(empty.cells, [EM_DASH, EM_DASH, EM_DASH, EM_DASH, EM_DASH, '0']);
  const row = statsRow({ mean: 2.345, median: 1.0, p95: 3.0, min: 0.5, max: 4.0, n: 12 }, 2);
  assert.deepEqual(row.cells, ['2.35', '1.00', '3.00', '0.50', '4.00', '12']);
});

// --- request table ---

test('mapRequestRow: short id = first 12 after stripping chatcmpl-, title = full id', () => {
  const row = mapRequestRow(sampleSnapshot().requests[0]);
  assert.equal(row.idShort, 'aaaaaaaaaaaa');
  assert.equal(row.idFull, 'chatcmpl-aaaaaaaaaaaaaaaaaaaaaaaa');
  assert.equal(row.finish, 'stop');
  assert.equal(row.finishVariant, 'success');
  assert.equal(row.errorClass, EM_DASH);
  assert.equal(row.errorText, null);
});

test('mapRequestRow: error row exposes error_class + sr-only text', () => {
  const row = mapRequestRow({
    id: 'cmpl-bbbbbbbbbbbbbbbbbbbbbbbb', time: 1766419201.5, duration_s: 0.8,
    finish: 'error', error_class: 'RuntimeError'
  });
  assert.equal(row.finishVariant, 'danger');
  assert.equal(row.errorClass, 'RuntimeError');
  assert.equal(row.errorText, '(request failed with RuntimeError)');
});

test('mapRequestRow: numeric cells are — for missing values, never 0', () => {
  const row = mapRequestRow({ id: 'x', time: null, finish: null });
  assert.equal(row.prompt, EM_DASH);
  assert.equal(row.cached, EM_DASH);
  assert.equal(row.output, EM_DASH);
  assert.equal(row.prefillTokS, EM_DASH);
  assert.equal(row.decodeTokS, EM_DASH);
  assert.equal(row.wall, EM_DASH);
});

test('filterRequests + searchRequests: finish select, case-insensitive id substring', () => {
  const reqs = [
    { id: 'chatcmpl-aaaa1111', finish: 'stop' },
    { id: 'chatcmpl-bbbb2222', finish: 'error' },
    { id: 'chatcmpl-cccc3333', finish: 'stop' }
  ];
  assert.equal(filterRequests(reqs, 'all').length, 3);
  assert.equal(filterRequests(reqs, 'stop').length, 2);
  assert.equal(filterRequests(reqs, 'error')[0].id, 'chatcmpl-bbbb2222');
  assert.equal(searchRequests(reqs, 'BBB222').length, 1);
  assert.equal(searchRequests(reqs, '').length, 3);
});

test('empty messages: connecting / no rows / filtered-empty', () => {
  assert.equal(PLACEHOLDER_ROW_MESSAGES.connecting, 'Waiting for the first snapshot…');
  assert.equal(PLACEHOLDER_ROW_MESSAGES.noRows, 'No requests yet — rows appear as completions finish.');
  assert.equal(PLACEHOLDER_ROW_MESSAGES.filteredEmpty, 'No matching requests.');
});

// --- progressbar a11y (PLAN §7, PM decision 2) ---

test('progressbarAttrs: connecting/idle/prefill/decode per PLAN §7', () => {
  assert.deepEqual(progressbarAttrs(null),
    { min: '0', max: '100', now: '0', label: 'connecting', valuetext: null });
  assert.deepEqual(progressbarAttrs({ state: 'idle', phase: null }),
    { min: '0', max: '100', now: '0', label: 'idle 0%', valuetext: null });
  const pre = progressbarAttrs(
    { state: 'prefill', phase: 'prefill', prompt_processed: 512, prompt_total: 2048, tok_s: 426.67 });
  assert.equal(pre.now, '25');
  assert.equal(pre.label, 'prefill 25%, 426.7 tok/s');
  const preUnknown = progressbarAttrs(
    { state: 'prefill', phase: 'prefill', prompt_processed: 5, prompt_total: 0, tok_s: null });
  assert.equal(preUnknown.now, '0');
  assert.equal(preUnknown.label, 'prefill —%, — tok/s');
  const dec = progressbarAttrs(
    { state: 'decode', phase: 'writing', output_pieces: 37 });
  assert.equal(dec.now, null, 'decode omits aria-valuenow (indeterminate)');
  assert.equal(dec.label, 'writing, 37 pieces, percentage unavailable');
  assert.equal(dec.valuetext, 'writing, 37 pieces, percentage unavailable');
});

test('progressbarAttrs: neutral phase label when engine not ready, existing behaviour otherwise', () => {
  assert.deepEqual(progressbarAttrs(null, 'restarting'),
    { min: '0', max: '100', now: null, label: 'Restarting', valuetext: 'Restarting' });
  assert.deepEqual(progressbarAttrs({ state: 'idle', busy: false }, 'failed'),
    { min: '0', max: '100', now: null, label: 'Failed', valuetext: 'Failed' });
  assert.deepEqual(progressbarAttrs(null, null),
    { min: '0', max: '100', now: '0', label: 'connecting', valuetext: null });
  assert.deepEqual(progressbarAttrs({ state: 'idle', busy: false }, 'ready'),
    { min: '0', max: '100', now: '0', label: 'idle 0%', valuetext: null });
  const pre = progressbarAttrs(
    { state: 'prefill', phase: 'prefill', busy: true, prompt_processed: 512, prompt_total: 2048, tok_s: 426.67 }, 'ready');
  assert.equal(pre.now, '25');
  assert.equal(pre.label, 'prefill 25%, 426.7 tok/s');
  // unknown engine_state → existing behaviour
  assert.deepEqual(progressbarAttrs(null, 'weird'),
    { min: '0', max: '100', now: '0', label: 'connecting', valuetext: null });
  // busy prefill is not overridden by a non-ready engine state
  const busy = progressbarAttrs(
    { state: 'prefill', phase: 'prefill', busy: true, prompt_processed: 512, prompt_total: 2048, tok_s: 426.67 }, 'restarting');
  assert.equal(busy.now, '25');
  assert.equal(busy.label, 'prefill 25%, 426.7 tok/s');
});

test('phaseLabel: whitelist map only', () => {
  assert.equal(phaseLabel('thinking'), 'thinking');
  assert.equal(phaseLabel('writing'), 'writing');
  assert.equal(phaseLabel('tool_call'), 'tool call');
  assert.equal(phaseLabel('<script>'), EM_DASH);
});

// --- tween ---

test('tweenDuration: min(1600, 0.8 × interval), interval clamped 100–2000', () => {
  assert.equal(tweenDuration(1000), 800);
  assert.equal(tweenDuration(50), 80);
  assert.equal(tweenDuration(3000), 1600);
  assert.equal(tweenDuration(null), 1600);
});

// --- transport labels ---

test('TRANSPORT_LABELS whitelist', () => {
  assert.deepEqual(TRANSPORT_LABELS, {
    connecting: 'Connecting…', polling: 'Polling (2 s)',
    stale: 'Stale — retrying', offline: 'Offline', live: 'Live (SSE)'
  });
});

// --- negative assertions: forbidden fields never read by mapping code ---

test('derive.js never references forbidden cache/park fields', () => {
  const src = readFileSync(new URL('../src/lib/derive.js', import.meta.url), 'utf8');
  for (const forbidden of ['cache_session', 'cache_cause', 'cache_key', 'conversation_id', 'park']) {
    assert.ok(!src.includes(forbidden), `derive.js must not reference ${forbidden}`);
  }
});

test('no source file reads forbidden fields (derive.js + live.js + prefs.js)', () => {
  for (const file of ['derive.js', 'live.js', 'prefs.js']) {
    const src = readFileSync(new URL(`../src/lib/${file}`, import.meta.url), 'utf8');
    for (const forbidden of ['cache_session', 'cache_cause', 'cache_key', 'conversation_id']) {
      assert.ok(!src.includes(forbidden), `${file} must not reference ${forbidden}`);
    }
  }
});

test('sample snapshot maps cleanly', () => {
  const s = sampleSnapshot();
  assert.equal(agg(s.stats.wall_s, 'mean', 2), '2.35');
  assert.equal(fmtCount(s.totals.prompt_tokens + s.totals.output_tokens), '2.1Kio');
});

test('ramInfo: kB → GiB (1 decimal) / MiB (int), percent 1 decimal', () => {
  assert.deepEqual(
    ramInfo({ total_kb: 16384000, available_kb: 4194304, process_rss_kb: 12345 }),
    // HF16: ramInfo gained the `engine` key (Option B); expected shape updated.
    { available: '4.0 GiB', percent: '25.6%', total: '15.6 GiB', process: '12 MiB', engine: EM_DASH });
  assert.deepEqual(ramInfo(null),
    { available: EM_DASH, percent: EM_DASH, total: EM_DASH, process: EM_DASH, engine: EM_DASH });
  assert.deepEqual(ramInfo(undefined),
    { available: EM_DASH, percent: EM_DASH, total: EM_DASH, process: EM_DASH, engine: EM_DASH });
  assert.deepEqual(ramInfo({}),
    { available: EM_DASH, percent: EM_DASH, total: EM_DASH, process: EM_DASH, engine: EM_DASH });
  assert.equal(ramInfo({ total_kb: 0, available_kb: 0, process_rss_kb: null }).percent, EM_DASH);
  assert.equal(ramInfo({ total_kb: 1048576, available_kb: null, process_rss_kb: null }).process, EM_DASH);
  assert.equal(ramInfo({ total_kb: NaN, available_kb: Infinity, process_rss_kb: 'x' }).total, EM_DASH);
});

// HF16 Option B: engine child VmRSS (snapshot.system.engine_rss_kb).
test('ramInfo: engine_rss_kb maps to engine MiB, absent → EM_DASH', () => {
  assert.equal(ramInfo({ engine_rss_kb: 204800 }).engine, '200 MiB');
  assert.equal(ramInfo({ engine_rss_kb: 12345 }).engine, '12 MiB');
  assert.equal(ramInfo({ engine_rss_kb: null }).engine, EM_DASH);
  assert.equal(ramInfo(null).engine, EM_DASH);
  assert.equal(ramInfo({ engine_rss_kb: 'x' }).engine, EM_DASH);
  // Existing keys unchanged.
  assert.equal(ramInfo({ process_rss_kb: 12345 }).process, '12 MiB');
});

test('updateBadge: available → warning, up-to-date → success, unknown → secondary', () => {
  assert.deepEqual(updateBadge({ available: true, latest: 'abc', checked_at: 1 }),
    { variant: 'warning', label: 'update available' });
  assert.deepEqual(updateBadge({ available: false, latest: 'abc', checked_at: 1 }),
    { variant: 'success', label: 'up to date' });
  assert.deepEqual(updateBadge({ available: null, latest: null, checked_at: null }),
    { variant: 'secondary', label: 'unknown' });
  assert.deepEqual(updateBadge(null), { variant: 'secondary', label: 'unknown' });
  assert.deepEqual(updateBadge(undefined), { variant: 'secondary', label: 'unknown' });
  assert.deepEqual(updateBadge({}), { variant: 'secondary', label: 'unknown' });
  assert.deepEqual(updateBadge({ available: 'yes' }), { variant: 'secondary', label: 'unknown' });
});

test('infoValue: non-empty strings pass through, everything else → —', () => {
  assert.equal(infoValue('0.1.4'), '0.1.4');
  assert.equal(infoValue('production'), 'production');
  assert.equal(infoValue(''), EM_DASH);
  assert.equal(infoValue(null), EM_DASH);
  assert.equal(infoValue(undefined), EM_DASH);
  assert.equal(infoValue(42), EM_DASH);
});

test('backendsView: full payload maps rows, badge from updateBadge, activeIndex', () => {
  const info = { backends: [
    { name: 'muse', engine: 'MuseGlimmer15/RX7900XTX', gem: 'citri-museglimmer15-rx7900xtx',
      installed: '0.4.1', active: false, updates: { available: false, latest: '0.4.1', checked_at: 1 } },
    { name: 'qwen4', engine: 'Qwen4/RX7900XTX', gem: 'citri-qwen4-rx7900xtx',
      installed: '0.1.4', active: true, updates: { available: true, latest: '0.1.5', checked_at: 1 } }
  ] };
  assert.deepEqual(backendsView(info), {
    rows: [
      { name: 'muse', engine: 'MuseGlimmer15/RX7900XTX', gem: 'citri-museglimmer15-rx7900xtx',
        installed: '0.4.1', latest: '0.4.1', active: false, variant: 'success', updateLabel: 'up to date' },
      { name: 'qwen4', engine: 'Qwen4/RX7900XTX', gem: 'citri-qwen4-rx7900xtx',
        installed: '0.1.4', latest: '0.1.5', active: true, variant: 'warning', updateLabel: 'update available' }
    ],
    activeIndex: 1
  });
});

test('backendsView: no active row → activeIndex -1; updateBadge parity', () => {
  const { rows, activeIndex } = backendsView({ backends: [
    { name: 'a', updates: { available: true, latest: '2.0.0' } },
    { name: 'b', updates: { available: false, latest: '1.0.0' } },
    { name: 'c', updates: { available: null, latest: null } }
  ] });
  assert.equal(activeIndex, -1);
  assert.deepEqual(rows.map((r) => [r.variant, r.updateLabel]), [
    ['warning', 'update available'], ['success', 'up to date'], ['secondary', 'unknown']
  ]);
});

test('backendsView: missing/invalid fields → —; malformed update → unknown', () => {
  const { rows } = backendsView({ backends: [
    { name: 'x', engine: null, gem: '', installed: 42, updates: { latest: '' } },
    { name: 'y', updates: 'not-an-object' }
  ] });
  assert.deepEqual(rows[0], { name: 'x', engine: EM_DASH, gem: EM_DASH, installed: EM_DASH,
    latest: EM_DASH, active: false, variant: 'secondary', updateLabel: 'unknown' });
  assert.equal(rows[1].latest, EM_DASH);
  assert.equal(rows[1].variant, 'secondary');
});

test('backendsView: missing/malformed info → empty view, no throw', () => {
  for (const bad of [null, undefined, {}, { backends: null }, { backends: 'x' }, { backends: [] },
                    { backends: [null, { name: '' }, { name: 42 }, {}] }]) {
    assert.deepEqual(backendsView(bad), { rows: [], activeIndex: -1 });
  }
});

// --- hasUpdates (info-update-release Task C) --------------------------------

test('hasUpdates: true when any component reports available === true', () => {
  assert.equal(hasUpdates({ updates: { citri: { available: true } } }), true);
  assert.equal(hasUpdates({ updates: { dashboard: { available: true } } }), true);
  assert.equal(hasUpdates({ backends: [{ updates: { available: true } }] }), true);
  assert.equal(
    hasUpdates({ updates: { citri: { available: false }, dashboard: { available: false } },
                 backends: [{ updates: { available: false } }, { updates: { available: true } }] }),
    true
  );
});

test('hasUpdates: false for null, {}, missing updates, false/null/string available, malformed backends', () => {
  for (const bad of [null, undefined, {},
                     { updates: {} },
                     { updates: { citri: { available: false }, dashboard: { available: false } } },
                     { updates: { citri: { available: null }, dashboard: { available: null } } },
                     { updates: { citri: { available: 'true' } } },
                     { backends: null }, { backends: 'x' }, { backends: [null, {}, { updates: null }] },
                     { backends: [{ updates: { available: false } }, { updates: { available: 'true' } }] }]) {
    assert.equal(hasUpdates(bad), false, JSON.stringify(bad));
  }
});

// --- engine states / phases / transient (08-03, Q8.4) -----------------------

test('ENGINE_STATE_VARIANT: frozen whitelist of exactly six states, restarting warning', () => {
  assert.deepEqual(
    Object.keys(ENGINE_STATE_VARIANT).sort(),
    ['restarting', 'running', 'starting', 'stopped', 'stopping', 'unknown'].sort()
  );
  assert.equal(ENGINE_STATE_VARIANT.running, 'success');
  assert.equal(ENGINE_STATE_VARIANT.stopped, 'secondary');
  assert.equal(ENGINE_STATE_VARIANT.starting, 'warning');
  assert.equal(ENGINE_STATE_VARIANT.stopping, 'warning');
  assert.equal(ENGINE_STATE_VARIANT.restarting, 'warning');
  assert.equal(ENGINE_STATE_VARIANT.unknown, 'danger');
  assert.equal(Object.isFrozen(ENGINE_STATE_VARIANT), true);
});

test('ENGINE_PHASE_LABELS: frozen whitelist of exactly seven phases', () => {
  assert.deepEqual(ENGINE_PHASE_LABELS, {
    stopped: 'Stopped', stopping: 'Stopping', starting: 'Starting',
    waiting_ready: 'Waiting for readiness', restarting: 'Restarting',
    ready: 'Ready', failed: 'Failed'
  });
  assert.equal(Object.isFrozen(ENGINE_PHASE_LABELS), true);
});

test('enginePhaseLabel: whitelist only; unknown/undefined/toString/number → EM_DASH', () => {
  assert.equal(enginePhaseLabel('waiting_ready'), 'Waiting for readiness');
  assert.equal(enginePhaseLabel('ready'), 'Ready');
  assert.equal(enginePhaseLabel('bogus'), EM_DASH);
  assert.equal(enginePhaseLabel(undefined), EM_DASH);
  assert.equal(enginePhaseLabel('toString'), EM_DASH);
  assert.equal(enginePhaseLabel(42), EM_DASH);
});

test('ENGINE_STEP_LABELS: frozen whitelist of exactly ten steps', () => {
  assert.deepEqual(ENGINE_STEP_LABELS, {
    stopping: 'Stopping', terminating: 'Terminating', exited: 'Exited',
    restarting: 'Restarting', starting: 'Starting', spawning: 'Spawning',
    waiting_ready: 'Waiting for readiness', ready: 'Ready',
    stopped: 'Stopped', failed: 'Failed'
  });
  assert.equal(Object.isFrozen(ENGINE_STEP_LABELS), true);
});

test('stepLabel: whitelist only; unknown/undefined/toString/number → EM_DASH', () => {
  assert.equal(stepLabel('terminating'), 'Terminating');
  assert.equal(stepLabel('spawning'), 'Spawning');
  assert.equal(stepLabel('bogus'), EM_DASH);
  assert.equal(stepLabel(undefined), EM_DASH);
  assert.equal(stepLabel('toString'), EM_DASH);
  assert.equal(stepLabel(42), EM_DASH);
});

test('TRANSIENT_PHASES exact four; isTransientPhase true only for those', () => {
  assert.deepEqual([...TRANSIENT_PHASES], ['stopping', 'starting', 'waiting_ready', 'restarting']);
  assert.equal(Object.isFrozen(TRANSIENT_PHASES), true);
  for (const p of ['stopping', 'starting', 'waiting_ready', 'restarting']) {
    assert.equal(isTransientPhase(p), true, p);
  }
  for (const p of ['ready', 'stopped', 'failed', 'activating', undefined, null, 42, '']) {
    assert.equal(isTransientPhase(p), false, String(p));
  }
});

test('isTransient: phase wins over state; daemon activating alone is not transient', () => {
  for (const bad of [null, undefined, 'x', {}, [], [null], [{ backend: 'x' }]]) {
    assert.equal(isTransient(bad), false, JSON.stringify(bad));
  }
  assert.equal(isTransient([{ phase: 'waiting_ready' }]), true);
  assert.equal(isTransient([{ phase: 'restarting', state: 'active' }]), true);
  assert.equal(isTransient([{ state: 'activating' }]), false);
  assert.equal(isTransient([{ phase: 'ready', state: 'activating' }]), false);
  assert.equal(isTransient([{ phase: '', state: 'stopping' }]), true);
  assert.equal(isTransient([{ phase: 'ready' }, { phase: 'stopping' }]), true);
});

// --- update step/phase whitelists (09-03, R-42) -----------------------------

// Phase 17 (B8-S1): six steps — `unchanged` renders the local-compare skip.
test('UPDATE_STEP_LABELS: frozen whitelist of exactly six steps', () => {
  assert.deepEqual(UPDATE_STEP_LABELS, {
    fetching: 'Fetching', verifying: 'Verifying', installing: 'Installing',
    unchanged: 'Unchanged', ready: 'Ready', failed: 'Failed'
  });
  assert.equal(Object.isFrozen(UPDATE_STEP_LABELS), true);
});

test('updateStepLabel: whitelist only; unknown/undefined/toString/number → EM_DASH', () => {
  assert.equal(updateStepLabel('fetching'), 'Fetching');
  assert.equal(updateStepLabel('verifying'), 'Verifying');
  assert.equal(updateStepLabel('installing'), 'Installing');
  assert.equal(updateStepLabel('unchanged'), 'Unchanged');
  assert.equal(updateStepLabel('ready'), 'Ready');
  assert.equal(updateStepLabel('failed'), 'Failed');
  assert.equal(updateStepLabel('bogus'), EM_DASH);
  assert.equal(updateStepLabel(undefined), EM_DASH);
  assert.equal(updateStepLabel('toString'), EM_DASH);
  assert.equal(updateStepLabel(42), EM_DASH);
});

test('UPDATE_PHASE_LABELS: frozen whitelist of exactly three phases', () => {
  assert.deepEqual(UPDATE_PHASE_LABELS, {
    installing: 'Installing', failed: 'Failed', done: 'Complete'
  });
  assert.equal(Object.isFrozen(UPDATE_PHASE_LABELS), true);
});

test('updatePhaseLabel: whitelist only; unknown/undefined/toString/number → EM_DASH', () => {
  assert.equal(updatePhaseLabel('installing'), 'Installing');
  assert.equal(updatePhaseLabel('failed'), 'Failed');
  assert.equal(updatePhaseLabel('done'), 'Complete');
  assert.equal(updatePhaseLabel('bogus'), EM_DASH);
  assert.equal(updatePhaseLabel(undefined), EM_DASH);
  assert.equal(updatePhaseLabel('toString'), EM_DASH);
  assert.equal(updatePhaseLabel(42), EM_DASH);
});

// Phase 17 (B8-S4): the phase line disambiguates total duration from
// time-since-entering-the-phase; failed shows both.
test('updatePhaseSummary: phase label + total duration, failed disambiguates since-failure', () => {
  assert.equal(updatePhaseSummary({ phase: 'installing', duration: 130, phase_elapsed: 130 }),
    'Phase: Installing · 2m 10s');
  assert.equal(updatePhaseSummary({ phase: 'done', duration: 204, phase_elapsed: 5 }),
    'Phase: Complete · 3m 24s');
  assert.equal(updatePhaseSummary({ phase: 'failed', duration: 204, phase_elapsed: 62 }),
    'Phase: Failed · ran 3m 24s · failed 1m 2s ago');
  assert.equal(updatePhaseSummary({ phase: 'failed', phase_elapsed: 62 }),
    'Phase: Failed · failed 1m 2s ago');
  assert.equal(updatePhaseSummary({ phase: 'failed' }), 'Phase: Failed');
  assert.equal(updatePhaseSummary(null), '');
  assert.equal(updatePhaseSummary(undefined), '');
  assert.equal(updatePhaseSummary('nope'), '');
  // non-finite / negative durations render nothing extra (never fabricated)
  assert.equal(updatePhaseSummary({ phase: 'installing', duration: NaN, phase_elapsed: -5 }),
    'Phase: Installing');
});

test('engineState: Q8.4 precedence', () => {
  // 1. empty / non-array → unknown
  assert.equal(engineState({}), 'unknown');
  assert.equal(engineState({ backends: 'x' }), 'unknown');
  // 2. failed via state or phase → unknown
  assert.equal(engineState({ backends: [{ state: 'failed' }] }), 'unknown');
  assert.equal(engineState({ backends: [{ phase: 'failed' }] }), 'unknown');
  assert.equal(engineState({ backends: [{ state: 'failed', phase: 'ready' }] }), 'unknown');
  // 3/4. busy pendingKind outranks phases
  assert.equal(engineState({ backends: [{ phase: 'restarting' }], busy: true, pendingKind: 'start' }), 'starting');
  assert.equal(engineState({ backends: [{ phase: 'restarting' }], busy: true, pendingKind: 'stop' }), 'stopping');
  assert.equal(engineState({ backends: [{ phase: 'starting' }], busy: true, pendingKind: 'switch' }), 'stopping');
  // 5. restarting outranks activating/stopping
  assert.equal(engineState({ backends: [{ phase: 'restarting', state: 'activating' }] }), 'restarting');
  assert.equal(engineState({ backends: [{ phase: 'restarting' }, { phase: 'stopping' }] }), 'restarting');
  // 6. stopping visible without busy
  assert.equal(engineState({ backends: [{ phase: 'stopping' }] }), 'stopping');
  // 7. starting / waiting_ready / daemon activating → starting
  assert.equal(engineState({ backends: [{ phase: 'starting' }] }), 'starting');
  assert.equal(engineState({ backends: [{ phase: 'waiting_ready' }] }), 'starting');
  assert.equal(engineState({ backends: [{ state: 'activating' }] }), 'starting');
  // 8/9/10. active + reachable → running; active alone → starting; else stopped
  assert.equal(engineState({ backends: [{ active: true }], publisherReachable: true }), 'running');
  assert.equal(engineState({ backends: [{ state: 'active' }], publisherReachable: false }), 'starting');
  assert.equal(engineState({ backends: [{ state: 'inactive' }] }), 'stopped');
  // other busy kinds fall through to the phase rules
  assert.equal(engineState({ backends: [{ phase: 'restarting' }], busy: true, pendingKind: 'update' }), 'restarting');
});
