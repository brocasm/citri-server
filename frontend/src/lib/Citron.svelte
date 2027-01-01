<script>
  // Lemon gauge — verbatim SVG geometry/copy from themes/orch-free-2/index.html
  // (reference monitor_page.rb). Palette mapped to Blueprint Signal tokens.
  let {
    pct = 0,
    ariaLabel = 'idle 0%',
    ariaNow = '0',
    ariaValuetext = null,
    phaseColor = 'var(--muted)',
    dropsActive = false,
    activeCold = false
  } = $props();

  const levelTransform = $derived(`translate(0,${300 - (195 * pct) / 100})`);
  // Juice drops are the default ambient animation while the engine is busy;
  // a cold-cache prefill swaps them for falling snowflakes, and drops return
  // when the frost ends (PO correction 2027-01-01, reverting a26aaa4).
  const dropState = $derived(dropsActive && !activeCold ? 'running' : 'paused');
  const dropVisibility = $derived(dropsActive && !activeCold ? 'visible' : 'hidden');
  const flakeState = $derived(activeCold ? 'running' : 'paused');
  const flakeVisibility = $derived(activeCold ? 'visible' : 'hidden');
  // Six-arm snowflake: 3 crossing strokes (0°, 60°, 120°) + branch ticks on
  // the vertical arm.
  const FLAKE_PATH = 'M0 -10 L0 10 M-8.66 -5 L8.66 5 M8.66 -5 L-8.66 5 M-3 -6.5 L0 -4.5 3 -6.5 M-3 6.5 L0 4.5 3 6.5';
</script>

<svg
  viewBox="150 70 380 375"
  role="progressbar"
  aria-valuemin="0"
  aria-valuemax="100"
  aria-valuenow={ariaNow}
  aria-valuetext={ariaValuetext}
  aria-label={ariaLabel}
  class="lemon"
  style={`--citron-juice: ${phaseColor}; --citron-peel: ${phaseColor}; --citron-juice-dark: color-mix(in srgb, ${phaseColor} 60%, black)`}
>
  <defs>
    <clipPath id="citron-clip">
      <path d="M186 200 C200 190 220 170 245 140 C285 100 395 100 435 140 C460 170 480 190 494 200 C480 210 460 230 435 260 C395 300 285 300 245 260 C220 230 200 210 186 200 Z" />
    </clipPath>
  </defs>
  <path d="M186 200 C200 190 220 170 245 140 C285 100 395 100 435 140 C460 170 480 190 494 200 C480 210 460 230 435 260 C395 300 285 300 245 260 C220 230 200 210 186 200 Z" class="pulp" />
  <g clip-path="url(#citron-clip)">
    <g class="level" id="juice" transform={levelTransform}>
      <path class="wv2 juice-dark" d="M100 4 q20 -8 40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 V230 H100 Z" />
      <path class="wv1 juice" d="M100 0 q20 -8 40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 t40 0 V230 H100 Z" />
    </g>
  </g>
  <path d="M186 200 C200 190 220 170 245 140 C285 100 395 100 435 140 C460 170 480 190 494 200 C480 210 460 230 435 260 C395 300 285 300 245 260 C220 230 200 210 186 200 Z" class="peel" />
  <path d="M258 160 C272 142 296 130 322 126" class="shine" />
  <path d="M338 112 C338 92 362 82 388 86 C382 106 362 116 338 112 Z" class="leaf" />
  <path d="M338 112 C350 104 364 96 380 90" class="vein" />
  <!-- Juice drops: default state (busy, no cold cache). -->
  <g id="drops-group" style={`--drop-state: ${dropState}; visibility: ${dropVisibility};`}>
    <g transform="translate(305,286)">
      <path class="drop" d="M0 0 C5 8 8 12 8 17 A8 8 0 0 1 -8 17 C-8 12 -5 8 0 0 Z" style="animation-delay: 0s;" />
    </g>
    <ellipse class="rip" cx="305" cy="372" rx="16" ry="3.5" style="animation-delay: 0s;" />
    <g transform="translate(345,290)">
      <path class="drop" d="M0 0 C5 8 8 12 8 17 A8 8 0 0 1 -8 17 C-8 12 -5 8 0 0 Z" style="animation-delay: 0.8s;" />
    </g>
    <ellipse class="rip" cx="345" cy="376" rx="16" ry="3.5" style="animation-delay: 0.8s;" />
    <g transform="translate(384,284)">
      <path class="drop" d="M0 0 C5 8 8 12 8 17 A8 8 0 0 1 -8 17 C-8 12 -5 8 0 0 Z" style="animation-delay: 1.6s;" />
    </g>
    <ellipse class="rip" cx="384" cy="370" rx="16" ry="3.5" style="animation-delay: 1.6s;" />
  </g>
  <!-- Snowflakes: cold-cache frost only; drops return when it ends. -->
  <g id="flakes-group" style={`--flake-state: ${flakeState}; visibility: ${flakeVisibility};`}>
    <g transform="translate(305,286)">
      <path class="flake" d={FLAKE_PATH} style="animation-delay: 0s;" />
    </g>
    <g transform="translate(345,290)">
      <path class="flake" d={FLAKE_PATH} style="animation-delay: 0.8s;" />
    </g>
    <g transform="translate(384,284)">
      <path class="flake" d={FLAKE_PATH} style="animation-delay: 1.6s;" />
    </g>
  </g>
