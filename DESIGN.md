---
name: Citri Dashboard
description: Live engine monitor — instrument-panel design system "Blueprint Signal" (dark default, light override)
colors:
  bg: "#071426"
  card: "#0D213D"
  fg: "#EAF3FF"
  muted: "#A6BED8"
  border: "#2C4C73"
  info: "#62C8FF"
  success: "#4CE0B3"
  danger: "#FF7A9C"
  warning: "#FFC857"
  juice: "#FFD447"
  badge-text: "#04101F"
  bg-light: "#E8F0F8"
  card-light: "#F5F9FD"
  fg-light: "#0C2340"
  muted-light: "#455F7E"
  border-light: "#A9C2DC"
  info-light: "#0B5FA5"
  success-light: "#0B7556"
  danger-light: "#B31F4B"
  warning-light: "#8A5400"
  juice-light: "#C78A00"
  badge-text-light: "#FFFFFF"
typography:
  body:
    fontFamily: "ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: "1.5"
  headline:
    fontFamily: "ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace"
    fontSize: "18px"
    fontWeight: 700
    letterSpacing: "0.2em"
  cardTitle:
    fontFamily: "ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace"
    fontSize: "11px"
    fontWeight: 600
    letterSpacing: "0.16em"
  label:
    fontFamily: "ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace"
    fontSize: "10px"
    fontWeight: 400
    letterSpacing: "0.12em"
  value:
    fontFamily: "ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace"
    fontSize: "15px"
    fontWeight: 600
  valueMain:
    fontFamily: "ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace"
    fontSize: "20px"
    fontWeight: 700
    lineHeight: "1.2"
rounded:
  card: "2px"
  pill: "999px"
spacing:
  card-padding: "14px"
  grid-gap: "12px"
  section-gap: "20px"
components:
  card:
    backgroundColor: "{colors.card}"
    textColor: "{colors.fg}"
    rounded: "{rounded.card}"
    padding: "{spacing.card-padding}"
  badge-success:
    backgroundColor: "{colors.success}"
    textColor: "{colors.badge-text}"
    rounded: "{rounded.card}"
    padding: "2px 8px"
  button-primary:
    backgroundColor: "{colors.card}"
    textColor: "{colors.fg}"
    rounded: "{rounded.card}"
    padding: "8px 16px"
---

# Design System: Citri Dashboard

## Overview

**Creative North Star: "Blueprint Signal" — a cobalt instrument panel.**

The dashboard reads as an instrument cluster, not a web page: every surface is an
instrument panel (card) wired into a faint blueprint grid drawn directly on the
background. One cobalt signal color (`--info`) marks structure and state; status
colors (success / danger / warning) appear only in badges, rails, and the lemon
gauge. Everything is monospace, uppercase, letter-spaced, and tabular where
numbers align — the vocabulary of a machine readout. Dark is the default theme
(PO directive); light is a full-override twin palette, not an inversion.

Density is high but disciplined: 13px body, 10–11px micro-labels, 2px radius,
1px borders, no shadows. Depth is conveyed by tonal layering (`--bg` wells inside
`--card` panels) and by accent rails, never by blur or drop shadow — the single
sanctioned exception is the cold-prefill frost scoped to the citron gauge
enclosure.

**Key Characteristics:**
- Cobalt-on-navy instrument palette, exact twin palettes for dark/light.
- All-monospace type; uppercase + letter-spacing carries hierarchy, not size.
- Flat: 1px borders, 2px radius, accent rails instead of shadows.
- `--info` is the structural accent; status colors are for state only.
- Blueprint grid on `--bg` (24px page, 10px gauge well).
- Signature component: the Citron lemon gauge (SVG juice level, drops ↔ snowflakes).

## Colors

The palette is instrument-panel cobalt: one structural accent, four state colors,
one whimsical accent, all on near-navy neutrals. Both themes are exact twins —
same hue relationships, recalibrated luminance.

