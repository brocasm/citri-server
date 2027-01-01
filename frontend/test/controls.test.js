import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { engineState, currentBackend, ENGINE_STATE_VARIANT, isTransient, isTransientPhase } from '../src/lib/derive.js';
import { createControlsCore } from '../src/lib/controls.js';

// --- engineState derivation table (02-PLAN §3.6) ----------------------------

const backends = (qwen4, muse = { backend: 'muse', state: 'inactive', active: false }) => [
  { backend: 'qwen4', state: qwen4, active: qwen4 === 'active' },
  muse
];

test('engineState: daemon down (no status data) → unknown', () => {
  assert.equal(engineState({ publisherReachable: false }), 'unknown');
  assert.equal(engineState({ backends: [], publisherReachable: true }), 'unknown');
});

test('engineState: any failed unit → unknown', () => {
  assert.equal(engineState({ backends: backends('failed'), publisherReachable: true }), 'unknown');
  assert.equal(
    engineState({ backends: [{ backend: 'muse', state: 'failed' }], publisherReachable: true }),
    'unknown'
  );
});

test('engineState: busy + pending start → starting; busy + stop/switch → stopping', () => {
  assert.equal(engineState({ backends: backends('inactive'), busy: true, pendingKind: 'start' }), 'starting');
  assert.equal(engineState({ backends: backends('inactive'), busy: true, pendingKind: 'stop' }), 'stopping');
  assert.equal(engineState({ backends: backends('inactive'), busy: true, pendingKind: 'switch' }), 'stopping');
});

test('engineState: activating unit → starting', () => {
  assert.equal(engineState({ backends: backends('activating'), publisherReachable: true }), 'starting');
});

test('engineState: active + reachable → running; active + unreachable → starting', () => {
  assert.equal(engineState({ backends: backends('active'), publisherReachable: true }), 'running');
  // active but the engine is not publisher-reachable yet → starting.
  assert.equal(engineState({ backends: backends('active'), publisherReachable: false }), 'starting');
});

test('engineState: inactive units → stopped', () => {
  assert.equal(engineState({ backends: backends('inactive'), publisherReachable: true }), 'stopped');
});

test('engineState: phase restarting beats activating and busy+start', () => {
  assert.equal(
    engineState({ backends: [{ backend: 'qwen4', phase: 'restarting', state: 'activating' }] }),
    'restarting'
  );
  // busy+start outranks restarting (order 3 before 5)
  assert.equal(
    engineState({ backends: [{ backend: 'qwen4', phase: 'restarting' }], busy: true, pendingKind: 'start' }),
    'starting'
  );
  // busy+switch outranks restarting (order 4 before 5)
  assert.equal(
    engineState({ backends: [{ backend: 'qwen4', phase: 'restarting' }], busy: true, pendingKind: 'switch' }),
    'stopping'
  );
});

test('engineState: phase restarting beats phase stopping', () => {
  assert.equal(
    engineState({
      backends: [
        { backend: 'qwen4', phase: 'stopping' },
        { backend: 'muse', phase: 'restarting' }
      ]
    }),
    'restarting'
  );
});

test('engineState: phase stopping without busy → stopping', () => {
  assert.equal(engineState({ backends: [{ backend: 'qwen4', phase: 'stopping' }] }), 'stopping');
});

test('engineState: phase waiting_ready → starting', () => {
  assert.equal(engineState({ backends: [{ backend: 'qwen4', phase: 'waiting_ready' }] }), 'starting');
});

test('engineState: state or phase failed → unknown', () => {
  assert.equal(engineState({ backends: [{ backend: 'qwen4', state: 'failed' }] }), 'unknown');
  assert.equal(engineState({ backends: [{ backend: 'qwen4', phase: 'failed' }] }), 'unknown');
});

test('engineState: ready phase + active + reachable → running', () => {
  assert.equal(
    engineState({
      backends: [{ backend: 'qwen4', phase: 'ready', state: 'active', active: true }],
      publisherReachable: true
    }),
    'running'
  );
});

test('isTransient / isTransientPhase spot checks', () => {
  assert.equal(isTransientPhase('waiting_ready'), true);
  assert.equal(isTransientPhase('ready'), false);
  assert.equal(isTransient([{ phase: 'waiting_ready' }]), true);
  assert.equal(isTransient([{ phase: 'ready', state: 'activating' }]), false);
  assert.equal(isTransient([]), false);
  assert.equal(isTransient(null), false);
});

