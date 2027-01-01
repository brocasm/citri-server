// Pure display mapping for the Citri dashboard (02-PLAN §6, UI-SPEC §3).
// Contract honesty: null/absent/non-finite renders as EM_DASH, never 0.
// Hook-only identity fields are never read here — see tests.

export const EM_DASH = '—';

export const PLACEHOLDER_ROW_MESSAGES = {
  connecting: 'Waiting for the first snapshot…',
  noRows: 'No requests yet — rows appear as completions finish.',
  filteredEmpty: 'No matching requests.'
};

// Whitelist maps only — never dynamic class names from server strings.
export const STATE_VARIANT = Object.freeze({
  idle: 'success', prefill: 'warning', decode: 'warning'
});

export const FINISH_VARIANT = Object.freeze({
  stop: 'success', error: 'danger', rejected: 'danger', disconnect: 'warning',
  engine_lost: 'danger'
});

export const FINISH_LABELS = Object.freeze({
  stop: 'stop', error: 'error', disconnect: 'disconnect',
  rejected: 'rejected', engine_lost: 'engine lost'
});

export const ENGINE_STATUS_LABELS = Object.freeze({
  restarted: 'Engine restarted'
});

export const TRANSPORT_LABELS = Object.freeze({
  connecting: 'Connecting…',
  polling: 'Polling (2 s)',
  stale: 'Stale — retrying',
  offline: 'Offline',
  live: 'Live (SSE)'
});

// --- engine controls (02-PLAN §3.6, W4-T2) ---------------------------------

// Whitelist maps only — never dynamic class names from daemon strings.
export const ENGINE_STATE_VARIANT = Object.freeze({
  running: 'success', stopped: 'secondary', starting: 'warning',
  stopping: 'warning', restarting: 'warning', unknown: 'danger'
});

// Supervisor fine phases — distinct from PHASE_LABELS/phaseLabel above, which
// are the live-panel prefill|thinking|writing|tool_call vocabulary.
export const ENGINE_PHASE_LABELS = Object.freeze({
  stopped: 'Stopped', stopping: 'Stopping', starting: 'Starting',
  waiting_ready: 'Waiting for readiness', restarting: 'Restarting',
  ready: 'Ready', failed: 'Failed'
});

export const ENGINE_STEP_LABELS = Object.freeze({
  stopping: 'Stopping', terminating: 'Terminating', exited: 'Exited',
  restarting: 'Restarting', starting: 'Starting', spawning: 'Spawning',
  waiting_ready: 'Waiting for readiness', ready: 'Ready',
  stopped: 'Stopped', failed: 'Failed'
});

const whitelistLabel = (map, key) =>
  typeof key === 'string' && Object.hasOwn(map, key) ? map[key] : EM_DASH;

export function enginePhaseLabel(phase) {
  return whitelistLabel(ENGINE_PHASE_LABELS, phase);
}

export function stepLabel(step) {
  return whitelistLabel(ENGINE_STEP_LABELS, step);
}

// Update progress (09-PLAN decision 4, Phase 17 B8-S1) — distinct from
// ENGINE_STEP_LABELS and from PHASE_LABELS (live prefill|thinking|writing|tool_call
// vocabulary). `unchanged` renders the local-compare skip (version + SHA identical).
export const UPDATE_STEP_LABELS = Object.freeze({
  fetching: 'Fetching', verifying: 'Verifying', installing: 'Installing',
  unchanged: 'Unchanged', ready: 'Ready', failed: 'Failed'
});

export const UPDATE_PHASE_LABELS = Object.freeze({
  installing: 'Installing', failed: 'Failed', done: 'Complete'
});

export function updateStepLabel(step) {
  return whitelistLabel(UPDATE_STEP_LABELS, step);
}

export function updatePhaseLabel(phase) {
  return whitelistLabel(UPDATE_PHASE_LABELS, phase);
}

