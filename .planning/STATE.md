---
gsd_state_version: "1.0"
milestone: v1.0
milestone_name: Live dashboard
status: executing
last_updated: "2027-01-01T12:30:00.000Z"
state_head: c341da9
progress:
  total_phases: 16
  completed_phases: 7
  total_plans: 2
  completed_plans: 1
last_activity: 2027-01-01
current_phase: 14
current_phase_name: Loop guard attribution + fragmented egress
stopped_at: Phase 13 merged on dev (c341da9); Phase 14 planning starting on feat/phase14-loop-guard
last_activity_desc: Phase 13 recorder/live-contract merged on dev; Phase 14 planning dispatch
---

# STATE.md — citri-dashboard

## Quick Tasks Completed

| # | Description | Date | Commit | Status | Directory |
| --- | ------------- | ------ | -------- | -------- | ----------- |
| 1 | 261223-eei · Clean dashboard shutdown with active SSE subscribers (`dcefb24`, 77 runs / 1009 assertions green; PO gate pending: deploy + live verification) | 2026-12-23 | — | — | — |
| 2 | 261224-hf14-settings · HF14 settings busy_strict + auto_switch hot-toggle with conf persistence (`d1b88e5`, 310 runs / 1949 assertions green; auto_switch behavioral, toggles UI; PO gate: live deploy) | 2026-12-24 | — | — | — |
| 3 | q-hf15 · HF15 controls IP/port/requests/uptime per engine (`30b587d`, 322 runs / 1998 assertions green; option b enrichissement direct Router::Server, table frontend) | 2026-12-24 | — | — | — |
| 4 | q-hf16 · HF16 refacto proposal report-only (`da93a62`, 190 lignes; P1 hiérarchie cartes + P2 rename RAM Server; PO gate avant implémentation) | 2026-12-24 | — | — | — |
| 5 | q-hf16-impl · HF16 impl cards hierarchy + Server/Engine RAM split (`4219029`, 325 runs / 2002 assertions green; engine_rss_reader child .ru, 2 cartes RAM) | 2026-12-25 | — | — | — |
| 6 | q-hf18 · HF18 WIP pieces→tokens + phase color peel/juice-dark (`1cf4b02`, 107 frontend / 325 ruby green; color-mix dérivé phaseColor) | 2026-12-25 | — | — | — |
| 7 | q-hf19 · HF19 stats Mio/Kio/Bio/Tio (`2604d4a`, 111 frontend / 325 ruby green; totalsView+RequestsView, contextInfo exact) | 2026-12-25 | — | — | — |
| 8 | q-hf17 · HF17 queued counter routeur + draft issue upstream (`36a49ed`, 329 runs / 2008 assertions green; carte Queued, draft non publié gate PO) | 2026-12-25 | — | — | — |
| 9 | q-hf21 · HF21 cookbook multi-distro + mock engine + fix autoup logger (`4965878`, 334 runs / 2023 assertions green; 9/9 images, 5 images validées run réel) | 2026-12-25 | — | — | — |
| 270101-gq2 | Fix issue #31 loop guard: tour-scoped ingress fingerprinting (false positive), warning/triggered states per mode, /control/status loop_guard observability (544 runs vs baseline, no regressions) | 2027-01-01 | dfe87b3 | complete | [270101-gq2-issue31-loop-guard-false-positive](./quick/270101-gq2-issue31-loop-guard-false-positive/) |

## Phase 3 — CI Release Automation (Planned 2026-12-23)
- ROADMAP Phase 3 added (R-07..R-11): CI builds frontend+gem at release; GitHub Releases artifact primary, RubyGems optional later.
- Decisions: merge on main = publish gate (PO); gpu-box stays `gem build --local` from repo; Gitea Actions enabled.
- Planner dispatched (combo-reasoning) for `.planning/phases/ci-release-automation/PLAN.md`.
- PO decisions confirmed 2026-12-23: ui-phase/sketch steps OMITTED for Phase 3 (no UI surface); patch bump AUTOMATIC on every merge to main; Phase 3 launches only AFTER Phase 2 is fully complete (R-04..R-06 pending).

