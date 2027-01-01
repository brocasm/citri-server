<script>
  import Citron from './Citron.svelte';
  import Counter from './Counter.svelte';
  import {
    EM_DASH, LOOP_GUARD_LABEL, TRANSPORT_LABELS, agg, contextInfo, decodeInfo, draftsView, elapsedAnchor,
    engineStatus, finishCounts, fmt, fmtAge, fmtInt, idleLine, isColdRow, phaseBadge, phaseLabel, phaseVariant, prefillInfo, prefillTiming, progressbarAttrs,
    ramInfo, timeLabel, totalsView, tweenDuration
  } from '#lib/derive.js';

  let { snapshot = null, status = 'connecting', intervalMs = 2000, queued = null } = $props();

  const finite = (v) => typeof v === 'number' && Number.isFinite(v);

  // HF17: router queued counter (approximation — real queue is engine-side).
  const queuedValue = $derived(finite(queued) ? queued : null);
  // phantom-requests fix: @queued counts router in-flight completions — it
  // INCLUDES the request being processed (the WIP card), and the engine queue
  // behind the single SLOT is invisible upstream (citri-core). Correlate so a
  // queue jam is explained instead of read as a stuck WIP. shortcut: the
  // engine-slot wait is derived (queued - busy), not measured; upgrade when
  // upstream exposes `queued` on /slots (.planning/upstream-queue-issue.md).
  const queuedExtra = $derived(
    queuedValue !== null
      ? Math.max(0, Math.floor(queuedValue - (live?.busy ? 1 : 0)))
      : 0
  );

  const live = $derived(snapshot ? snapshot.live : null);
  const engine = $derived(snapshot ? snapshot.engine : null);
  const totals = $derived(snapshot ? snapshot.totals : null);
  const stats = $derived(snapshot ? snapshot.stats : null);
  const newest = $derived(snapshot && snapshot.requests && snapshot.requests[0] ? snapshot.requests[0] : null);
  const fc = $derived(finishCounts(snapshot ? snapshot.finish_counts : null, snapshot ? snapshot.lost : null));
  const tv = $derived(totalsView(totals));
  const coldCacheTotal = $derived(fmtInt(snapshot?.totals?.cold_cache_total));
  // Falling drops are the default ambient animation while busy; a
  // cold-cache prefill swaps them for snowflakes (Citron), and drops
  // return when the frost ends.
  const dropsActive = $derived(!!(live && live.busy));
  const activeCold = $derived(!!(live && live.busy && live.state === 'prefill' && isColdRow(live)));
  const pre = $derived(prefillInfo(live));
  const dec = $derived(decodeInfo(live));
  const timing = $derived(prefillTiming(live));
  const engineAlert = $derived(engineStatus(snapshot));
  const lost = $derived(snapshot && snapshot.lost ? snapshot.lost : null);
  const lostTotal = $derived(lost && typeof lost.total === 'number' && Number.isFinite(lost.total) ? lost.total : 0);
  const lastLoss = $derived(lost && Array.isArray(lost.events) && lost.events.length > 0 ? lost.events[lost.events.length - 1] : null);
  const showTrace = $derived(lostTotal > 0 || engineAlert.active);

  // Elapsed ticks locally between SSE snapshots: anchor on each snapshot, then
  // interpolate from a 250 ms clock that only runs while busy and visible.
  let tick = $state(0);
  $effect(() => {
    if (!live?.busy) return;
    const doc = document;
    let timer = null;
    const sync = () => {
      if (timer !== null) { clearInterval(timer); timer = null; }
      if (doc.visibilityState !== 'hidden') timer = setInterval(() => { tick += 1; }, 250);
    };
    sync();
    doc.addEventListener('visibilitychange', sync);
    return () => {
      if (timer !== null) clearInterval(timer);
      doc.removeEventListener('visibilitychange', sync);
    };
  });
  const anchor = $derived(elapsedAnchor(live));
  const displayedElapsed = $derived.by(() => {
    tick; // re-read the clock counter so each tick re-evaluates
    return anchor ? `${fmt(anchor.base + (Date.now() - anchor.at) / 1000, 1)} s` : EM_DASH;
  });
  const bar = $derived(progressbarAttrs(live, snapshot ? snapshot.engine_state : null));
  const duration = $derived(tweenDuration(intervalMs));
  const phaseColor = $derived(
    !live || !live.busy ? 'var(--muted)' :
    live.phase === 'thinking' ? 'var(--warning)' :
    live.phase === 'writing' ? 'var(--success)' :
    live.phase === 'tool_call' ? 'var(--danger)' : 'var(--juice)'
  );
  const levelPct = $derived(
    live && live.state === 'decode' ? 100 :
    live && live.state === 'prefill' && pre.pct !== null ? pre.pct : 0
  );
  const liveTokS = $derived(live ? fmt(live.tok_s, 1) : EM_DASH);
  const prefillDenom = $derived(
    live && finite(live.prompt_total) && live.prompt_total > 0 ? fmtInt(live.prompt_total) : EM_DASH
  );
  const stateKey = $derived(live ? live.state : 'connecting');
  const ram = $derived(ramInfo(snapshot ? snapshot.system : null));
  const busy = $derived(!(!live || !live.busy));
  // Stale banner age: whole seconds since the last accepted snapshot.
  // live is null until the first snapshot (prerender) — guard.
  const ageSec = $derived(!live || live.updatedAt === null ? null : Math.max(0, Math.floor((Date.now() - live.updatedAt) / 1000)));