// Phase 17 (B8-S4): unambiguous phase line. `duration` is the total update
// duration (seconds since start); `phase_elapsed` is time since entering the
// current phase. A failed phase shows both, labelled — the old bare
// "Phase: Failed · <elapsed>" read as the update duration (Gitea #27).
export function updatePhaseSummary(update) {
  if (!update || typeof update !== 'object') return '';
  const label = updatePhaseLabel(update.phase);
  const total = Number.isFinite(update.duration) && update.duration >= 0 ? fmtUptime(update.duration) : null;
  const since = Number.isFinite(update.phase_elapsed) && update.phase_elapsed >= 0 ? fmtUptime(update.phase_elapsed) : null;
  if (update.phase === 'failed') {
    const parts = [];
    if (total) parts.push(`ran ${total}`);
    if (since) parts.push(`failed ${since} ago`);
    return parts.length ? `Phase: ${label} · ${parts.join(' · ')}` : `Phase: ${label}`;
  }
  if (total) return `Phase: ${label} · ${total}`;
  if (since) return `Phase: ${label} · ${since}`;
  return `Phase: ${label}`;
}

export const TRANSIENT_PHASES = Object.freeze(['stopping', 'starting', 'waiting_ready', 'restarting']);

export function isTransientPhase(phase) {
  return TRANSIENT_PHASES.includes(phase);
}

export function isTransient(backends) {
  if (!Array.isArray(backends)) return false;
  return backends.some((b) => {
    if (!b) return false;
    // phase wins when a non-empty string; daemon 'activating' alone is not transient.
    const value = typeof b.phase === 'string' && b.phase.length > 0 ? b.phase : b.state;
    return isTransientPhase(value);
  });
}

// Precedence Q8.4 (exact order): no entries → unknown; any failed (state or
// phase) → unknown; busy+start → starting; busy+(stop|switch) → stopping;
// any phase restarting → restarting; any phase stopping → stopping; any phase
// starting/waiting_ready or state activating → starting; active &&
// publisherReachable → running; active → starting; else stopped.
export function engineState({ backends = [], busy = false, pendingKind = null, publisherReachable = false } = {}) {
  const list = Array.isArray(backends) ? backends : [];
  if (list.length === 0) return 'unknown'; // daemon down / no status data
  if (list.some((b) => b && (b.state === 'failed' || b.phase === 'failed'))) return 'unknown';
  if (busy && pendingKind === 'start') return 'starting';
  if (busy && (pendingKind === 'stop' || pendingKind === 'switch')) return 'stopping';
  if (list.some((b) => b && b.phase === 'restarting')) return 'restarting';
  if (list.some((b) => b && b.phase === 'stopping')) return 'stopping';
  if (list.some((b) => b && (b.phase === 'starting' || b.phase === 'waiting_ready' || b.state === 'activating'))) {
    return 'starting';
  }
  const active = list.find((b) => b && (b.active === true || b.state === 'active'));
  if (active && publisherReachable) return 'running';
  if (active) return 'starting'; // active but the engine is not reachable yet
  return 'stopped';
}

// Snapshot engine.model → backend hint (whitelist; matches the fixed selector).
const MODEL_BACKEND_HINTS = Object.freeze({
  qwen4: ['qwen4', 'qwen'],
  muse: ['museglimmer', 'glimmer']
});

// First active backend; else snapshot model match; else null.
export function currentBackend({ backends = [], engine = null } = {}) {
  const list = Array.isArray(backends) ? backends : [];
  const active = list.find((b) => b && (b.active === true || b.state === 'active'));
  if (active && typeof active.backend === 'string' && active.backend.length > 0) return active.backend;
  const model = engine && typeof engine.model === 'string' ? engine.model.toLowerCase() : '';
  if (!model) return null;
  for (const [backend, hints] of Object.entries(MODEL_BACKEND_HINTS)) {
    if (hints.some((hint) => model.includes(hint))) return backend;
  }
  return null;
}

const PHASE_LABELS = Object.freeze({
  prefill: 'prefill', thinking: 'thinking', writing: 'writing', tool_call: 'tool call'
});

const isNum = (v) => typeof v === 'number' && Number.isFinite(v);

export function fmt(n, d = 0) {
  if (!isNum(n)) return EM_DASH;
  return d === 0 ? String(Math.trunc(n)) : n.toFixed(d);
}