test('controls.js imports isTransient from ./derive.js and has one requestJson', () => {
  const src = readFileSync(new URL('../src/lib/controls.js', import.meta.url), 'utf8');
  assert.match(src, /import\s*\{\s*isTransient\s*\}\s*from\s*['"]\.\/derive\.js['"]/);
  assert.equal((src.match(/async function requestJson/g) || []).length, 1);
});

test('ENGINE_STATE_VARIANT is a frozen whitelist of exactly six states', () => {
  assert.deepEqual(
    Object.keys(ENGINE_STATE_VARIANT).sort(),
    ['restarting', 'running', 'starting', 'stopped', 'stopping', 'unknown'].sort()
  );
  assert.equal(ENGINE_STATE_VARIANT.running, 'success');
  assert.equal(ENGINE_STATE_VARIANT.restarting, 'warning');
  assert.equal(ENGINE_STATE_VARIANT.unknown, 'danger');
  assert.throws(() => {
    ENGINE_STATE_VARIANT.running = 'x';
  }, TypeError);
});

// --- currentBackend ----------------------------------------------------------

test('currentBackend: picks the active backend', () => {
  assert.equal(currentBackend({ backends: backends('active') }), 'qwen4');
  assert.equal(
    currentBackend({ backends: [{ backend: 'muse', state: 'active', active: true }] }),
    'muse'
  );
});

test('currentBackend: else snapshot model match', () => {
  assert.equal(
    currentBackend({ backends: backends('inactive'), engine: { model: 'Citri Qwen4 35B' } }),
    'qwen4'
  );
  assert.equal(
    currentBackend({ backends: backends('inactive'), engine: { model: 'MuseGlimmer15/RX7900XTX' } }),
    'muse'
  );
});

test('currentBackend: else null (active wins over model hint)', () => {
  assert.equal(currentBackend({ backends: backends('inactive'), engine: null }), null);
  assert.equal(currentBackend({ backends: backends('inactive'), engine: { model: 'SomeOtherModel' } }), null);
  assert.equal(
    currentBackend({ backends: backends('active'), engine: { model: 'MuseGlimmer15' } }),
    'qwen4'
  );
});

// --- createControlsCore ------------------------------------------------------

// Fake fetch: routes by url, records every call, responses are canned.
function fakeFetch({ statusBody, actionOk = true } = {}) {
  const calls = [];
  let statusIndex = 0;
  return {
    calls,
    fn(url, init) {
      calls.push({ url, init });
      if (url === '/control/action') {
        return Promise.resolve({ ok: actionOk, status: actionOk ? 200 : 500, json: () => Promise.resolve({ ok: actionOk }) });
      }
      const body = statusBody ? statusBody[statusIndex++ % statusBody.length] : null;
      if (body instanceof Error) return Promise.reject(body);
      return Promise.resolve({ ok: body.ok !== false, status: body.status || 200, json: () => Promise.resolve(body.value || { ok: true }) });
    }
  };
}

function fakeClock() {
  let ms = 0;
  const timers = new Map();
  let nextId = 1;
  return {
    now: () => ms,
    advance(delta) {
      ms += delta;
      for (const [id, { fn, at }] of [...timers]) {
        if (at <= ms) {
          timers.delete(id);
          fn();
        }
      }
    },
    setTimer: (fn, delay) => {
      const id = nextId++;
      timers.set(id, { fn, at: ms + delay });
      return id;
    },
    clearTimer: (id) => {
      timers.delete(id);
    },
    get pending() {
      return timers.size;
    }
  };
}

test('core polls on start, stops polling on stop', async () => {
  const fetcher = fakeFetch({ statusBody: [{ ok: true, value: { ok: true } }] });
  const clock = fakeClock();
  const seen = [];
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer,
    onChange: (s) => seen.push(s)
  });
  core.start();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(fetcher.calls.length, 1, 'start() refreshes immediately');
  assert.equal(fetcher.calls[0].url, '/control/status');
  assert.equal(fetcher.calls[0].init.cache, 'no-store');
  assert.equal(core.state.daemonDown, false);
  assert.ok(core.state.data, 'data stored');
  assert.ok(core.state.updatedAt !== null);
  clock.advance(5000); // poll interval elapses → one more refresh
  await new Promise((r) => setTimeout(r, 0)); // refresh() fetches in a microtask
  assert.equal(fetcher.calls.length, 2);
  core.stop();
  clock.advance(60000); // no further polls after stop
  assert.equal(fetcher.calls.length, 2);
});

test('one action → exactly one POST with JSON body + confirm:true, no overlapping POSTs', async () => {
  const fetcher = fakeFetch({ statusBody: [{ ok: true, value: { ok: true } }] });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer
  });
  core.start();
  const p1 = core.action('stop', 'qwen4');
  assert.equal(core.state.busy, true);
  assert.equal(core.state.pendingKind, 'stop');
  const p2 = core.action('restart', 'qwen4'); // overlapping: ignored, no second POST
  await Promise.all([p1, p2]);
  const posts = fetcher.calls.filter((c) => c.url === '/control/action');
  assert.equal(posts.length, 1, 'exactly one POST');
  assert.equal(posts[0].init.method, 'POST');
  assert.equal(posts[0].init.headers['content-type'], 'application/json');
  assert.deepEqual(JSON.parse(posts[0].init.body), { action: 'stop', backend: 'qwen4', confirm: true });
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  // after the action, refresh() ran (status re-read)
  assert.ok(fetcher.calls.filter((c) => c.url === '/control/status').length >= 2);
  // no overlapping POSTs while busy
  assert.equal(core.state.daemonDown, false);
});

