// Controls transport core (02-PLAN §3.6, W4-T2): pure polling state machine
// over /control/status + /control/action, fully injectable like live.js.
// Never throws: every non-2xx (including 503) becomes { daemonDown: true }.

import { isTransient } from './derive.js';

export function createControlsCore(options = {}) {
  const {
    statusUrl = '/control/status',
    actionUrl = '/control/action',
    settingsUrl = '/control/settings',
    pollMs = 5000,
    fastPollMs = 1000,
    fetchImpl = (url, init) => fetch(url, init),
    now = () => Date.now(),
    setTimer = (fn, ms) => setTimeout(fn, ms),
    clearTimer = (t) => clearTimeout(t),
    onChange = () => {}
  } = options;

  let data = null;
  let error = null;
  let busy = false;
  let pendingKind = null;
  let updatedAt = null;
  let daemonDown = false;
  let settings = null; // HF14: { busy_strict, auto_switch, default_engine, catalog } from /control/settings
  let settingsError = null;
  let updateMessage = null;
  let pollTimer = null;
  let inFlight = null; // abort controller of the running refresh
  let stopped = true;
  let holding = false; // internal only: busy held until a stable refresh (08-04)

  function clearPoll() {
    if (pollTimer) {
      clearTimer(pollTimer);
      pollTimer = null;
    }
  }

  function nextPollMs() {
    return busy || isTransient(data?.backends) ? fastPollMs : pollMs;
  }

  // 09-04: an update is still in flight on the server while the status
  // carries a non-terminal update block; done/failed or an absent block
  // (finished/restart wiped it) release the hold.
  // ponytail: terminal set hardcoded here mirrors the server UPDATE_PHASES
  // whitelist; move to derive.js only if a fourth phase ever appears.
  function updateActive(update) {
    return update !== null && typeof update === 'object'
      && update.phase !== 'done' && update.phase !== 'failed';
  }

  function armPoll() {
    clearPoll();
    if (stopped) return;
    pollTimer = setTimer(() => {
      pollTimer = null;
      refresh();
    }, nextPollMs());
  }

  function releaseAction() {
    holding = false;
    busy = false;
    pendingKind = null;
    emit();
    armPoll();
  }

  function emit() {
    onChange({ data, error, busy, pendingKind, updatedAt, daemonDown, settings, settingsError, updateMessage });
  }

  // Poll/refresh. Overlapping refreshes are aborted; every failure (network,
  // non-2xx, 503) sets daemonDown without ever throwing.
  function refresh() {
    if (inFlight) inFlight.abort();
    const controller = typeof AbortController !== 'undefined' ? new AbortController() : null;
    inFlight = controller;
    return Promise.resolve()
      .then(() =>
        fetchImpl(statusUrl, {
          cache: 'no-store',
          signal: controller ? controller.signal : undefined
        })
      )
      .then((response) => {
        if (!response || !response.ok) throw new Error('status non-2xx');
        return response.json();
      })
      .then((value) => {
        if (stopped || inFlight !== controller) return; // superseded
        data = value;
        error = null;
        daemonDown = false;
        updatedAt = now();
        if (
          holding
          && (pendingKind === 'update' ? !updateActive(data.update) : !isTransient(data.backends))
        ) {
          holding = false;
          busy = false;
          pendingKind = null;
        }
        emit();
      })
      .catch(() => {
        if (stopped || inFlight !== controller) return; // superseded by stop
        error = 'control status unavailable';
        daemonDown = true;
        // daemonDown releases busy once the update hold is on (holding) —
        // the update state is unknowable while the daemon is down — while
        // the during-flight case keeps waiting for the POST verdict.
        if (pendingKind !== 'update' || holding) {
          holding = false;
          busy = false;
          pendingKind = null;
        }
        emit();
      })
      .finally(() => {
        if (inFlight === controller) {
          inFlight = null;
          if (!stopped) armPoll();
        }
      });
  }

  // One mutating action: POST once with confirm:true, then refresh immediately.
  // busy is held until a confirmation/poll refresh shows a stable state
  // (or the POST fails / the daemon is down); the error, when any, is
  // applied after the confirmation refresh so it is not wiped by its
  // `error = null`.
  function action(kind, backend) {
    if (busy) return Promise.resolve(); // no overlapping POSTs
    busy = true;
    pendingKind = kind;
    holding = false;
    emit();
    clearPoll();
    refresh();
    let failure = null;
    return Promise.resolve()
      .then(() =>
        requestJson(actionUrl, {
          method: 'POST',
          cache: 'no-store',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ action: kind, backend, confirm: true })
        })
      )
      .catch((err) => {
        failure = err && err.code ? `action ${kind} failed: ${err.code}` : `action ${kind} failed`;
      })
      .then(() => refresh())
      .then(() => {
        if (failure) {
          error = failure;
          releaseAction();
        } else if (isTransient(data?.backends)) {
          holding = true; // busy stays; a later stable refresh releases it
        } else {
          releaseAction();
        }
      });
  }

  // Manual update (info-update-release): POST {action:'update', confirm:true}
  // — no backend, no configurable target; the server owns the gem list. Never
  // throws and never touches `error` (ControlsView unaffected); the outcome
  // lands in `updateMessage`. A fetch rejection is expected when the service
  // exits before replying (systemd restart) — reported as "restarting".
  function update() {
    if (busy) return Promise.resolve(); // no overlapping POSTs
    busy = true;
    pendingKind = 'update';
    updateMessage = null;
    emit();
    return Promise.resolve()
      .then(() =>
        fetchImpl(actionUrl, {
          method: 'POST',
          cache: 'no-store',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ action: 'update', confirm: true })
        })
      )
      .then(async (response) => {
        if (response && response.ok) {
          // Phase 17 (B8-S3): a 2xx reply with restart:false means every gem
          // was already local (unchanged) — nothing was installed, so there is
          // no restart to wait for. Parse the body defensively; an
          // unparseable body keeps the previous restarting behaviour.
          let restart = true;
          try {
            if (response && typeof response.json === 'function') {
              const body = await response.json();
              if (body && typeof body === 'object' && body.restart === false) restart = false;
            }
          } catch { /* absent/invalid body: keep the restarting message */ }
          if (restart) {
            holding = true; // busy held until the status update block is terminal
            updateMessage = 'Update installed — service restarting';
          } else {
            updateMessage = 'Already up to date';
          }
        } else {
          updateMessage = 'Update failed — see the service log';
          // Surface the server failure code/error when the body is JSON.
          try {
            if (response && typeof response.json === 'function') {
              const body = await response.json();
              if (body && typeof body === 'object') {
                const code = typeof body.code === 'string' ? body.code : null;
                const error = typeof body.error === 'string' ? body.error.trim().replace(/^\s*update failed:\s*/i, '') : '';
                if (error) updateMessage = `Update failed: ${error}`;
                else if (code) updateMessage = `Update failed (${code})`;
                // Phase 17 (B8-S3): append the whitelisted failure reason and,
                // when the daemon is restarting to activate installed gems,
                // the partial-restart suffix.
                const failed = body.failed;
                if (failed && typeof failed === 'object'
                    && typeof failed.reason === 'string' && failed.reason.length > 0) {
                  updateMessage += ` — ${failed.reason}`;
                }
                if (body.restart === true) {
                  updateMessage += '; restarting to activate installed gems';
                }
              }
            }
          } catch { /* absent/invalid body: keep the generic message */ }
        }
        emit();
      })
      .catch(() => {
        updateMessage = 'Update requested — service restarting; reconnecting…';
        emit();
      })
      .finally(() => {
        if (!holding) {
          busy = false;
          pendingKind = null;
        }
        emit();
        refresh();
      });
  }


  // Fetch JSON, throwing an Error carrying `.code` (null when the error
  // body is not an object with a string code) on non-2xx. Used by
  // setSetting only; loadSettings keeps its own fetch/error flow.
  async function requestJson(url, init) {
    const response = await fetchImpl(url, init);
    if (!response || !response.ok) {
      let code = null;
      try {
        if (response && typeof response.json === 'function') {
          const body = await response.json();
          if (body && typeof body === 'object' && typeof body.code === 'string') code = body.code;
        }
      } catch { /* unparseable error body: no code */ }
      const err = new Error('request failed');
      err.code = code;
      throw err;
    }
    return response.json();
  }

  // HF14: read the settings flags (best-effort: a failure leaves settings
  // null and is surfaced through settingsError, never daemonDown). Also
  // marks the core as running so late replies are not discarded — the
  // component may call it before start().
  function loadSettings() {
    stopped = false;
    return Promise.resolve()
      .then(() => fetchImpl(settingsUrl, { cache: 'no-store' }))
      .then((response) => {
        if (!response || !response.ok) throw new Error('settings non-2xx');
        return response.json();
      })
      .then((value) => {
        if (stopped) return;
        settings = {
          busy_strict: value.busy_strict === true,
          auto_switch: value.auto_switch === true,
          default_engine: typeof value.default_engine === 'string' && value.default_engine.length > 0 ? value.default_engine : null,
          catalog: Array.isArray(value.catalog) ? value.catalog.filter((x) => typeof x === 'string') : []
        };
        settingsError = null;
        emit();
      })
      .catch(() => {
        if (stopped) return;
        settingsError = 'settings unavailable';
        emit();
      });
  }

  // HF14: flip one flag — PUT the JSON body, then re-read so the toggle
  // reflects the server (and its persisted conf), never an optimistic guess.
  function setSetting(name, value) {
    return Promise.resolve()
      .then(() => requestJson(settingsUrl, {
          method: 'PUT',
          cache: 'no-store',
          headers: { 'content-type': 'application/json' },
          body: JSON.stringify({ [name]: value })
        })
      )
      .then(() => loadSettings())
      .catch((err) => {
        settingsError = err && err.code ? `settings ${name} failed: ${err.code}` : `settings ${name} failed`;
        emit();
      });
  }

  function start() {
    if (pollTimer || inFlight) return;
    stopped = false;
    refresh();
  }

  function stop() {
    stopped = true;
    if (pollTimer) {
      clearTimer(pollTimer);
      pollTimer = null;
    }
    if (inFlight) inFlight.abort();
    inFlight = null;
  }

  return {
    start,
    stop,
    refresh,
    action,
    update,
    loadSettings,
    setSetting,
    get state() {
      return { data, error, busy, pendingKind, updatedAt, daemonDown, settings, settingsError, updateMessage };
    }
  };
}