export function fmtInt(n) {
  if (!isNum(n) || !Number.isInteger(n) || n < 0 || n > Number.MAX_SAFE_INTEGER) return EM_DASH;
  return n.toLocaleString('en-US');
}

export function fmtCount(n) {
  if (!isNum(n) || n < 0) return EM_DASH;
  // HF19 (R-30): French abbreviations, base 10 (Mi/Bi are strictly binary —
  // noted once, PO chose common French usage).
  if (n >= 1e12) return `${(n / 1e12).toFixed(1)}Tio`;
  if (n >= 1e9) return `${(n / 1e9).toFixed(1)}Bio`;
  if (n >= 1e6) return `${(n / 1e6).toFixed(1)}Mio`;
  if (n >= 1e3) return `${(n / 1e3).toFixed(1)}Kio`;
  return String(Math.trunc(n));
}

// UI-SPEC §3: tok/s 1 decimal, seconds 2 decimals.
export function agg(stats, key, decimals = 1) {
  if (!stats || !(stats.n > 0)) return EM_DASH;
  return fmt(stats[key], decimals);
}

// Stale-banner age: short seconds since the last snapshot; — when unknown.
export function fmtAge(seconds) {
  if (!isNum(seconds) || seconds < 0) return EM_DASH;
  return `${Math.floor(seconds)}s`;
}

// WIP idle line: one muted row replacing the empty prefill/decode counters.
export function idleLine(lastDurationS, ageSec = null) {
  const last = isNum(lastDurationS) ? `${lastDurationS.toFixed(2)} s` : EM_DASH;
  return `Idle — last run ${last}${isNum(ageSec) ? ` · ${fmtAge(ageSec)} ago` : ''}`;
}

export function timeLabel(epochSeconds) {
  if (!isNum(epochSeconds)) return EM_DASH;
  const d = new Date(epochSeconds * 1000);
  const p = (x) => String(x).padStart(2, '0');
  return `${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`;
}