test('503 sets daemonDown without throwing; next successful refresh clears it', async () => {
  const fetcher = fakeFetch({
    statusBody: [
      { ok: true, value: { ok: true } },
      { ok: false, status: 503 },
      { ok: true, value: { ok: true } }
    ]
  });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer
  });
  core.start();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.daemonDown, false);
  clock.advance(5000); // poll → 503
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.daemonDown, true, '503 → daemonDown');
  assert.ok(core.state.error, 'error recorded');
  clock.advance(5000); // poll → success clears it
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.daemonDown, false);
  assert.equal(core.state.error, null);
});

test('overlapping refreshes are aborted, never double-applied', async () => {
  let resolveA;
  const gates = { a: new Promise((r) => { resolveA = r; }) };
  const signals = [];
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push(init.signal);
      // first refresh hangs until gate; later ones resolve immediately
      if (fetcher.calls.length === 1) {
        return new Promise((resolve, reject) => {
          init.signal?.addEventListener?.('abort', () => reject(new Error('aborted')));
          gates.a.then(() => resolve({ ok: true, json: () => Promise.resolve({ ok: true, v: 'A' }) }));
        });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true, v: 'B' }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn,
    now: clock.now,
    setTimer: clock.setTimer,
    clearTimer: clock.clearTimer
  });
  core.start(); // refresh A in flight
  await new Promise((r) => setTimeout(r, 0));
  core.refresh(); // refresh B: aborts A
  assert.ok(fetcher.calls[0]?.aborted, 'first refresh aborted');
  await new Promise((r) => setTimeout(r, 0));
  resolveA();
  await new Promise((r) => setTimeout(r, 0));
  assert.equal(core.state.data?.v, 'B', 'last successful refresh wins');
});

// --- HF14: /control/settings (busy_strict + auto_switch hot toggles) --------
test('loadSettings() before start() does not suppress status polling', async () => {
  const fetcher = {
    calls: [],
    fn(url) {
      fetcher.calls.push(url);
      return Promise.resolve({
        ok: true,
        json: () => Promise.resolve(url === '/control/settings' ? { busy_strict: false } : { ok: true, backends: [] })
      });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  core.loadSettings();
  core.start();
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(fetcher.calls.includes('/control/status'), 'status polled even after loadSettings()');
  assert.ok(core.state.data, 'status data populated');
  assert.equal(core.state.daemonDown, false);
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false, default_engine: null, catalog: [] });
});

test('core loads settings and exposes them via state', async () => {
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: true, auto_switch: false }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.loadSettings();
  await new Promise((r) => setTimeout(r, 0));
  assert.deepEqual(core.state.settings, { busy_strict: true, auto_switch: false, default_engine: null, catalog: [] });
  assert.ok(fetcher.calls.some((c) => c.url === '/control/settings'));
});

test('setSetting PUTs JSON then re-reads settings', async () => {
  let current = { busy_strict: false, auto_switch: false };
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        current = { ...current, ...JSON.parse(init.body) };
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ ...current }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ ...current }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.loadSettings();
  await new Promise((r) => setTimeout(r, 0));
  const p = core.setSetting('busy_strict', true);
  await p;
  await new Promise((r) => setTimeout(r, 0));
  const put = fetcher.calls.find((c) => c.url === '/control/settings' && c.init?.method === 'PUT');
  assert.ok(put, 'a PUT to /control/settings was sent');
  assert.equal(put.init.headers['content-type'], 'application/json');
  assert.deepEqual(JSON.parse(put.init.body), { busy_strict: true });
  assert.deepEqual(core.state.settings, { busy_strict: true, auto_switch: false, default_engine: null, catalog: [] });
});

test('setSetting failure surfaces an error and keeps prior settings', async () => {
  let failPut = true;
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        if (failPut) return Promise.resolve({ ok: false, status: 500, json: () => Promise.resolve({ error: 'conf write failed' }) });
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: true, auto_switch: false }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: false, auto_switch: false }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.loadSettings();
  await new Promise((r) => setTimeout(r, 0));
  await core.setSetting('busy_strict', true);
  await new Promise((r) => setTimeout(r, 0));
  assert.ok(core.state.settingsError, 'a settings error is surfaced');
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false, default_engine: null, catalog: [] }, 'prior settings kept');
});