### Dark (default — `html[data-theme="dark"]`)
- **Panel Navy** (`bg` #071426): page background; carries the blueprint grid.
- **Instrument Card** (`card` #0D213D): all panels, wells raised one step.
- **Readout White** (`fg` #EAF3FF): all primary text.
- **Panel Grey** (`muted` #A6BED8): labels, side-lines, secondary text.
- **Wire Blue** (`border` #2C4C73): all 1px borders; secondary badge fill.
- **Cobalt Signal** (`info` #62C8FF): rails, tab selection, links, focus rings, frost.
- **Mint OK** (`success` #4CE0B3): success badges, Start button, decode text.
- **Alarm Rose** (`danger` #FF7A9C): danger badges, Stop, errors, tool-call phase.
- **Amber Caution** (`warning` #FFC857): warning badges, thinking phase, Restart.
- **Lemon Juice** (`juice` #FFD447): gauge fill and queue drops only.

### Light (`html[data-theme="light"]`)
- **Daylight Paper** (`bg-light` #E8F0F8) / **Morning Card** (`card-light` #F5F9FD).
- **Ink Navy** (`fg-light` #0C2340) / **Slate Note** (`muted-light` #455F7E).
- **Wire Silver** (`border-light` #A9C2DC).
- **Deep Cobalt** (`info-light` #0B5FA5) / **Forest OK** (`success-light` #0B7556).
- **Berry Alarm** (`danger-light` #B31F4B) / **Bronze Caution** (`warning-light` #8A5400).
- **Amber Juice** (`juice-light` #C78A00).

### Named Rules
**The Fixed Badge Text Rule.** Filled badges never use `--fg` for text. Each
badge variant uses its paired `--badge-*-text` value (near-black #04101F on dark
theme fills; white on light theme fills) — the pair is part of the token set and
must never be swapped for contrast by hand.

**The One Signal Rule.** `--info` is structure: rails, selected tab, focus,
cold rows, prefill. It is never used for success or error. Status colors only
ever encode state.

## Typography

**Family:** single stack — `ui-monospace, 'SFMono-Regular', Menlo, Consolas, monospace`.
Hierarchy is carried by size, weight, uppercase, and letter-spacing; there is no
second family.

**Character:** machine readout. Numbers are data (`.num` → `font-variant-numeric:
tabular-nums` everywhere values align); labels are engraved panel captions.

### Hierarchy
- **Headline** (700, 18px, +0.2em, uppercase): page title in `.head` only.
- **Card title** (600, 11px, +0.16em, uppercase, `--info`): `.card h2`.
- **Label** (400, 10px, +0.12em, uppercase, `--muted`): `.label`, table heads
  (10px, +0.1em), badge text (10px, 600, +0.12em).
- **Value** (600, 15px): grid cell values; **Value main** (700, 20px / 1.2):
  hero metric per card, with `small` (11px, 400, `--muted`) qualifiers.
- **Body** (400, 13px / 1.5): descriptive text, table cells (11px), side-lines
  (11px, `--muted`).

### Named Rules
**The Tabular Rule.** Any number that updates, aligns, or appears in a table is
rendered inside `.num` (tabular numerals). Free-prose numbers do not exist in
this system.

## Layout

Single column of panels: `main` is centered, max-width 1200px, padding 24px 20px,
flex column with 20px section gap. Inside panels, CSS grid with 12px gap:
- `.cards`: `repeat(auto-fit, minmax(150px, 1fr))` — KPI rows (Live, Info).
- `.pair`: 1 column; two equal columns ≥900px — Work-in-progress + Cumulative.
- `.cum-grid`: fixed 2-column value grid inside the Cumulative card.
- `.head`: full-width header panel; content left, badges right — `flex-wrap:
  wrap` so badges drop below the title on narrow screens.

Responsive: no fixed breakpoints except 900px (`.pair`); the auto-fit card grid
and scrollable table wrappers (`.table-wrap`) carry everything else.

## Elevation & Depth

Flat by doctrine. No drop shadows anywhere. Depth is conveyed by:

- **Tonal layering:** `--bg` wells inside `--card` panels (gauge well, log tail,
  inputs, selected rows).
- **Accent rails:** instrument wiring. Cards get a 2px `--info` top rail; the
  header and all alert/confirm/progress panels get a 4px left rail — `--info`
  normally, `--danger` for destructive confirm/error panels.
- **Frost exception:** cold-prefill frost (`inset` box-shadow + conic/radial
  gradients + sheen sweep) is scoped to the citron gauge enclosure only — never
  whole cards (PO correction: whole-card blur made the WIP card illegible).

## Shapes

Radius is 2px everywhere — panels, badges, buttons, inputs, tabs. The single
exception is the 999px pill for the drops switch (36×20 track, 14px knob).
Borders are uniformly 1px `--border`; rails are the only thicker strokes.
Silhouette: rectangular readouts with a colored rail, never floating rounded
cards.

## Components

### Cards / instrument panels
- `--card` fill, 1px `--border` border, 2px radius, 2px `--info` top rail,
  14px padding. `h2` = card title style; `.label` + `.value` cell pattern
  (label above, value below); `.side-line` = muted 11px footnote under values.

### Header (`.head`)
- 1px border + **4px `--info` left rail** (not top), 14px 16px padding, h1 +
  muted uppercase subtitle left; `.ui-btn` actions and stacked badges right.

### Badges
- 10px / 600 / uppercase / +0.12em, 2px 8px padding, 2px radius. Five variants:
  success, danger, warning, info (filled with Fixed Badge Text pairs),
  secondary (wire-blue fill, `--fg` text). Big variant `.big-badge` (14px,
  6px 14px) inside state banners.

### Tabs (`.tabs`)
- Bottom-ruled row of squared triggers: 1px border, no bottom border, 11px/600/
  uppercase/+0.16em, 9px 18px padding, `--muted` → `--fg` on hover; selected =
  cobalt fill + badge-info text, drops 1px over the rule. `margin-right: -1px`
  collapses shared edges. bits-ui Tabs for the dashboard views; the Backends
  picker in Info reuses the same visual stencil with roving-tabindex keyboard
  support.

### Buttons
- **`button.ui-btn`** (compact): `--card` fill, 1px border, 2px radius, 11px
  uppercase +0.1em, 4px 12px, min 24px hit area; hover raises border to `--info`.
- **`.btn`** (actions): same surface, 12px/600, 8px 16px, min-height 32px.
  Variants keep the fill and tint text/border (`success`/`danger`/`warning`);
  on hover the fill swaps to the state color with its badge-text pair.
  Disabled: 0.4 opacity, not-allowed cursor. Destructive confirm buttons stay
  filled-style `.btn.danger`.

### Inputs
- `--bg` fill, 1px border, 2px radius, 11px font, 3px 6px, min-height 24px
  (`.controls select/input`); login card inputs are 8px 10px. Focus =
  global `:focus-visible` 2px `--info` outline with 2px offset.

### State banners / confirm panels
- `.state-banner`: 1px border panel on `--bg` with big badges + detail text.
- `.inline-confirm` / `.err-banner`: `--card` fill, 1px border, **4px
  `--danger` left rail**, 2px radius; `.settings-section` / `.progress-panel`
  use the same panel with a 4px `--info` left rail.
- `.log-tail`: `--bg` well, 1px border, 11px, pre-wrap, max-height 12rem.

### Switch (`.drops-pill`)
- 36×20 wire-blue pill, 14px `--card` knob; checked = cobalt fill, knob slides
  16px (0.15s ease). `::after` inset -4px extends the hit area ≥24×24.

### Signature: Citron gauge (Citron.svelte)
- SVG lemon: `--card` pulp, `--juice` (phase-tinted) fill level with two
  counter-running wave paths, 3px peel outline, white shine, `--success` leaf.
- Busy = falling juice drops + ripples; cold-prefill = falling six-arm
  snowflakes in `--info`; frost sheen on the well. Drops return when frost ends.
  `role="progressbar"` with full ARIA value set.

## Motion

- Durations: 0.2s (phase fade, `.phase-fade`), 0.15s (switch knob), 0.6s ease
  (gauge level), 1.5s (drop/flake cycles), 2.2s/3.4s linear infinite (waves),
  5.5s linear infinite (frost sheen).
- Easings: `ease` for UI transitions; `linear` only for ambient loops.
- Counter animation: rAF ease-out cubic, 1.6s; phase changes crossfade 200ms.
- **Reduced motion is absolute:** `prefers-reduced-motion` zeroes every
  transition/animation and hides drops/flakes entirely.

## Do's and Don'ts

### Do:
- **Do** use the theme tokens (`var(--info)`, `var(--muted)`…) — never raw hex.
- **Do** keep the badge text pairs exactly as tokenized (Fixed Badge Text Rule).
- **Do** put numbers in `.num` and uppercase+letter-spacing on micro-labels.
- **Do** use rails for alert semantics: `--danger` left rail = destructive/
  error, `--info` left rail = informational/progress.
- **Do** theme browser surfaces from the palette (selection, focus, carets).

### Don't:
- **Don't** introduce drop shadows or blur outside the citron frost scope.
- **Don't** exceed 2px radius (except the 999px switch pill).
- **Don't** add a second type family, and don't set sentence-case micro-labels.
- **Don't** use `--info` for success/error or vice versa (One Signal Rule).
- **Don't** apply the frost to whole cards — gauge enclosure only.
- **Don't** add component-library styling (DaisyUI etc.) — this system is
  hand-rolled tokens + bits-ui primitives only (HF13 decision).
- **Don't** animate under `prefers-reduced-motion: reduce`.
