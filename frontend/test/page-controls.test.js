import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

// Source assertions for Wave 4 Controls wiring (02-PLAN §3.6, W4-T3).
const page = readFileSync(new URL('../src/routes/+page.svelte', import.meta.url), 'utf8');
const controlsView = readFileSync(new URL('../src/lib/ControlsView.svelte', import.meta.url), 'utf8');
const appCss = readFileSync(new URL('../src/app.css', import.meta.url), 'utf8');
const liveView = readFileSync(new URL('../src/lib/LiveView.svelte', import.meta.url), 'utf8');
const controlsSvelte = readFileSync(new URL('../src/lib/controls.svelte.js', import.meta.url), 'utf8');

test('Controls trigger sits between stats and info', () => {
  const stats = page.indexOf('value="stats"');
  const controls = page.indexOf('value="controls"');
  const info = page.indexOf('value="info"');
  assert.ok(stats > -1 && controls > -1 && info > -1);
  assert.ok(stats < controls && controls < info, `order stats(${stats}) < controls(${controls}) < info(${info})`);
});

test('ControlsView is rendered with the controls instance', () => {
  assert.match(page, /<ControlsView controls=\{controls\}/);
  assert.match(page, /engine=\{live\.snapshot \? live\.snapshot\.engine : null\}/);
  assert.match(page, /controls\.start\(\)/);
  assert.match(page, /controls\.stop\(\)/);
});