test('loadSettings maps default_engine and catalog from the 4-key shape', async () => {
  const fetcher = {
    calls: [],
    fn(url) {
      fetcher.calls.push(url);
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: true, auto_switch: true, default_engine: 'qwen4', catalog: ['muse', 'qwen4'] }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  assert.deepEqual(core.state.settings, { busy_strict: true, auto_switch: true, default_engine: 'qwen4', catalog: ['muse', 'qwen4'] });
});

test('loadSettings normalizes absent/empty default_engine to null and non-array catalog to []', async () => {
  const bodies = [
    { busy_strict: false, auto_switch: false },
    { busy_strict: false, auto_switch: false, default_engine: '', catalog: 'qwen4' },
    { busy_strict: false, auto_switch: false, default_engine: 'qwen4', catalog: ['muse', 42, null, 'qwen4'] }
  ];
  let index = 0;
  const fetcher = {
    calls: [],
    fn(url) {
      fetcher.calls.push(url);
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve(bodies[index++]) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false, default_engine: null, catalog: [] });
  await core.loadSettings();
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false, default_engine: null, catalog: [] });
  await core.loadSettings();
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false, default_engine: 'qwen4', catalog: ['muse', 'qwen4'] });
});

test("setSetting('default_engine', null) PUTs exactly {default_engine:null} then re-reads", async () => {
  let current = { busy_strict: false, auto_switch: false, default_engine: 'qwen4', catalog: ['muse', 'qwen4'] };
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        current = { ...current, ...JSON.parse(init.body) };
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ ...current }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ ...current }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  await core.setSetting('default_engine', null);
  await new Promise((r) => setTimeout(r, 0));
  const put = fetcher.calls.find((c) => c.url === '/control/settings' && c.init?.method === 'PUT');
  assert.ok(put, 'a PUT to /control/settings was sent');
  assert.deepEqual(JSON.parse(put.init.body), { default_engine: null });
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false, default_engine: null, catalog: ['muse', 'qwen4'] });
});