</script>

{#if status !== 'live'}
<div class={`state-banner status-banner ${status === 'offline' ? 'rail-danger' : 'rail-warning'}`} role="status">
  <span class={`badge ${status === 'offline' ? 'danger' : 'warning'} big-badge`}>{TRANSPORT_LABELS[status] || TRANSPORT_LABELS.connecting}</span>
  <span class="state-detail num">last reading {fmtAge(ageSec)} ago</span>
</div>
{/if}

<section class="grid cards" aria-label="Key indicators">
  <div class="card">
    <div class="label">Requests kept</div>
    <div class="value main num">{fmtInt(snapshot ? snapshot.requests_kept : null)} <small>/ {fmtInt(totals ? totals.requests : null)} kept</small></div>
  </div>
  <div class="card kpi-primary">
    <div class="label">Wall time</div>
    <div class="value main num">{agg(stats?.wall_s, 'mean', 2)} s <small>mean</small></div>
    <p class="side-line num">last {newest ? fmt(newest.duration_s, 2) : EM_DASH} s</p>
  </div>
  <div class="card kpi-primary">
    <div class="label">Decode tok/s</div>
    <div class="value main num">{agg(stats?.decode_tok_s, 'mean', 1)} <small>mean tok/s</small></div>
    <p class="side-line num">p95 {agg(stats?.decode_tok_s, 'p95', 1)} tok/s</p>
  </div>
  <div class="card">
    <div class="label">Prompt tok/s</div>
    <div class="value main num">{agg(stats?.prompt_tok_s, 'mean', 1)} <small>mean tok/s</small></div>
    <p class="side-line num">last {newest ? fmt(newest.prefill_tok_s, 1) : EM_DASH}</p>
  </div>
  <div class="card memory">
    <div class="label">Memory</div>
    <div class="value main num">{ram.available} <small>{ram.percent}</small></div>
    <p class="side-line num">process {ram.process} · engine {ram.engine}</p>
  </div>
</section>

{#if showTrace}
<section class="card" aria-label="Engine status">
  <div class="wip-head"><h2>Engine status</h2><span class={`badge ${engineAlert.variant}`}>{engineAlert.label}</span></div>
  {#if lostTotal > 0}
    <p class="side-line">Engine lost — {fmtInt(lostTotal)} request{lostTotal === 1 ? '' : 's'} interrupted</p>
  {/if}
  {#if lastLoss}
    <p class="side-line num">{timeLabel(lastLoss.at)} · {lastLoss.backend} · pid {fmtInt(lastLoss.pid)} · prompt {fmtInt(lastLoss.prompt_tokens)}</p>
  {/if}
  {#if snapshot?.instance}
    <p class="side-line">Instance: {snapshot.instance.backend} · pid {fmtInt(snapshot.instance.pid)}</p>
  {/if}
  {#if snapshot?.metrics_backend_mismatch}
    <p class="side-line">Metrics from {snapshot.metrics_backend}, not the mounted engine</p>
  {/if}
</section>
{/if}

<section class="grid pair">
  <div class="card">
    <div class="wip-head">
      <h2>Work in progress</h2>
      {#if live?.loop_guarded === true}<span class="badge warning">{LOOP_GUARD_LABEL}</span>{/if}
      {#if queuedExtra > 0}
        <div class="queue-drops" role="img" aria-label={`${fmtInt(queuedExtra)} waiting for the engine slot`}>
          {#each Array(queuedExtra) as _, i (i)}
            <svg class={i === 0 ? 'queue-drop' : 'queue-drop queued'} viewBox="-8 0 16 17" aria-hidden="true">
              <path d="M0 0 C5 8 8 12 8 17 A8 8 0 0 1 -8 17 C-8 12 -5 8 0 0 Z" />
            </svg>
          {/each}
        </div>
      {/if}
    </div>
    <div class="wip-body">
      <div class={activeCold ? 'citri-col wip-frost' : 'citri-col'}>
        <Citron
          pct={levelPct}
          ariaNow={bar.now}
          ariaLabel={bar.label}
          ariaValuetext={bar.valuetext}
          {phaseColor}
          {dropsActive}
          {activeCold}
        />
        <div class="tok num">{liveTokS} <small>tok/s</small></div>
      </div>
      <div class="wip-stats">
        <div class="wip-row">
        <span class={`badge ${phaseVariant(live)}`}>{phaseBadge(live)}</span>
          <span class="timing num"><span>{displayedElapsed}</span><span>{timing.eta}</span></span>
        </div>
        {#if busy}
        <div class={live?.state === 'prefill' ? 'wip-row active' : 'wip-row'}>
          <Counter
            value={live && finite(live.prompt_processed) ? live.prompt_processed : null}
            suffix={` / ${prefillDenom} tokens`}
            durationMs={duration}
            {stateKey}
          />
          <span class="muted num">{live?.state === 'prefill' && pre.pct !== null ? `${pre.pct}%` : EM_DASH}</span>
          <span class="fg-info">prefill</span>
        </div>
        <div class={live?.state === 'decode' ? 'wip-row active' : 'wip-row'}>
          <Counter
            value={live && finite(live.output_pieces) ? live.output_pieces : null}
            suffix={` pieces / ${EM_DASH}`}
            durationMs={duration}
            {stateKey}
          />
          <span class="muted num">{EM_DASH}</span>
          <span class="fg-success">decode</span>
        </div>
        {:else}
        <div class="wip-row muted idle">
          <span class="num">{idleLine(newest ? newest.duration_s : null)}</span>
        </div>
        {/if}
        <div class="wip-row muted">
          <span class="num">{contextInfo(live, engine)} context</span>
        </div>
      </div>
    </div>
  </div>
  <div class="card">
    <h2>Cumulative tokens</h2>
    <div class="cum-total num">{tv.total}</div>
    <div class="cum-grid">
      <div><span class="label">Prefilled</span><span class="value num">{tv.prefilled}</span></div>
      <div><span class="label">Cached</span><span class="value num">{tv.cached}</span></div>
      <div><span class="label">Decoded</span><span class="value num">{tv.decoded}</span></div>
      <div><span class="label">Cache usage</span><span class="value num">{tv.cacheUsage}</span></div>
      <div><span class="label">Cold</span><span class="value num">{coldCacheTotal}</span></div>
      <div><span class="label">Drafts</span><span class="value num">{draftsView(totals)}</span></div>
    </div>
    <p class="side-line num">Recent activity: stop {fc.stop} · error {fc.error} · disconnect {fc.disconnect} · rejected {fc.rejected} · engine lost {fc.engine_lost}</p>
  </div>
</section>