## Phase 2 — Engine Controls (Completed 2026-12-23)
- Waves 1-4 merged (dev f1502f1); review REQUEST-CHANGES corrected; deployed on gpu-box.
- Post-install incident 2026-12-23: engine units lacked DASHBOARD_DIR (crash-loop) + token root-owned (EACCES) + StartLimit in [Service]. Fixed live on cachyos; repo follow-up commits 15e36ec + a444e29 on dev. Incident documented in 02-VERIFICATION.md.

## Phase 4 — Configuration sans variables d'environnement (Completed 2026-12-24)
- ROADMAP Phase 4 added (R-12..R-16), PO-approved direction: no env vars for config.
- Three classes: (1) engine params hardcoded in .ru, (2) shared install conf file for installation values (bash-sourceable + ruby-readable), (3) paths auto-derived from script location.
- Planner dispatched (omnisleev/combo-reasoning); research skipped — scope fully characterized by incident audit.
- Waves 1-3 merged on dev (d2b962c), review APPROVE (3 MINOR fixed), suite 193 runs / 1515 assertions green.
- Deployed on gpu-box 2026-12-24: gem citri-server-0.1.0 installed, install.conf written, units regenerated; /monitor 200, /metrics 200, chat inference verified end-to-end (PO gate closed by PM verification on cachyos).

## Rename gem citri-dashboard → citri-server (2026-12-24)
- PO validated; merged on dev (9b36a12): gemspec, README, AGENTS.md, messages, systemd template, frontend build version. Suite green on dev (193/1515).
- Repos renamed by PO on Gitea (Grevire/citri-server) + GitHub (brocasm/citri-server); local remotes updated; dev pushed to Gitea.
- gpu-box: /home/deploy/citri-server-live, units updated, gem reinstalled.

## Phase 3 — CI Release Automation (Completed 2026-12-24)
- Waves 1-3 merged on dev (ce6734a): build untracked + README release docs (854dd9a), Gitea Actions ci.yml + release.yml (45b8fd9), GitHub Actions release.yml + local sim (ce6734a).
- Suite green on dev with rebuilt build (193 runs / 1515 assertions). Frontend 79 tests. YAML parses verified. Local release sim passed (gem contains build/index.html, guard fails correctly without build).
- PO checkpoints remaining: P3 real tag run on main (first merge), P4 real PR gate run, P5 main branch protection. Secrets in place: CI_GITEA_TOKEN (=RELEASE_TOKEN) + GH_MIRROR_TOKEN on Gitea repo.

## Phase 11 — Auto-update workflow (Executing 2026-12-29)
- Formal retrospective phase artifacts created on `fix/auto-update-workflow`
  (worktree `auto-update-workflow`): `.planning/phases/11-autoupdate-workflow/11-CONTEXT.md`
  and `11-PLAN.md`.
- PO green light 2026-12-29 for all 4 eval decisions incl. OpenRC respawn; no
  third service; explicit step+target logs; `audit.jsonl` code-only;
  rollback/socket-activation/broker out of scope per brainstorm.
- Executor running serial mono-slot: trap hardening, restart-requested + VERSION
  boot logs, per-step/outcome update logs with widened stderr, OpenRC respawn,
  frontend error codes, CHANGELOG, TDD tests.
- Planner made no production code changes; no push/PR/merge. Release/deploy
  remains PO gate.

## Phase 13 — Recorder/live contract (Completed 2027-01-01)
- Merged on dev (c341da9, merge of feat/recorder-live-contract @ 97f83cf + dev reconciliation).
- Plan 13-PLAN.md checked (PASSED after 1 revision), executed TDD, reviewed (APPROVE WITH NOTES, WARNING fixed 67e9a8a).
- Independent verification: recorder 56 runs/676 assertions, sse 14/90, router 88/459, router_loop_guard 11/65 — all green on merged tree (Docker ruby:3.3).
- CHANGELOG conflict resolved (Unreleased entries kept above v0.1.15). Worktree + branch cleaned.