test('ControlsView: backend select is populated from status data, no frozen list', () => {
  const backendSelect = controlsView.match(/<select\s+id="controls-backend-select"[\s\S]*?<\/select>/);
  assert.ok(backendSelect, '#controls-backend-select must exist');
  assert.match(backendSelect[0], /\{#each backends as b \(b\.backend\)\}/, 'options iterate data.backends');
  assert.match(backendSelect[0], /<option value=\{b\.backend\}/);
  assert.doesNotMatch(controlsView, /<option value="qwen4"/);
  assert.doesNotMatch(controlsView, /<option value="muse"/);
  assert.doesNotMatch(controlsView, /unitFor/);
  assert.match(controlsView, /role="alertdialog"/);
  assert.match(controlsView, /aria-labelledby=/);
  assert.match(controlsView, /aria-busy=\{busy\}/);
});

test('ControlsView uses runes only: no on:click, no slots', () => {
  assert.doesNotMatch(controlsView, /on:click/);
  assert.doesNotMatch(controlsView, /<slot/);
  assert.doesNotMatch(page, /on:click/);
  assert.doesNotMatch(page, /<slot/);
});

test('app.css carries the Variant B control classes, no new palette tokens', () => {
  for (const selector of ['.btn', '.btn-row', '.state-banner', '.big-badge', '.state-detail', '.inline-confirm', '.err-banner']) {
    assert.ok(appCss.includes(selector), `app.css must contain ${selector}`);
  }
});

test('LiveView RAM cards renamed (HF16 P2: Server RAM replaces Engine process RAM)', () => {
  assert.match(liveView, /Server RAM \(dashboard\+router\)/);
  assert.doesNotMatch(liveView, /Engine process RAM/);
  assert.doesNotMatch(liveView, /Server \+ Dashboard RAM/);
});

// --- HF16 P1: multi-value card hierarchy (main value + side-line) -----------
test('HF16 P1: multi-value cards use .value.main with <small> and side-line', () => {
  assert.match(liveView, /class="value main num"/);
  const mains = [...liveView.matchAll(/class="value main num">([^<]+?)<small>([^<]+)<\/small>/g)];
  assert.ok(mains.length >= 5, `expected >= 5 main-value cards, got ${mains.length}`);
  // Secondary values render in .side-line (11px muted, existing class).
  assert.match(liveView, /class="side-line num"/);
  const sideLines = [...liveView.matchAll(/class="side-line num">([^<]+)<\/p>/g)].map((m) => m[1]);
  assert.ok(sideLines.some((s) => /last/.test(s)), 'Wall time secondary line shows last');
  assert.ok(sideLines.some((s) => /p95/.test(s)), 'Decode secondary line shows p95');
  assert.ok(sideLines.some((s) => /total/.test(s)), 'RAM available secondary line shows total');
  assert.ok(appCss.includes('.card .value.main'), 'app.css must define .card .value.main');
});

// --- HF16 Option B: two RAM cards (server + engine child) -------------------
test('HF16 Option B: two RAM cards — Server RAM and Engine RAM (child)', () => {
  assert.match(liveView, /Server RAM \(dashboard\+router\)/);
  assert.match(liveView, /Engine RAM \(child\)/);
  // Engine card reads ram.engine (snapshot.system.engine_rss_kb); fallback EM_DASH.
  assert.match(liveView, /\{ram\.engine\}/);
  assert.match(liveView, /VmRSS/);
});

test('ControlsView: daemon down disables all action buttons (E-16)', () => {
  // Source assertion: each enablement derivation must include the daemonDown gate.
  for (const name of ['startEnabled', 'stopEnabled', 'restartEnabled']) {
    const m = controlsView.match(new RegExp(`const ${name} = \\$derived\\(([^;]+?)\\);`));
    assert.ok(m, `${name} derivation must exist`);
    assert.match(m[1], /!daemonDown/, `${name} must gate on !daemonDown (daemon down disables it)`);
  }
  // The offline banner must not claim the daemon is operational.
  assert.doesNotMatch(controlsView, /control daemon and this tab are operational/);
  assert.match(controlsView, /control daemon is unreachable/);
});

test('controls.svelte.js holds no module-scope $state', () => {
  // Every $state() must sit inside the createControls() factory.
  assert.match(controlsSvelte, /export function createControls\(\)/);
  const factoryStart = controlsSvelte.indexOf('export function createControls()');
  assert.ok(factoryStart > -1);
  assert.doesNotMatch(controlsSvelte.slice(0, factoryStart), /\$state\(/);
  // No top-level mutable state: only the export function may exist.
  const topLevel = controlsSvelte
    .split('\n')
    .filter((line) => /^\s*(let|const|var)\s/.test(line) && !/^\s{2,}/.test(line));
  assert.deepEqual(topLevel, []);
});

// --- HF14: settings section (busy_strict + auto_switch toggles) -------------
test('ControlsView renders a Settings section with two Switch toggles', () => {
  assert.match(controlsView, /Settings/);
  const roots = [...controlsView.matchAll(/<Switch\.Root/g)];
  assert.equal(roots.length, 2, 'exactly two Switch.Root toggles (busy_strict, auto_switch)');
  assert.match(controlsView, /id="settings-busy-strict"/);
  assert.match(controlsView, /id="settings-auto-switch"/);
  // bits-ui Switch pattern (LiveView L114-120): onCheckedChange wiring, no on:click.
  assert.match(controlsView, /onCheckedChange=/);
});

test('ControlsView toggles read the settings flags and write through controls', () => {
  assert.match(controlsView, /controls\.settings/);
  assert.match(controlsView, /controls\.setSetting\(/);
  // The component loads the flags on mount (PUT then re-read lives in the core).
  assert.match(controlsView, /controls\.loadSettings\(\)/);
  // The rune wrapper must forward the core method, or mount throws TypeError.
  assert.match(controlsSvelte, /loadSettings:\s*\(\)\s*=>\s*core\.loadSettings\(\)/);
});

// --- 07-default-engine: Settings default-engine select ----------------------
test('ControlsView renders the Settings default-engine select with None first', () => {
  const select = controlsView.match(/<select\s+id="settings-default-engine"[\s\S]*?<\/select>/);
  assert.ok(select, '#settings-default-engine select must exist');
  assert.match(select[0], /aria-describedby="settings-default-engine-hint"/);
  assert.match(select[0], /disabled=\{!settingsEnabled\}/);
  assert.match(select[0], /value=\{defaultEngine\}/);
  assert.match(select[0], /onchange=\{onDefaultEngineChange\}/);
  const none = select[0].indexOf('<option value="">None</option>');
  assert.ok(none > -1, 'first option is value="" labelled None');
  assert.match(select[0], /\{#each catalog as name \(name\)\}/);
  assert.match(select[0], /<option value=\{name\}>\{name\}<\/option>/);
  assert.ok(select[0].indexOf('<option value="">None</option>') < select[0].indexOf('{#each catalog'), 'None precedes dynamic catalog options');
  assert.match(controlsView, /<label for="settings-default-engine">Default engine/);
});

test('ControlsView default-engine handler maps empty to null and resets to the server value', () => {
  assert.match(controlsView, /function onDefaultEngineChange\(event\)/);
  assert.match(controlsView, /controls\.setSetting\('default_engine', value === '' \? null : value\)/);
  assert.match(controlsView, /\.catch\(\(\) => \{\}\)\.finally\(\(\) => \{ select\.value = defaultEngine; \}\)/);
  assert.doesNotMatch(controlsView, /on:change/);
  assert.match(controlsView, /const catalog = \$derived\(Array\.isArray\(settings\?\.catalog\) \? settings\.catalog : \[\]\)/);
  assert.match(controlsView, /const defaultEngine = \$derived\(settings\?\.default_engine \?\? ''\)/);
  assert.match(controlsView, /const defaultEngineMissing = \$derived\(settings\?\.default_engine && !catalog\.includes\(settings\.default_engine\)\)/);
  assert.match(controlsView, /const settingsEnabled = \$derived\(!daemonDown\)/);
  const settingsEnabled = controlsView.match(/const settingsEnabled = \$derived\(([^;]+)\);/);
  assert.ok(settingsEnabled && !/busy/.test(settingsEnabled[1]), 'settingsEnabled must not be gated by busy');
});

test('ControlsView default-engine hint and bottom line are verbatim, with a disabled ghost option', () => {
  const hint = controlsView.match(/<p class="side-line" id="settings-default-engine-hint">([\s\S]*?)<\/p>/);
  assert.ok(hint, 'hint paragraph must exist');
  for (const needle of ['next boots', 'multi-entry', 'mock', 'Engine + Switch', 'not applied now']) {
    assert.ok(hint[1].includes(needle), `hint must contain ${needle}`);
  }
  assert.match(controlsView, /<option value=\{settings\.default_engine\} disabled>\{settings\.default_engine\} \(not installed\)<\/option>/);
  assert.match(controlsView, /\{#if defaultEngineMissing\}/);
  assert.match(controlsView, /Toggles apply immediately; the default engine applies at the next citri-server start\. All are persisted to the server conf\./);
  assert.doesNotMatch(controlsView, /Hot toggles — applied immediately/);
  assert.doesNotMatch(controlsView, /apply now/i);
  const handler = controlsView.match(/function onDefaultEngineChange\(event\) \{([\s\S]*?)\n  \}/);
  assert.ok(handler, 'onDefaultEngineChange handler must exist');
  assert.doesNotMatch(handler[1], /openConfirm/, 'default-engine handler must not confirm');
});

// --- HF15: per-backend engine table (IP/port/requests/uptime) ---------------
test('ControlsView renders a per-backend table with IP, port, requests, uptime columns', () => {
  assert.match(controlsView, /aria-label="Backend details"/);
  for (const header of ['Backend', 'IP', 'Port', 'Requests', 'Uptime', 'State']) {
    assert.match(controlsView, new RegExp(`<th>${header}</th>`), `missing column ${header}`);
  }
  // Rows come from the status payload backends; IP is the constant child bind.
  assert.match(controlsView, /\{#each backends as b/);
  assert.match(controlsView, /127\.0\.0\.1/);
  assert.match(controlsView, /b\.requests/);
  assert.match(controlsView, /fmtUptime/);
});

// --- 08-05: switch progress panel (Q8.7 / 08-UI-SPEC §1-3) -------------------
test('08-05: progress panel markup, placement, and failed-only log tail', () => {
  assert.match(controlsView, /<section class="progress-panel" aria-label="Switch progress">/);
  assert.match(controlsView, /\{#each journal as e, idx \(idx \+ ':' \+ e\.ts \+ ':' \+ e\.step\)\}/);
  assert.match(controlsView, /progressBackend\.phase === 'failed'/);
  assert.match(controlsView, /<pre class="log-tail">\{logTail\}<\/pre>/);
  assert.match(controlsView, /Phase: \{enginePhaseLabel\(progressBackend\.phase\)\} · \{fmtUptime\(progressBackend\.phase_elapsed\)\}/);
  assert.match(controlsView, /\{timeLabel\(e\.ts\)\} \{stepLabel\(e\.step\)\}/);
  assert.match(controlsView, /Switch progress — \{progressBackend\.backend\}/);
  // No aria-live anywhere in the component (1 s poll must not announce).
  assert.doesNotMatch(controlsView, /aria-live/);
  // Placement: immediately after the Engine unit hint, before the error banner.
  const hint = controlsView.indexOf('id="controls-backend-hint"');
  const panel = controlsView.indexOf('<section class="progress-panel"');
  const error = controlsView.indexOf('{#if errorText}');
  assert.ok(hint > -1 && panel > -1 && error > -1, 'hint, panel, and error banner must exist');
  assert.ok(hint < panel && panel < error, `panel must sit between hint(${hint}) and error banner(${error})`);
});

test('08-05: progress panel imports and whitelisted helpers', () => {
  const importLine = controlsView.match(/import \{[^}]+\} from '#lib\/derive\.js'/);
  assert.ok(importLine, 'derive.js import line must exist');
  for (const name of ['enginePhaseLabel', 'stepLabel', 'isTransientPhase', 'fmtUptime', 'timeLabel']) {
    assert.ok(importLine[0].includes(name), `derive import must include ${name}`);
  }
  assert.doesNotMatch(importLine[0], /\bisTransient\b(?!\w)/, 'must import isTransientPhase, not isTransient');
  // Hidden until a journal entry or log_tail exists on the focus backend.
  assert.match(controlsView, /\{#if progressBackend && \(journal\.length > 0 \|\| logTail !== ''\)\}/);
  assert.match(controlsView, /const journal = \$derived\(Array\.isArray\(progressBackend\?\.journal\) \? progressBackend\.journal : \[\]\)/);
  assert.match(controlsView, /const logTail = \$derived\(typeof progressBackend\?\.log_tail === 'string' \? progressBackend\.log_tail : ''\)/);
  // Focus precedence: transient, then selected, then active (backendName), then null.
  const progress = controlsView.match(/const progressBackend = \$derived\(([\s\S]*?)\n  \);/);
  assert.ok(progress, 'progressBackend derivation must exist');
  const order = [
    progress[1].indexOf('isTransientPhase(b.phase)'),
    progress[1].indexOf('b.backend === selected'),
    progress[1].indexOf('b.backend === backendName'),
    progress[1].indexOf('null')
  ];
  assert.ok(order.every((i) => i > -1), `progressBackend predicates missing: ${order}`);
  assert.ok(order[0] < order[1] && order[1] < order[2] && order[2] < order[3], 'precedence must be transient → selected → active → null');
  // Phase/step never used raw as text or class outside the whitelisted helpers.
  assert.doesNotMatch(controlsView, /\$\{b\.phase\}/);
  assert.doesNotMatch(controlsView, /\$\{e\.step\}/);
  assert.doesNotMatch(controlsView, /\$\{progressBackend\.phase\}/);
  assert.doesNotMatch(controlsView, /class="[^"]*\{e\.step\}/);
  assert.doesNotMatch(controlsView, /class="[^"]*\{b\.phase\}/);
  // phase_elapsed only from the server field; no browser-clock tick.
  assert.doesNotMatch(controlsView, /setInterval/);
});

test('08-05: app.css gains only .progress-panel and .log-tail, no new tokens', () => {
  assert.ok(appCss.includes('.progress-panel'), 'app.css must contain .progress-panel');
  assert.ok(appCss.includes('.log-tail'), 'app.css must contain .log-tail');
  const panel = appCss.match(/\.progress-panel \{([\s\S]*?)\}/);
  const tail = appCss.match(/\.log-tail \{([\s\S]*?)\}/);
  assert.ok(panel && tail, 'both progress selectors must have a rule body');
  assert.match(panel[1], /border-left: 4px solid var\(--info\)/);
  assert.match(tail[1], /overflow: auto/);
  assert.match(tail[1], /max-height: 12rem/);
  // No new palette token: the token block is exactly the known theme names.
  const tokenNames = [...appCss.matchAll(/(--[a-z-]+)\s*:/g)].map((m) => m[1]);
  assert.deepEqual([...new Set(tokenNames)].sort(), [
    '--badge-danger-text', '--badge-info-text', '--badge-secondary-text',
    '--badge-success-text', '--badge-warning-text', '--bg', '--border',
    '--card', '--color-bg', '--color-border', '--color-card', '--color-danger',
    '--color-fg', '--color-info', '--color-juice', '--color-muted',
    '--color-success', '--color-warning', '--danger', '--fg', '--grid',
    '--info', '--juice', '--muted', '--success', '--warning'
  ]);
});