// HF15: engine uptime from seconds since start (consumer-derived).
export function fmtUptime(seconds) {
  if (!isNum(seconds) || seconds < 0) return EM_DASH;
  const s = Math.floor(seconds);
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m ${s % 60}s`;
  const h = Math.floor(m / 60);
  if (h < 24) return `${h}h ${m % 60}m`;
  return `${Math.floor(h / 24)}d ${h % 24}h`;
}

// --- info tab (snapshot.info) ----------------------------------------------

// Update status → badge variant/label. unknown (nil) renders secondary —
// never fabricated as "up to date".
export const UPDATE_VARIANT = Object.freeze({
  available: 'warning', current: 'success', unknown: 'secondary'
});

export function updateBadge(update) {
  const available = update ? update.available : null;
  if (available === true) return { variant: 'warning', label: 'update available' };
  if (available === false) return { variant: 'success', label: 'up to date' };
  return { variant: 'secondary', label: 'unknown' };
}

export function infoValue(value) {
  return typeof value === 'string' && value.length > 0 ? value : EM_DASH;
}
// True when any component reports an available update (boolean true only).
export function hasUpdates(info) {
  if (!info || typeof info !== 'object') return false;
  const u = info.updates && typeof info.updates === 'object' ? info.updates : {};
  if ((u.citri && u.citri.available === true) || (u.dashboard && u.dashboard.available === true)) return true;
  const list = Array.isArray(info.backends) ? info.backends : [];
  return list.some((b) => b && b.updates && b.updates.available === true);
}

// snapshot.info.backends -> table rows + active index. Missing/malformed ->
// empty view (no throw, no fabrication). Badge variant comes only from
// updateBadge (whitelist).
export function backendsView(info) {
  const list = info && Array.isArray(info.backends) ? info.backends : [];
  const rows = [];
  for (const b of list) {
    if (!b || typeof b.name !== 'string' || b.name.length === 0) continue;
    const badge = updateBadge(b.updates);
    const latest = b.updates && typeof b.updates.latest === 'string' && b.updates.latest.length > 0
      ? b.updates.latest : EM_DASH;
    rows.push({
      name: b.name,
      engine: infoValue(b.engine),
      gem: infoValue(b.gem),
      installed: infoValue(b.installed),
      latest,
      active: b.active === true,
      variant: badge.variant,
      updateLabel: badge.label
    });
  }
  return { rows, activeIndex: rows.findIndex((r) => r.active) };
}

export function finishVariant(finish) {
  return Object.hasOwn(FINISH_VARIANT, finish) ? FINISH_VARIANT[finish] : 'secondary';
}

export function finishLabel(finish) {
  return whitelistLabel(FINISH_LABELS, finish);
}

export function phaseLabel(phase) {
  return PHASE_LABELS[phase] || EM_DASH;
}

// HF12: single source of truth for the work-in-progress badge — the header
// and the WIP card both render these, so they can never diverge.
export function phaseBadge(live) {
  if (!live) return EM_DASH;
  if (!live.busy) return 'idle';
  const label = phaseLabel(live.phase);
  return label === EM_DASH ? phaseLabel(live.state) : label;
}

export function phaseVariant(live) {
  if (!live) return 'secondary';
  return live.busy ? 'warning' : 'success';
}

// Engine-loss status (10-03 §D): a non-ready engine_state wins, then a
// positive lost.total; otherwise the phase badge is delegated unchanged.
export function engineStatus(snapshot) {
  const state = snapshot?.engine_state;
  if (typeof state === 'string' && state.length > 0 && state !== 'ready') {
    const label = enginePhaseLabel(state);
    if (label !== EM_DASH) {
      return { label, variant: (state === 'failed' || state === 'stopped') ? 'danger' : 'warning', active: true };
    }
  }
  if (isNum(snapshot?.lost?.total) && snapshot.lost.total > 0) {
    return { label: whitelistLabel(ENGINE_STATUS_LABELS, 'restarted'), variant: 'warning', active: true };
  }
  const live = snapshot?.live ?? null;
  return { label: phaseBadge(live), variant: phaseVariant(live), active: false };
}

// --- live rows -------------------------------------------------------------

// Prefill: "n / d tokens", pct rounded, — when total ≤ 0/absent.
const num = (v) => (v === null || !isNum(v) ? EM_DASH : v.toLocaleString('en-US'));

export function prefillInfo(live) {
  const processed = live && isNum(live.prompt_processed) ? live.prompt_processed : null;
  const total = live && isNum(live.prompt_total) ? live.prompt_total : null;
  const known = processed !== null && total !== null && total > 0;
  return {
    text: `${num(processed)} / ${num(total)} tokens`,
    pct: known ? Math.round((100 * processed) / total) : null
  };
}

// WIP card: elapsed in any busy state (prefill and decode), ETA prefill-only;
// — otherwise (no fabrication). tok_s stays null during decode by design.
export function prefillTiming(live) {
  if (!live || !live.busy) return { elapsed: EM_DASH, eta: EM_DASH };
  const elapsed = isNum(live.elapsed_s) ? `${fmt(live.elapsed_s, 1)} s` : EM_DASH;
  const tokS = live.tok_s;
  const remaining = live.state === 'prefill'
    && isNum(live.prompt_total) && isNum(live.prompt_processed)
    ? live.prompt_total - live.prompt_processed
    : null;
  const eta = isNum(tokS) && tokS > 0 && remaining !== null && remaining > 0
    ? `ETA ${fmt(remaining / tokS, 1)} s`
    : EM_DASH;
  return { elapsed, eta };
}

// Anchor for client-side ticking of elapsed between SSE snapshots:
// { base: elapsed_s, at: wall-ms } when busy with finite elapsed_s, else
// null (no fabrication — caller renders EM_DASH). Pure: caller passes Date.now()
// in; no clock dependency inside the mapping.
export function elapsedAnchor(live) {
  if (!live || !live.busy || !isNum(live.elapsed_s)) return null;
  return { base: live.elapsed_s, at: Date.now() };
}

// Decode: pieces; % always —; tok_s null during decode → —. The decode counter
// counts output pieces, not tokens (Phase 13: output_pieces is never presented
// as a token count).
export function decodeInfo(live) {
  const pieces = live && isNum(live.output_pieces) ? live.output_pieces : null;
  const tokS = live && isNum(live.tok_s) ? live.tok_s.toFixed(1) : EM_DASH;
  const label = live ? phaseLabel(live.phase) : EM_DASH;
  return {
    text: `${pieces === null ? EM_DASH : pieces} pieces / ${EM_DASH}`,
    pct: null,
    tok_s: tokS,
    aria: `${label}, ${pieces === null ? EM_DASH : pieces} pieces, percentage unavailable`
  };
}

export function contextInfo(live, engine) {
  const tokens = live && isNum(live.prompt_tokens) ? live.prompt_tokens : null;
  const max = engine && isNum(engine.max_context) && engine.max_context > 0 ? engine.max_context : null;
  return `${tokens === null ? EM_DASH : fmtInt(tokens)} / ${max === null ? EM_DASH : fmtInt(max)}`;
}

export function pct(numerator, denominator) {
  if (!isNum(numerator) || !isNum(denominator) || denominator <= 0) return EM_DASH;
  return `${((100 * numerator) / denominator).toFixed(1)}%`;
}

// --- totals / drafts / finish counts --------------------------------------

export function totalsView(totals) {
  const prompt = totals && isNum(totals.prompt_tokens) ? totals.prompt_tokens : null;
  const cached = totals && isNum(totals.cached_tokens) ? totals.cached_tokens : null;
  const output = totals && isNum(totals.output_tokens) ? totals.output_tokens : null;
  const total = prompt === null && output === null ? null : (prompt || 0) + (output || 0);
  return {
    total: fmtCount(total),
    // HF19: abbreviations like `total`; contextInfo keeps fmtInt (exact digits).
    prefilled: prompt === null ? EM_DASH : fmtCount(Math.max(0, prompt - (cached || 0))),
    cached: cached === null ? EM_DASH : fmtCount(cached),
    decoded: output === null ? EM_DASH : fmtCount(output),
    cacheUsage: pct(cached, prompt)
  };
}

export function isColdRow(request) {
  return !!request && isNum(request.cached_tokens) && request.cached_tokens === 0;
}

// Draft acceptance as a single value (acceptance %), matching Cold's single-value display.
export function draftsView(totals) {
  const accepted = totals && isNum(totals.drafts_accepted) ? totals.drafts_accepted : null;
  const offered = totals && isNum(totals.drafts_offered) ? totals.drafts_offered : null;
  if (offered !== null && offered > 0 && accepted !== null) {
    return `${Math.round((100 * accepted) / offered)}%`;
  }
  return EM_DASH;
}

// finish_counts missing keys → 0 (the one sanctioned zero default).
export function finishCounts(counts, lost) {
  const get = (k) => (counts && isNum(counts[k]) ? counts[k] : 0);
  return {
    stop: get('stop'), error: get('error'), disconnect: get('disconnect'),
    rejected: get('rejected'), engine_lost: (lost && isNum(lost.total)) ? lost.total : 0
  };
}

// --- system RAM (snapshot.system; kB from /proc/meminfo + RSS) ------------

const KB_PER_GIB = 1_048_576;

export function ramInfo(system) {
  const total = system && isNum(system.total_kb) ? system.total_kb : null;
  const available = system && isNum(system.available_kb) ? system.available_kb : null;
  const process = system && isNum(system.process_rss_kb) ? system.process_rss_kb : null;
  const engine = system && isNum(system.engine_rss_kb) ? system.engine_rss_kb : null;
  return {
    available: available === null ? EM_DASH : `${fmt(available / KB_PER_GIB, 1)} GiB`,
    percent: pct(available, total),
    total: total === null ? EM_DASH : `${fmt(total / KB_PER_GIB, 1)} GiB`,
    process: process === null ? EM_DASH : `${fmt(process / 1024)} MiB`,
    // HF16 Option B: engine child VmRSS; absent/invalid → EM_DASH.
    engine: engine === null ? EM_DASH : `${fmt(engine / 1024)} MiB`
  };
}

// --- stats distribution rows ----------------------------------------------

const STAT_KEYS = ['mean', 'median', 'p95', 'min', 'max'];

export function statsRow(stat, decimals = 1) {
  const n = stat && isNum(stat.n) ? stat.n : 0;
  const cells = STAT_KEYS.map((k) => (n > 0 ? fmt(stat[k], decimals) : EM_DASH));
  return { cells: [...cells, String(n)] };
}

// --- request table ----------------------------------------------------------

export const LOOP_GUARD_LABEL = 'loop guarded';

export function mapRequestRow(request) {
  const id = typeof request.id === 'string' ? request.id : '';
  const short = id.startsWith('chatcmpl-') ? id.slice('chatcmpl-'.length, 'chatcmpl-'.length + 12) : id.slice(0, 12);
  const errorClass = typeof request.error_class === 'string' && request.error_class.length > 0
    ? request.error_class : null;
  return {
    id,
    idShort: short || EM_DASH,
    idFull: id || EM_DASH,
    time: timeLabel(request.time),
    finish: finishLabel(request.finish),
    finishVariant: finishVariant(request.finish),
    // HF19: abbreviations in the request table (PO arbitrage).
    prompt: fmtCount(request.prompt_tokens),
    cached: fmtCount(request.cached_tokens),
    output: fmtCount(request.output_tokens),
    prefillTokS: fmt(request.prefill_tok_s, 1),
    decodeTokS: fmt(request.decode_tok_s, 1),
    wall: fmt(request.duration_s, 2),
    errorClass: errorClass || EM_DASH,
    errorText: errorClass ? `(request failed with ${errorClass})` : null,
    cold: isColdRow(request),
    loopGuarded: request.loop_guarded === true
  };
}

export function filterRequests(requests, finish) {
  if (!finish || finish === 'all') return requests;
  const label = finishLabel(finish);
  return requests.filter((r) => r.finish === finish || (label !== EM_DASH && r.finish === label));
}

export function searchRequests(requests, query) {
  const q = (query || '').trim().toLowerCase();
  if (!q) return requests;
  return requests.filter((r) => typeof r.id === 'string' && r.id.toLowerCase().includes(q));
}

// --- progressbar a11y (PLAN §7; decode omits aria-valuenow: indeterminate) -

export function progressbarAttrs(live, engineState = null) {
  const base = { min: '0', max: '100', now: null, label: EM_DASH, valuetext: null };
  if ((!live || !live.busy) && typeof engineState === 'string' && engineState !== 'ready'
      && enginePhaseLabel(engineState) !== EM_DASH) {
    const label = enginePhaseLabel(engineState);
    return { ...base, now: null, label, valuetext: label };
  }
  if (!live) return { ...base, now: '0', label: 'connecting' };
  if (live.state === 'decode') {
    const dec = decodeInfo(live);
    return { ...base, now: null, label: dec.aria, valuetext: dec.aria };
  }
  if (live.state === 'prefill') {
    const pre = prefillInfo(live);
    const tokS = isNum(live.tok_s) ? live.tok_s.toFixed(1) : EM_DASH;
    const pctText = pre.pct === null ? EM_DASH : String(pre.pct);
    return { ...base, now: pre.pct === null ? '0' : String(pre.pct), label: `prefill ${pctText}%, ${tokS} tok/s` };
  }
  return { ...base, now: '0', label: 'idle 0%' };
}

// Lost-request rows: same shape as mapRequestRow (10-03 §D), newest first,
// unknown fields → EM_DASH via mapRequestRow, never 0.
export function lostRows(lost) {
  const events = Array.isArray(lost?.events) ? lost.events : [];
  return events.slice().reverse()
    .filter((e) => e !== null && typeof e === 'object')
    .map((e) => mapRequestRow({ id: e.id, time: e.at, finish: 'engine_lost', prompt_tokens: e.prompt_tokens }));
}

// --- tween ------------------------------------------------------------------

// rAF ease-out cubic target: min(1600, 0.8 × observed interval), interval
// clamped 100–2000 ms; default 2000 before a second snapshot.
export function tweenDuration(intervalMs) {
  if (!isNum(intervalMs)) return 1600;
  const clamped = Math.min(2000, Math.max(100, intervalMs));
  return Math.min(1600, 0.8 * clamped);
}