## Phase 14 — Loop guard attribution + fragmented egress (Planning 2027-01-01)
- Scope from PR #30 audit: request-ID correlation for loop-guard badges (R-63),
  honest annotation scope for buffered completions (R-64), egress carry buffer for
  fragmented SSE/JSON frames (R-65). Context: .planning/phases/14-loop-guard-attribution/14-CONTEXT.md.
- Worktree: .worktrees/phase14-loop-guard on feat/phase14-loop-guard (base c341da9).

## Phase 14 — Loop guard attribution + fragmented egress (Completed 2027-01-01)
- Merged on dev (ad24357). Plan checked (PASSED after 1 revision), executed TDD (f1a3794, 3b95c6c, 72f5837), reviewed APPROVE WITH NOTES (0 blockers, 2 warnings; W1 Gemfile.lock reverted, W2 unbounded @carry hold tracked as follow-up).
- Independent verification on merged dev: loop_guard 17/109, router 93/533, sse 14/90, recorder 56/676 — all green. Worktree + branch cleaned.

## Phase 15 — Settings batch atomicity (Planning 2027-01-01)
- Scope: R-66 batch write path (prefer stage-all-then-commit), R-67 partial-failure tests. Context: .planning/phases/15-settings-atomicity/15-CONTEXT.md.
- Worktree: .worktrees/phase15-settings on feat/phase15-settings (base ad24357).

## Phase 15 — Settings batch atomicity (Completed 2027-01-01)
- Merged on dev (2c09046). Plan checked (PASSED after 1 revision), executed TDD (7c0a93f, a1bb3b8, b8987ce), reviewed APPROVE WITH NOTES (0 blockers, 1 WARNING — test redesign recorded as SUMMARY deviation 3; Gemfile.lock residue reverted).
- Independent verification on merged dev: config 30/225, server 127/549, router 94/542 — all green. set_key byte-identical (zero deleted lines in config.rb diff). Worktree + branch cleaned.

## Phase 16 — Static route hardening + docs reconciliation (Planning 2027-01-01)
- Scope: R-68 static route hardening (extensionless .html resolution, null-byte rescue, containment preserved), R-69 docs reconciliation of six conflicting docs (public-docs doctrine: no Gitea/private infra). Context: .planning/phases/16-static-route-docs/16-CONTEXT.md.
- Worktree: .worktrees/phase16-static-route on feat/phase16-static-route (base 2c09046).

## Phase 16 — Static route hardening + docs reconciliation (Completed 2027-01-01)
- Merged on dev (3032628). Plan checked (PASSED, 0 blockers/warnings), executed (318e855, 38574b1, 32122e4), reviewed APPROVE WITH NOTES (0 blockers, 1 WARNING — Gemfile.lock residue reverted; security defenses preserved, parity held, docs accurate).
- Independent verification on merged dev: static_build 4/57, middleware 26/309, router 94/542, config 30/225, server 127/549, loop_guard 17/109, sse 14/90, recorder 56/676 — all green. Worktree + branch cleaned.
- Audit chain 13→14→15→16 CLOSED on dev. PO gates pending: push, PR dev→main, deploy, CHANGELOG Unreleased entry.

## Post-chain PO gates (Completed 2027-01-01)
- CHANGELOG Unreleased entries for phases 15-16 added (644e9e8); dev reconciled with origin/main v0.1.16 (b1242c7).
- PR #34 dev→main merged (phases 13-16 audit chain) → release v0.1.17 (1cb5c3b).
- Phase 14 review W2 follow-up: egress carry buffer capped at 64 KiB with observable overflow drop (f87c80e, merged 6f4c4d3); PR #35 merged → release v0.1.18 (4a8c842).
- Deploy: live marker advanced to main; cachyos (kirosbr@100.144.33.185, ~/citri-server-live) pulled v0.1.18, service restarted, live verification green: /monitor/ 200, /monitor/%FF 404, /metrics 200, /v1/models 200.
- Remaining optional follow-up: phase 15 optional server-level set_keys failure test (low priority).