test('setSetting PUT failure with a code surfaces it and keeps prior settings', async () => {
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        return Promise.resolve({ ok: false, status: 400, json: () => Promise.resolve({ error: 'invalid settings', code: 'invalid_settings' }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: false, auto_switch: false, default_engine: 'qwen4', catalog: ['muse', 'qwen4'] }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  await core.setSetting('default_engine', 'ghost');
  assert.equal(core.state.settingsError, 'settings default_engine failed: invalid_settings');
  assert.deepEqual(core.state.settings, { busy_strict: false, auto_switch: false, default_engine: 'qwen4', catalog: ['muse', 'qwen4'] }, 'prior settings retained');
});

test('setSetting PUT failure without a code uses the exact fallback', async () => {
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        return Promise.resolve({ ok: false, status: 500, json: () => Promise.resolve({ error: 'conf write failed' }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: false, auto_switch: false, default_engine: null, catalog: [] }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  await core.setSetting('busy_strict', true);
  assert.equal(core.state.settingsError, 'settings busy_strict failed');
});

test('setSetting PUT failure with non-JSON error body falls back and does not throw', async () => {
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        return Promise.resolve({ ok: false, status: 500, json: () => Promise.reject(new Error('not json')) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: false, auto_switch: false, default_engine: 'qwen4', catalog: ['muse', 'qwen4'] }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  await core.setSetting('default_engine', 'muse'); // must not throw
  assert.equal(core.state.settingsError, 'settings default_engine failed');
});

test('setSetting PUT failure with a non-string code uses the fallback', async () => {
  const fetcher = {
    calls: [],
    fn(url, init) {
      fetcher.calls.push({ url, init });
      if (url === '/control/settings' && init?.method === 'PUT') {
        return Promise.resolve({ ok: false, status: 400, json: () => Promise.resolve({ error: 'invalid settings', code: 400 }) });
      }
      if (url === '/control/settings') {
        return Promise.resolve({ ok: true, json: () => Promise.resolve({ busy_strict: false, auto_switch: false, default_engine: null, catalog: [] }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  await core.setSetting('default_engine', 'ghost');
  assert.equal(core.state.settingsError, 'settings default_engine failed');
});

test('loadSettings failure still yields settings unavailable without daemonDown', async () => {
  const fetcher = {
    calls: [],
    fn(url) {
      fetcher.calls.push(url);
      if (url === '/control/settings') {
        return Promise.resolve({ ok: false, status: 503, json: () => Promise.resolve({ error: 'down' }) });
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
  const clock = fakeClock();
  const core = createControlsCore({ fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer });
  await core.loadSettings();
  assert.equal(core.state.settingsError, 'settings unavailable');
  assert.equal(core.state.daemonDown, false);
  assert.equal(core.state.settings, null);
});

// --- update() (info-update-release Task C) ----------------------------------

// Fetcher for update tests: routes /control/action with a configurable
// response or rejection; /control/status always resolves.
function updateFetcher({ actionResponse = { ok: true, status: 200 }, reject = false } = {}) {
  const calls = [];
  return {
    calls,
    fn(url, init) {
      calls.push({ url, init });
      if (url === '/control/action') {
        if (reject) return Promise.reject(new Error('connection lost'));
        return Promise.resolve(actionResponse);
      }
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ ok: true }) });
    }
  };
}

test('update() POSTs {action:update, confirm:true} with JSON content type and sets busy while in flight', async () => {
  const fetcher = updateFetcher();
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  const p = core.update();
  assert.equal(core.state.busy, true);
  assert.equal(core.state.pendingKind, 'update');
  assert.equal(core.state.updateMessage, null);
  await p;
  await tick(); // release rides the confirmation refresh (09-04)
  const post = fetcher.calls.find((c) => c.url === '/control/action');
  assert.ok(post, 'a POST to /control/action was sent');
  assert.equal(post.init.method, 'POST');
  assert.equal(post.init.headers['content-type'], 'application/json');
  assert.deepEqual(JSON.parse(post.init.body), { action: 'update', confirm: true });
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  assert.equal(core.state.updateMessage, 'Update installed — service restarting');
  // refresh ran after the update (status re-read)
  assert.ok(fetcher.calls.filter((c) => c.url === '/control/status').length >= 2);
});

test('update() non-2xx response shows the failure message without touching error', async () => {
  const fetcher = updateFetcher({ actionResponse: { ok: false, status: 500 } });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update();
  assert.equal(core.state.updateMessage, 'Update failed — see the service log');
  assert.equal(core.state.error, null, 'update never touches error (ControlsView unaffected)');
  assert.equal(core.state.daemonDown, false);
});

test('update() non-2xx JSON code surfaces Update failed (<code>)', async () => {
  for (const [body, expected] of [
    [{ code: 'busy' }, 'Update failed (busy)'],
    [{ code: 'timeout' }, 'Update failed (timeout)'],
    [{ code: 'update_failed', error: 'update failed: citri (install_failed)' },
     'Update failed: citri (install_failed)'],
    [{ code: 'update_failed', error: '  update failed: citri (install_failed)  ' },
     'Update failed: citri (install_failed)'],
    [{ error: 'update failed: citri (install_failed)' }, 'Update failed: citri (install_failed)']
  ]) {
    const fetcher = updateFetcher({
      actionResponse: { ok: false, status: 409, json: () => Promise.resolve(body) }
    });
    const clock = fakeClock();
    const core = createControlsCore({
      fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
    });
    core.start();
    await core.update();
    assert.equal(core.state.updateMessage, expected, `body ${JSON.stringify(body)}`);
    assert.equal(core.state.error, null);
    assert.equal(core.state.daemonDown, false);
  }
});

test('update() non-2xx invalid JSON body keeps the generic failure message', async () => {
  const fetcher = updateFetcher({
    actionResponse: { ok: false, status: 500, json: () => Promise.reject(new Error('bad json')) }
  });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update();
  assert.equal(core.state.updateMessage, 'Update failed — see the service log');
});

test('update() fetch rejection shows the restarting message and never throws', async () => {
  const fetcher = updateFetcher({ reject: true });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update(); // must not throw
  assert.equal(core.state.updateMessage, 'Update requested — service restarting; reconnecting…');
  assert.equal(core.state.busy, false);
  assert.equal(core.state.error, null);
});

test('update() while busy is skipped: no second POST', async () => {
  const fetcher = updateFetcher();
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  const p1 = core.update();
  const p2 = core.update(); // overlapping: ignored
  await Promise.all([p1, p2]);
  const posts = fetcher.calls.filter((c) => c.url === '/control/action');
  assert.equal(posts.length, 1, 'exactly one POST');
});

// --- Phase 17 (B8-S3): restart:false success + failed.reason/restart suffixes --

test('17-05: update() 2xx with restart:false shows Already up to date and releases busy', async () => {
  const fetcher = updateFetcher({
    actionResponse: { ok: true, status: 200, json: () => Promise.resolve({ ok: true, restart: false, installed: [] }) }
  });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update();
  assert.equal(core.state.updateMessage, 'Already up to date');
  assert.equal(core.state.busy, false, 'no restart means no hold');
  assert.equal(core.state.pendingKind, null);
  assert.equal(core.state.error, null);
  assert.equal(core.state.daemonDown, false);
});

test('17-05: update() 2xx with unparseable body keeps the restarting message', async () => {
  const fetcher = updateFetcher({
    actionResponse: { ok: true, status: 200, json: () => Promise.reject(new Error('bad json')) }
  });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update();
  assert.equal(core.state.updateMessage, 'Update installed — service restarting');
});

test('17-05: update() non-2xx appends the failing gem reason when failed.reason is set', async () => {
  const fetcher = updateFetcher({
    actionResponse: {
      ok: false, status: 500,
      json: () => Promise.resolve({
        code: 'update_failed', error: 'update failed: qwen4 (metadata_failed)',
        failed: { gem: 'qwen4', code: 'metadata_failed', reason: 'http_404' }
      })
    }
  });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update();
  assert.equal(core.state.updateMessage, 'Update failed: qwen4 (metadata_failed) — http_404');
  assert.equal(core.state.error, null);
});

test('17-05: update() non-2xx with restart:true appends the restart suffix', async () => {
  const fetcher = updateFetcher({
    actionResponse: {
      ok: false, status: 500,
      json: () => Promise.resolve({
        code: 'update_failed', error: 'update failed: qwen4 (metadata_failed)',
        failed: { gem: 'qwen4', code: 'metadata_failed', reason: 'http_404' },
        restart: true, installed: [{ gem: 'citri', version: '0.2.1' }]
      })
    }
  });
  const clock = fakeClock();
  const core = createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
  core.start();
  await core.update();
  assert.equal(
    core.state.updateMessage,
    'Update failed: qwen4 (metadata_failed) — http_404; restarting to activate installed gems'
  );
});

test('17-05: update() non-2xx ignores missing/empty/invalid reason and bare restart:true', async () => {
  const cases = [
    [{ code: 'update_failed', failed: { gem: 'citri', code: 'checksum_mismatch', reason: '' } },
     'Update failed (update_failed)'],
    [{ code: 'update_failed', failed: { gem: 'citri', code: 'checksum_mismatch', reason: 42 } },
     'Update failed (update_failed)'],
    [{ code: 'update_failed', restart: true },
     'Update failed (update_failed); restarting to activate installed gems']
  ];
  for (const [body, expected] of cases) {
    const fetcher = updateFetcher({
      actionResponse: { ok: false, status: 500, json: () => Promise.resolve(body) }
    });
    const clock = fakeClock();
    const core = createControlsCore({
      fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
    });
    core.start();
    await core.update();
    assert.equal(core.state.updateMessage, expected, `body ${JSON.stringify(body)}`);
  }
});

// --- 08-04: fast cadence, busy held to stable, action error codes -----------
// Sequenced status fetcher: returns statusBodies in order (repeating the last),
// /control/action answers actionResponse (or rejects when actionReject).
function seqFetcher({ statusBodies, actionResponse = { ok: true, status: 200, json: () => Promise.resolve({ ok: true }) }, actionReject = false } = {}) {
  const calls = [];
  let index = 0;
  return {
    calls,
    fn(url, init) {
      calls.push({ url, init });
      if (url === '/control/action') {
        if (actionReject) return Promise.reject(new Error('socket hang up'));
        return Promise.resolve(actionResponse);
      }
      const body = statusBodies[Math.min(index++, statusBodies.length - 1)];
      if (body instanceof Error) return Promise.reject(body);
      if (body && body.ok === false) return Promise.resolve({ ok: false, status: body.status || 500, json: () => Promise.resolve({}) });
      return Promise.resolve({ ok: true, status: 200, json: () => Promise.resolve(body) });
    }
  };
}

function makeCore(fetcher, clock) {
  return createControlsCore({
    fetchImpl: fetcher.fn, now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer
  });
}

const tick = () => new Promise((r) => setTimeout(r, 0));

// --- 09-04: update() busy held until the status update block is terminal -----

test('update(): busy held while status shows a non-terminal update block; released on done', async () => {
  const fetcher = seqFetcher({
    statusBodies: [
      { backends: [] }, // start poll
      { backends: [], update: { phase: 'installing' } }, // confirmation refresh after POST
      { backends: [], update: { phase: 'done' } } // next 1 s poll
    ]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.update();
  await tick();
  assert.equal(core.state.busy, true, 'busy held while the update block is not terminal');
  assert.equal(core.state.pendingKind, 'update');
  assert.equal(core.state.updateMessage, 'Update installed — service restarting');
  clock.advance(1000); // 1 s poll → terminal done
  await tick();
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  core.stop();
});

test('update(): busy released when the confirmation status has no update block (restart wiped it)', async () => {
  const fetcher = seqFetcher({
    statusBodies: [
      { backends: [] },
      { backends: [] } // no update key
    ]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.update();
  await tick();
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  core.stop();
});

test('update(): busy released on terminal failed phase (log_tail present)', async () => {
  const fetcher = seqFetcher({
    statusBodies: [
      { backends: [] },
      { backends: [], update: { phase: 'failed', log_tail: 'gem install stderr' } }
    ]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.update();
  await tick();
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  core.stop();
});

test('update(): 1 s cadence while held, 5 s after release', async () => {
  const fetcher = seqFetcher({
    statusBodies: [
      { backends: [] },
      { backends: [], update: { phase: 'installing' } },
      { backends: [], update: { phase: 'done' } }
    ]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.update();
  await tick(); // held; next poll armed at 1000 ms
  assert.equal(core.state.busy, true);
  const afterHold = fetcher.calls.length;
  clock.advance(1000);
  await tick();
  assert.ok(fetcher.calls.length > afterHold, 'poll fires at 1000 ms while held');
  assert.equal(core.state.busy, false, 'done released the hold');
  const afterRelease = fetcher.calls.length;
  clock.advance(1000);
  await tick();
  assert.equal(fetcher.calls.length, afterRelease, 'no poll at 1000 ms after release');
  clock.advance(4000);
  await tick();
  assert.equal(fetcher.calls.length, afterRelease + 1, 'poll at 5000 ms after release');
  core.stop();
});

test('update(): status refresh failing while held releases busy and sets daemonDown', async () => {
  const fetcher = seqFetcher({
    statusBodies: [
      { backends: [] },
      new Error('down')
    ]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.update();
  await tick();
  assert.equal(core.state.daemonDown, true);
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  core.stop();
});

test('update(): non-2xx POST releases busy immediately even when status shows an update block', async () => {
  const fetcher = seqFetcher({
    statusBodies: [{ backends: [], update: { phase: 'installing' } }],
    actionResponse: { ok: false, status: 500, json: () => Promise.resolve({}) }
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.update();
  await tick();
  assert.equal(core.state.updateMessage, 'Update failed — see the service log');
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  assert.equal(core.state.error, null);
  core.stop();
});

test('cadence: stable status polls at 5000 ms', async () => {
  const fetcher = seqFetcher({ statusBodies: [{ backends: [] }] });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  assert.equal(fetcher.calls.length, 1);
  clock.advance(1000);
  await tick();
  assert.equal(fetcher.calls.length, 1, 'no poll at 1000 ms when stable');
  clock.advance(4000);
  await tick();
  assert.equal(fetcher.calls.length, 2, 'poll at 5000 ms');
  core.stop();
});

test('cadence: transient phase polls at 1000 ms', async () => {
  const fetcher = seqFetcher({ statusBodies: [{ backends: [{ backend: 'qwen4', phase: 'waiting_ready' }] }] });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  assert.equal(fetcher.calls.length, 1);
  clock.advance(1000);
  await tick();
  assert.equal(fetcher.calls.length, 2, 'poll at 1000 ms when transient');
  core.stop();
});

test('cadence: busy polls at 1000 ms', async () => {
  let releaseAction;
  const gate = new Promise((r) => { releaseAction = r; });
  const fetcher = {
    calls: [],
    fn(url) {
      fetcher.calls.push({ url });
      if (url === '/control/action') return gate.then(() => ({ ok: true, json: () => Promise.resolve({ ok: true }) }));
      return Promise.resolve({ ok: true, json: () => Promise.resolve({ backends: [{ phase: 'ready' }] }) });
    }
  };
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  const p = core.action('switch', 'qwen4'); // busy while POST hangs
  await tick(); // immediate refresh done; next timer armed at 1000 (busy)
  const before = fetcher.calls.length;
  clock.advance(1000);
  await tick();
  assert.ok(fetcher.calls.length > before, 'busy poll fires at 1000 ms');
  releaseAction();
  await p;
  await tick();
  core.stop();
});

test('cadence: transient→stable re-arms the pending timer at 5000 ms', async () => {
  const fetcher = seqFetcher({
    statusBodies: [{ backends: [{ phase: 'waiting_ready' }] }, { backends: [{ phase: 'ready' }] }]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick(); // transient → next poll at 1000
  clock.advance(1000); // poll → stable
  await tick();
  const before = fetcher.calls.length;
  clock.advance(1000);
  await tick();
  assert.equal(fetcher.calls.length, before, 'no poll 1000 ms after stable');
  clock.advance(4000);
  await tick();
  assert.equal(fetcher.calls.length, before + 1, 'poll 5000 ms after stable');
  core.stop();
});

test('busy held after POST 2xx while confirmation shows waiting_ready; released on stable poll', async () => {
  const fetcher = seqFetcher({
    statusBodies: [
      { backends: [{ phase: 'ready' }] }, // start poll
      { backends: [{ phase: 'ready' }] }, // action immediate refresh
      { backends: [{ phase: 'waiting_ready' }] }, // confirmation refresh
      { backends: [{ phase: 'ready' }] } // next 1 s poll
    ]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  const p = core.action('switch', 'qwen4');
  await p;
  await tick();
  assert.equal(core.state.busy, true, 'busy held while transient');
  assert.equal(core.state.pendingKind, 'switch');
  clock.advance(1000); // 1 s poll → stable
  await tick();
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  core.stop();
});

test('busy released right after POST 2xx with stable confirmation', async () => {
  const fetcher = seqFetcher({ statusBodies: [{ backends: [{ phase: 'ready' }] }] });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.action('switch', 'qwen4');
  await tick();
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  core.stop();
});

test('POST 504 with code → busy released and error survives confirmation refresh', async () => {
  const fetcher = seqFetcher({
    statusBodies: [{ backends: [{ phase: 'ready' }] }],
    actionResponse: { ok: false, status: 504, json: () => Promise.resolve({ code: 'timeout' }) }
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.action('switch', 'qwen4');
  await tick();
  assert.equal(core.state.busy, false);
  assert.equal(core.state.error, 'action switch failed: timeout');
  core.stop();
});

test('status refresh failing (daemonDown) while busy releases busy', async () => {
  const fetcher = seqFetcher({
    statusBodies: [{ backends: [{ phase: 'ready' }] }, new Error('down'), new Error('down')]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  const p = core.action('switch', 'qwen4');
  await p;
  await tick();
  assert.equal(core.state.daemonDown, true);
  assert.equal(core.state.busy, false);
  assert.equal(core.state.pendingKind, null);
  core.stop();
});

test('error codes: 502 engine_exited and 504 stop timeout', async () => {
  const mk = (actionResponse) => {
    const fetcher = seqFetcher({ statusBodies: [{ backends: [{ phase: 'ready' }] }], actionResponse });
    const clock = fakeClock();
    return { fetcher, clock, core: makeCore(fetcher, clock) };
  };
  {
    const { core } = mk({ ok: false, status: 502, json: () => Promise.resolve({ code: 'engine_exited' }) });
    await core.action('switch', 'qwen4');
    assert.equal(core.state.error, 'action switch failed: engine_exited');
    assert.equal(core.state.busy, false);
  }
  {
    const { core } = mk({ ok: false, status: 504, json: () => Promise.resolve({ code: 'timeout' }) });
    await core.action('stop', 'qwen4');
    assert.equal(core.state.error, 'action stop failed: timeout');
  }
});

test('error codes: non-2xx without code, non-JSON body, network rejection', async () => {
  const mk = (opts) => {
    const fetcher = seqFetcher({ statusBodies: [{ backends: [{ phase: 'ready' }] }], ...opts });
    const clock = fakeClock();
    return makeCore(fetcher, clock);
  };
  {
    const core = mk({ actionResponse: { ok: false, status: 500, json: () => Promise.resolve({ error: 'boom' }) } });
    await core.action('stop', 'qwen4');
    assert.equal(core.state.error, 'action stop failed');
  }
  {
    const core = mk({ actionResponse: { ok: false, status: 500, json: () => Promise.reject(new Error('not json')) } });
    await core.action('stop', 'qwen4');
    assert.equal(core.state.error, 'action stop failed');
  }
  {
    const core = mk({ actionReject: true });
    await core.action('stop', 'qwen4');
    assert.equal(core.state.error, 'action stop failed');
    assert.equal(core.state.busy, false);
  }
});

test('action while busy ignored: one POST even while busy held', async () => {
  const fetcher = seqFetcher({
    statusBodies: [
      { backends: [{ phase: 'ready' }] },
      { backends: [{ phase: 'ready' }] },
      { backends: [{ phase: 'waiting_ready' }] }
    ]
  });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  await core.action('switch', 'qwen4'); // busy held (transient confirmation)
  assert.equal(core.state.busy, true);
  await core.action('stop', 'qwen4'); // ignored
  assert.equal(fetcher.calls.filter((c) => c.url === '/control/action').length, 1);
  assert.equal(core.state.pendingKind, 'switch');
  core.stop();
});

test('no zombie timer after stop(): pending count stays 0 after advance', async () => {
  const fetcher = seqFetcher({ statusBodies: [{ backends: [{ phase: 'waiting_ready' }] }] });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  core.stop();
  assert.equal(clock.pending, 0);
  const before = fetcher.calls.length;
  clock.advance(60000);
  await tick();
  assert.equal(fetcher.calls.length, before);
});

test('refresh returns a Promise and current controller arms only one timer', async () => {
  const fetcher = seqFetcher({ statusBodies: [{ backends: [] }] });
  const clock = fakeClock();
  const core = makeCore(fetcher, clock);
  core.start();
  await tick();
  const r = core.refresh();
  assert.ok(r instanceof Promise);
  await r;
  assert.equal(clock.pending, 1, 'exactly one pending poll timer');
  core.stop();
});