</svg>

<style>
  .lemon {
    width: 100%; max-width: 165px; height: auto; display: block;
    --citron-pulp: var(--card); --citron-peel: var(--citron-peel, var(--juice));
    --citron-juice-dark: var(--citron-juice-dark, var(--warning)); --citron-leaf: var(--success);
  }
  .lemon .pulp { fill: var(--citron-pulp); }
  .lemon .peel { fill: none; stroke: var(--citron-peel); stroke-width: 3; stroke-linejoin: round; }
  .lemon .juice { fill: var(--citron-juice); }
  .lemon .juice-dark { fill: var(--citron-juice-dark); }
  .lemon .shine { fill: none; stroke: #fff; stroke-width: 5; stroke-linecap: round; opacity: 0.7; }
  .lemon .leaf { fill: var(--citron-leaf); stroke: var(--bg); stroke-width: 1.5; stroke-linejoin: round; }
  .lemon .vein { fill: none; stroke: var(--bg); stroke-width: 1.5; stroke-linecap: round; }
  .lemon .level { transition: transform 0.6s ease; }
  .lemon .wv1 { animation: wv 2.2s linear infinite; }
  .lemon .wv2 { animation: wv 3.4s linear infinite reverse; }
  @keyframes wv { to { transform: translateX(-80px); } }
  .lemon .drop {
    fill: var(--citron-juice); stroke: var(--citron-peel); stroke-width: 1;
    transform-origin: 0 0; transform: scale(0);
    animation: dr 1.5s infinite;
    animation-play-state: var(--drop-state, paused);
  }
  @keyframes dr {
    0% { transform: scale(0); opacity: 1; animation-timing-function: ease-out; }
    25% { transform: scale(1); opacity: 1; animation-timing-function: ease-in; }
    85% { transform: translateY(78px) scale(1); opacity: 1; }
    100% { transform: translateY(84px) scale(0.6); opacity: 0; }
  }
  .lemon .rip {
    fill: none; stroke: var(--citron-peel); stroke-width: 1.5;
    transform-box: fill-box; transform-origin: center; opacity: 0;
    animation: rp 1.5s infinite;
    animation-play-state: var(--drop-state, paused);
  }
  @keyframes rp {
    0%, 80% { opacity: 0; transform: scale(0.2); }
    84% { opacity: 0.8; }
    100% { opacity: 0; transform: scale(1.5); }
  }
  .lemon .flake {
    fill: none; stroke: var(--info); stroke-width: 1.4; stroke-linecap: round;
    transform-origin: 0 0; opacity: 0;
    animation: sf 1.5s infinite;
    animation-play-state: var(--flake-state, paused);
  }
  @keyframes sf {
    0% { transform: translateY(0) translateX(0) rotate(0deg) scale(0.6); opacity: 0; animation-timing-function: ease-out; }
    12% { opacity: 0.9; }
    30% { transform: translateY(24px) translateX(3px) rotate(45deg) scale(1); }
    60% { transform: translateY(50px) translateX(-3px) rotate(100deg) scale(1); animation-timing-function: linear; }
    100% { transform: translateY(84px) translateX(0) rotate(160deg) scale(0.8); opacity: 0; }
  }
  @media (prefers-reduced-motion: reduce) {
    .lemon .wv1, .lemon .wv2, .lemon .drop, .lemon .rip, .lemon .flake { animation: none; }
    /* State-driven decoration: reduced motion hides both groups entirely. */
    .lemon .drop, .lemon .rip, .lemon .flake { opacity: 0; }
    .lemon .level { transition: none; }
  }
</style>
