# ROADMAP — citri-dashboard

## Milestone v1.0 — Live dashboard

### Phase 1: Metrics & Dashboard (Completed ✅)

- [x] R-01: JSON `/metrics` + SSE `/metrics/stream`
- [x] R-02: Static `/monitor*` with Host authority guard

### Phase 2: Engine Controls & Process Split (Completed ✅ 2026-12-23)

- [x] R-03: Split engine/dashboard processes — Publisher (engine-side, loopback) + proxy dashboard process; dashboard survives engine restart
- [x] R-04: Control daemon — unix socket + token, sudoers-restricted systemctl; start/stop engine, hot-switch backend via per-backend systemd units (hardcoded .ru files in V1)
- [x] R-05: Controls UI — new "Controls" tab: backend selector, Start/Stop/Restart, engine state, confirmation + audit log
- [x] R-06: Deploy on gpu-box — second systemd service + control daemon, PO gate (deployed; UAT browser checks remain PO)

### Phase 3: CI Release Automation (Completed ✅ 2026-12-24)

PO-approved 2026-12-23: CI builds frontend + gem at release time so the
published artifact is ready for `gem install` with no local build step.

- [x] R-07: Build uncommitted — `lib/citri/dashboard/build/` gitignored +
  untracked (purges the 10 stale orphan assets); frontend tree rebuilt by CI
- [x] R-08: Gitea Actions — test gate on PRs to `dev` (Ruby Docker + frontend);
  release workflow on push to `main`: auto patch bump → commit → tag `vX.Y.Z`
  → sync mirror (main + tag) to GitHub
- [x] R-09: GitHub Actions release on tag `v*` — npm ci → tests → build →
  copy into build root → `gem build` → GitHub Release with `.gem` artifact
  (RubyGems.org optional later add-on, one-line publish step)
- [x] R-10: README restructure — Installation = one-liner release-URL install;
  build recipe moved to Development; new Release section
- [x] R-11: Verification — workflow dry-runs, clean-tree gem build, PO manual
  gate: first merge on main → bump → tag → mirror → Release artifact installs

### Phase 4: Configuration sans variables d'environnement (Completed ✅ 2026-12-24)

PO-approved 2026-12-23 after the Phase 2 production incident (DASHBOARD_DIR
passed via systemd Environment= and silently defaulted to a wrong path).
Direction: no environment variables for configuration. Three classes:
1. Engine params → hardcoded in each `.ru` (edit the file = edit the config).
2. Installation values → single shared conf file (source-able by bash,
   require-able by ruby), written by `citri-control install`.
3. Paths → auto-derived from script location (BASH_SOURCE / __dir__), zero config.

- [x] R-12: Shared install conf — `citri-control install` writes one conf file
   (user, dir, allowed_host, token path, socket, audit log); all scripts and
   control.rb read it instead of ENV; templates lose all `Environment=` lines.
- [x] R-13: Engine params hardcoded — `.ru` files carry engine values directly
   (model paths, ctx, reasoning, cache); run_citri.sh drops ENV forwarding.
- [x] R-14: Path auto-derivation — run_citri.sh computes DASHBOARD_DIR from its
   own location; config.ru uses `__dir__`; no DASHBOARD_DIR/HOME defaults.
- [x] R-15: control.rb — CLI reads conf file instead of ENV (socket, token,
   audit); daemon unchanged internally; ENV fallbacks removed or last-resort.
- [x] R-16: Redeploy cachyos — regenerate units via install, verify monitor/engine
   200; PO gate on live verification.

Plans:
- [ ] 04-PLAN.md — 3 waves / 9 tasks (W1 conf core, W2 consumers, W3 verify
+ PO redeploy gate). Research skipped (scope = Phase 2 incident + config audit).
Context: 04-CONTEXT.md

### Phase 5: Routeur unifié & management de modèles (Captured — explore 2026-12-23)

PO direction (explore 2026-12-23): reverse proxy type llama.cpp router devient
l'entrée unique sur 8080 ; moteurs sur 127.0.0.1 port aléatoire ; routage OpenAI par
champ `model` du body ; mapping modèle→backend lu dans les `.ru` et maintenu par le
routeur ; spawn enfants Ruby directs (pas de systemd, pas de sudo — portabilité
Alpine) ; fallback = backend monté ; auto-switch configurable (défaut false) ;
Bearer token partout (API + `/dashboard*`).

- [ ] R-17: Reverse proxy unifié 8080 — entrée unique API + dashboard ; `/dashboard*`
  vers le dashboard, reste routé vers le bon moteur (port aléatoire 127.0.0.1).
- [ ] R-18: Routage par `model` du body (contrat OpenAI) ; mapping modèle→backend→port
  lu dans les `.ru`, maintenu en mémoire par le routeur (démon monolithique).
- [ ] R-19: Spawn des engines en enfants Ruby directs (`Process.spawn`, ports
  aléatoires bind `:0`) — pas de systemd, pas de sudo ; aucun modèle démarré au boot.
- [ ] R-20: Fallback = backend monté (modèle inconnu) ; switch strict par défaut ;
  auto-switch configurable (défaut false) = unload/load automatique.
- [ ] R-21: Bearer token sur toutes les requêtes (API + dashboard), dans la conf
  d'install partagée (cohérent Phase 4 — pas de variable d'environnement).
- [ ] R-22: Un seul service monolithique (contrôleur + routeur + dashboard) sur
  socket/port unique 8080 ; auto-up configurable au lancement ; helper CLI
  optionnel systemd/openrc pour boot du contrôleur ; cascade kill des enfants
  si le contrôleur down (pas de doublons fantômes).

Details: `.planning/notes/router-phase5-architecture.md`, R-17..R-21 dans
`.planning/REQUIREMENTS.md`, questions ouvertes dans `.planning/research/questions.md`.
Ordre d'arrivée vs Phases 3/4 à trancher (PO).

Plans:
- [ ] TBD (run /gsd-plan-phase 5 to break down)

### Phase 6: Hotfix backlog — contrôles, UI polish, cookbook (Completed ✅ 2026-12-25)

Transcription du backlog 2026-12-24 (`.planning/BACKLOG-HOTFIXES.md`) en phase
GSD. Exécution **sérielle mono-slot** (`omniroute/combo-coding-local`), un
enfant à la fois, merge dev par le PM à chaque livraison. HF8 (timeout bridge)
est déjà en vol hors phase (hotfix direct) — la phase commence à HF11.

- [x] R-23: HF11 — rename `CITRI_BEARER_TOKEN`→`CITRI_API_KEY` + `install.conf`→`server.conf` (+ fix bug latent `--api-key` CLI ignoré).
- [x] R-24: HF12 — header badges: alignement droite + parité avec badge carte (source unique derive.js).
- [x] R-25: HF13 — page login SvelteKit au design system (remplace HTML brut session.rb).
- [x] R-26: HF14 — settings busy_strict + auto_switch: toggles Controls, changement à chaud + persistance conf.
- [x] R-27: HF15 — page controls: IP/port + requêtes totales + uptime par engine.
- [x] R-28: HF16 — refacto dashboard Live (impeccable + ui-ux-pro-max): cartes multi-valeurs, RAM dashboard.
- [x] R-29: HF18 — WIP panel: rename pieces→tokens + distinction couleur phase citron.
- [x] R-30: HF19 — stats: abréviations Mio/Kio/Bio/Tio partout.
- [x] R-31: HF17 — queue/pending requests: investigation routeur vs issue upstream, puis implémentation si validée.
- [x] R-32: HF21 — cookbook installation multi-distro (ruby:3.3/3.4, fedora, ubuntu, alpine) + mock engine.

Gate PO: validation visuelle light/dark + busy à chaque tâche UI ; déploiement
cachyos (avec migration conf HF11) = gate final.

Details: `.planning/phases/06-hotfix-backlog/06-PLAN.md`, backlog source
`.planning/BACKLOG-HOTFIXES.md`.

### Phase 7: Engine par défaut au boot (Captured — explore 2026-12-26)

PO direction (explore 2026-12-26): depuis le dashboard, choisir quel engine
démarre par défaut au démarrage de `citri-server`, persistance dans
`~/.config/citri-server/server.conf` via la clé existante `CITRI_AUTOUP_BACKENDS`
(aucune nouvelle clé, aucun nouvel endpoint). Décisions PO :

- **Défaut unique** : exactement un engine (ou aucun), pas la liste ordonnée.
  Un save écrase une éventuelle liste `install --autoup` multi-entrées (signalé
  dans l'aide du select).
- **Effet au prochain restart** : persistance seule, aucun hot-apply/switch
  implicite (le flux Engine unit + Switch existant couvre l'immédiat).
- **Validation au PUT** : nom hors catalogue runtime (`config_*.ru`) → 400
  `invalid_settings` ; sélection vide autorisée ; warn-skip au boot conservé.
- **Source des choix** : catalogue runtime, pas la liste fixe `qwen4`/`muse`.

Contrat visé : étendre `GET/PUT /control/settings` avec `default_engine`
(nom du catalogue ou `null`/`''` = aucun), persisté par `Config.set_key` vers
`CITRI_AUTOUP_BACKENDS` ; un `<select>` dans la section Settings de
ControlsView (pattern `setSetting`/re-read existant), mention « effet au
prochain démarrage ».

- [ ] R-33: `default_engine` dans `/control/settings` — GET le relit depuis
  la conf, PUT le valide contre le catalogue et le persiste dans
  `CITRI_AUTOUP_BACKENDS` (500 `conf_write_failed` si la conf n'est pas
  inscriptible, comme les flags existants).
- [ ] R-34: Select « moteur par défaut » dans ControlsView — options = catalogue
  runtime + « Aucun », persistance non optimiste, aide « prochain démarrage ».
- [ ] R-35: Tests — PUT persiste + GET relit, refus nom inconnu/caractères
  interdits, vide accepté ; suite Docker `ruby:3.3` verte.

Details: `.planning/notes/EXPLORE-default-engine-2026-12-26.md`
(brainstorming + décisions PO). Prêt pour `/gsd-discuss-phase` 7 sur `dev`.

### Phase 8: Switch backend — état `restarting`, journal et polling (Captured — PO 2026-12-26)

PO direction (2026-12-26, après phase 7 — même surfaces `ControlsView` /
`controls.js` / `router.rb` / `supervisor.rb`) : l’avertissement UX du switch
n’est pas fiable — l’action semble échouer car il y a un délai entre
shutdown et up du backend. Diagnostic vérifié par lecture du code :

- `controls.js#action()` ignore le HTTP status, libère `busy` au premier
  `refresh()` — l’action est « réussie » avant la fin du switch.
- `Supervisor#restart`/`switch` passent par `restarting`/`starting`, mais le
  daemon traduit `restarting`→`activating` et `derive.js#engineState` n’a pas
  de badge `restarting` ni de notion de phase ; `status_reply` n’expose que
  `active`/`activating`/`inactive`/`failed`.
- Aucun log temps réel : seul `log_tail` (2048 octets) au moment de l’échec,
  et l’audit est écrit à la fin de l’action. `terminate` attend jusqu’à
  90 s (TERM_GRACE 15 s → KILL), `wait_ready` jusqu’à 600 s.

Décisions PO (2026-12-26) :

- **Les trois** : statut `restarting` exposé + polling rapide borné + panneau
  de progression/journal dans ControlsView.
- **Journal d’étapes + `log_tail`** : le superviseur enregistre des étapes
  horodatées (stopping, waiting VRAM, spawning, waiting readiness,
  ready/failed) exposées via `/control/status` ; `log_tail` affiché à
  l’échec. Pas de SSE dédié.
- **Polling rapide borné** : ~1 s tant qu’un backend est en phase
  transitoire, `busy` maintenu jusqu’à l’état stable ou au timeout serveur,
  puis retour à 5 s.

- [ ] R-36: État `restarting` exposé — `SupervisorRunner#state_of` traduit
  `starting`/`restarting`/`failed` sans les effacer ; `/control/status`
  enrichi de `phase` + `started_at`-based duration par backend ; `engineState`
  rend `restarting` (warning) et distingue stop→up.
- [ ] R-37: Journal d’étapes horodaté dans le superviseur (transition
  d’état : `starting`/`stopping`/`restarting`/`ready`/`failed`, `terminate`
  start/end) exposé via `/control/status` ; `log_tail` retourné sur échec.
- [ ] R-38: `controls.js` — `busy` maintenu jusqu’à l’état stable (ou timeout),
  polling ~1 s en phase transitoire, retour à 5 s ; HTTP non-2xx de l’action
  traité comme échec (plus d’« ok » prématuré).
- [ ] R-39: Panneau de progression/log dans ControlsView — phase courante,
  durée écoulée, dernières étapes horodatées, `log_tail` à l’échec ;
  verification light/dark + busy/generating.

Details: `.planning/notes/EXPLORE-default-engine-2026-12-26.md` (phase 7) ;
diagnostic ci-dessus. Prêt pour `/gsd-discuss-phase` 8 après la phase 7.

### Phase 9: Update — journal de progression + log_tail (Captured — explore 2026-12-28)

PO direction (explore 2026-12-28) : la même visibilité que le switch
(Phase 8) pour le processus d'update — progression, journal d'étapes
horodaté, erreurs lisibles. Décisions PO :

- **Async + polling** : le POST `update` reste synchrone (contrat `UPDATE_TIMEOUT`,
  `@restart_pending` et restart inchangés) ; la progression devient visible
  pendant le round-trip via `/control/status` (déjà pollé à 1 s tant que
  `busy`) — pas d'async-isation du POST.
- **`log_tail` stderr brut, borné 2048 o, échec seulement** (choix PM, PO
  délégué) — même régime que le switch ; tension avec la règle
  « pas de token/URL/chemin » à trancher en revue sécurité de la phase.
- **Journal sur le Daemon** (`@update_state`, pas sur `Updater` — reconstruit
  à chaque appel) ; `status_reply` expose un bloc `update` (`phase`,
  `journal`, `log_tail`), reset au démarrage de `run_update`.

- [ ] R-40: Journal d'étapes par gem — `Updater` émet des événements
  (fetch/install/ready/failed) ; `Daemon` tient `@update_state` horodaté
  (shape `{ts, step, detail}`) ; le tail stderr de `gem_install` est
  conservé dans le hash de failure (`failed: {gem, code, log}`).
- [ ] R-41: Bloc `update` dans `/control/status` — `status_reply` ajoute
  `update: {phase, journal, log_tail}` (échec seulement, borné 2048 o,
  UTF-8 safe, `nil`/absent hors échec) ; audit inchangé (codes uniquement).
- [ ] R-42: Panneau de progression dans la `.update-card` de `InfoView` —
  phase courante, durée écoulée, dernières étapes horodatées, `log_tail`
  à l'échec ; `derive.js` whitelist de labels d'étapes ; verification
  light/dark + busy/generating.
- [ ] R-43: `controls.js` — `busy` maintenu jusqu'à l'état terminal du
  bloc `update` (si besoin) ; tests `server_test` / `updater_test` /
  frontend ; rebuild du bundle statique committé.

Details: `.planning/notes/EXPLORE-update-log-tail-2026-12-28.md`.
Prêt pour `/gsd-discuss-phase` 9.

### Phase 10: Recorder resilient — perte de requête visible (Completed ✅ 2026-12-28)

PO direction (debug `ora-prefill-stuck`, 2026-12-28) : avec le backend ora,
des requêtes WIP en prefill long (ex. 73k tokens) disparaissaient sans être
comptabilisées (ni `requests kept`, ni tableau `requests`). Cause confirmée :
le `Recorder` est purement en mémoire dans le processus enfant ; sa perte
(KILL après `TERM_GRACE = 15 s` / crash / OOM / switch) effaçait silencieusement
le WIP + l'historique. Scope **dashboard uniquement** (PO) : le backend ora
reste en backlog diagnostic prod (`.planning/BACKLOG.md` du repo ora,
BF-ORA-01).

- [x] R-44: Trace `engine_lost` — le superviseur tient l'état in-flight et
  enregistre une perte visible quand un moteur meurt/est remplacé avec un WIP
  actif ; `requests_kept` / tableau `requests` ne perdent plus une requête sans
  trace (10-01 `704794b`, 10-02 `cae70bd`).
- [x] R-45: Corrélation backend — `/metrics`/`/metrics/stream` désignent le
  backend qui sert (dernier routé, sinon `mounted`), avec `instance` /
  `serving_backend` / `engine_state` / `lost` additifs ; `engine_state`
  distingue redémarrage/déconnexion de `idle`.
- [x] R-46: UI — `LiveView`/`RequestsView` distinguent redémarrage/déconnexion/
  idle ; vérification light/dark + busy/generating (8 captures, 10-05).

Details: `.planning/debug/ora-prefill-stuck.md` (root cause, evidence, scope) ;
`.planning/phases/10-recorder-resilient/` (CONTEXT, PLAN, RESEARCH, SECURITY,
REVIEW, VERIFICATION). Mergée via PR #17 (`aa62ff9`, HEAD `31779bd`) ; gate :
Ruby 491 runs / 2913 assertions / 0 failures, frontend 216/216.

### Phase 11: Auto-update workflow — restart hardening + specific logs (Executing 2026-12-29)

PO green light 2026-12-29 for all 4 points of
`.planning/debug/autoupdate-workflow-eval.md` : keep self-TERM + init respawn
(no third service/helper/broker), durable explicit update logs in the service
log with `audit.jsonl` kept code-only, and OpenRC respawn support. Out of scope
per `.planning/notes/AUTOU-UPDATE-BRAINSTORM.md` §4 : rollback/health-check,
socket activation, third unit/systemd-run/broker, logger gem/file rotation,
journal persistence disk, audit schema, HTTP contract change.

- [ ] R-47: Restart path hardened — trap `ensure exit!(0)` (server.rb:644),
  restart-request log before TERM (server.rb:736), boot listening line carries
  `Citri::Dashboard::VERSION` (server.rb:776-780).
- [ ] R-48: Explicit update logs — per-step logger mirror in
  `note_update_step` (server.rb:341-352) with gem/step/detail, Updater step
  details + per-gem outcome lines (updater.rb:54-159), install stderr tail
  widened 200 → 2048; audit unchanged (code-only, no token/URL/path).
- [ ] R-49: OpenRC — `supervisor=supervise-daemon`, `respawn_delay=3`,
  `respawn_max=0` in `templates/citri-server.openrc` (parity with systemd
  `Restart=always`).
- [ ] R-50: Frontend — `controls.js` update toast surfaces server
  `error`/`code` (`Update failed: …` / `Update failed (<code>)`), generic
  fallback kept; CHANGELOG; TDD + full Ruby/frontend gates.

Details: `.planning/phases/11-autoupdate-workflow/` (11-CONTEXT.md, 11-PLAN.md).
Worktree `auto-update-workflow`, branch `fix/auto-update-workflow` (off dev);
executor running serial mono-slot. Release/deploy (deliver `147c820` + this
phase to `main`, version > `0.1.12`) = PO gate.

### Phase 12: Dashboard UI polish + Settings page + Hybrid loop guard (Captured — PO 2026-12-31)

PO direction (2026-12-31, explore + brainstorming) : trois chantiers groupés —
nettoyage UI des KPI du dashboard live, nouvelle page Settings, et loop guard
hybride (ingress + egress) inspiré de `mw00/project-maya`.

**Chantier A — UI cleanup (LiveView)** :
- Supprimer carte KPI `Queued` (doublon avec les gouttes de la carte WIP).
- Supprimer carte KPI `tok/s (live)`.
- Supprimer carte `Model`, afficher le nom du model dans le header de la page.
- WIP drops : 1 goutte colorée = en cours, les autres en gris/non-fill = en attente.

**Chantier B — Cold cache indicators** :
- Compteur de cold cache dans la carte `Cumulative tokens`.
- Vue Requests : si `cached = 0`, remplacer le `0` par un flocon de neige ❄
  et passer la row en effet visuel cold cache.
- Carte WIP : si cold cache en cours, effet glacé sur la carte qui fond à la
  fin du prefill ou au début de la requête suivante.

**Chantier C — Page Settings** :
- Nouvelle route `/settings` avec toggle loop guard + seuil configurable
  (défaut 15 requêtes, similarité 90%).

**Chantier D — Loop guard hybride (ingress × egress)** :
Inspiré de `mw00/project-maya` (`serve/loop_guard.py`), étendu aux deux sens :

| Sens | Détection | Action |
|------|-----------|--------|
| **Egress** (inspiré maya) | Répétitions de tokens/tool calls dans la sortie du modèle (TOOL_WINDOW, TOOL_REPS) | Force fermeture tag / termine turn |
| **Ingress** | Requêtes entrantes similaires répétées (≥90% similarité, seuil configurable) | Append message d'avertissement + tag `loop_guarded` |

Badge `loop_guarded` visible dans Requests + carte WIP.

- [ ] R-51: UI cleanup — supprimer cartes `Queued`, `tok/s (live)`, `Model` de LiveView ; model dans header `+page.svelte`.
- [ ] R-52: WIP drops — 1 goutte colorée (en cours), autres grises (en attente) dans LiveView.
- [ ] R-53: Cold cache — compteur dans `Cumulative tokens` ; flocon ❄ + row styling si `cached=0` dans RequestsView ; effet glacé sur carte WIP.
- [ ] R-54: Page `/monitor/settings` — route SvelteKit, toggle loop guard + seuil configurable (défaut 15, similarité 90%), persistance via `server.conf` via `GET/PUT /control/settings`.
- [ ] R-55: Loop guard egress — détection tokens/tool calls répétés dans la sortie (port de `serve/loop_guard.py` de maya).
- [ ] R-56: Loop guard ingress — détection requêtes entrantes similaires (≥90%, seuil configurable), append message + tag `loop_guarded`.
- [ ] R-57: Badge `loop_guarded` dans RequestsView + LiveView (carte WIP).

Details: session explore 2026-12-31. Référence maya :
https://github.com/mw00/project-maya (`serve/loop_guard.py`, PR #33, #640).
Prêt pour `/gsd-discuss-phase` 12.

### Phase 13: Recorder/live contract correction (Planning 2027-01-01)

Stage 1 approved by PO after the PR #30 read-only audit. Confirmed source
problems at `8e0905e` : `snapshot` FIFO fallback (`|| @queue.first`) renders a
waiting request as live before its first `:progress`; missing cache usage is
coerced to `0` on finish/error/engine_lost paths, creating false cold rows;
`predicted_n`/`predicted_ms` unmapped; `:resume`/`:checkpoint` unhandled.

- [ ] R-58: Additive bounded `active` tracking (≤ IN_FLIGHT_LIMIT, `progressing`
  flag); `live` only from a genuinely progressing request; `|| @queue.first`
  removed from `snapshot`.
- [ ] R-59: Cache honesty — `cached_tokens` nil when unobserved (never `|| 0`);
  `cold_cache_total` only for explicit numeric zero; engine_lost never cold.
- [ ] R-60: Explicit `predicted_n`/`predicted_ms` mapping on live/active;
  `output_pieces` never presented as tokens (frontend copy "pieces").
- [ ] R-61: `:resume`/`:checkpoint` accepted and explicitly ignored (no raise,
  no finish, no fabricated cache identity).
- [ ] R-62: JSON `/metrics` vs SSE `/metrics/stream` key-shape parity test;
  `close()` flush regression (pending → engine_lost, unknown cache, bound).

Details: `.planning/phases/13-recorder-live-contract/` (13-CONTEXT.md,
13-RESEARCH.md, 13-PLAN.md @ 3c2743d). Worktree `.worktrees/recorder-live-contract`,
branch `feat/recorder-live-contract` (off dev @ 8e0905e). Plan-checker gate on
combo-review; executor serial on omniroute/combo-coding-local. Ruby tests only
via Docker ruby:3.3. Non-goals: loop guard, settings, auto-update, PR #30 docs,
core metrics endpoint, NemoChonk, deploy/push/PR/merge (PO gates).

### Phase 14: Loop guard attribution + fragmented egress (Captured — audit 2027-01-01)

From the PR #30 audit: `prepare_loop_guard_request` increments a global
`@loop_guard_pending`; `project_loop_guard` consumes it with whatever ID is next
in snapshot `live` — a guarded request A followed by a live unguarded B mis-badges
B and drops A's badge; the 50-ID cap can discard attribution. `LoopGuard::Egress#payloads_in`
parses each chunk line independently with no carry buffer — SSE/JSON payloads split
across writes are skipped. Existing tests seed pending+matching ID manually or use
complete frames. Scope is honest annotation/detection: buffered completions are
never interrupted; streaming stop closes the relay connection with no upstream
cancellation (no upstream API exists).

- [ ] R-63: Request-ID correlation for loop-guard attribution (ingress ID or
  explicit guard event); no inference from "next arbitrary live ID".
- [ ] R-64: `payloads_in` carry buffer across chunk boundaries; fragmented
  SSE/JSON frames parsed correctly.
- [ ] R-65: Tests — concurrent/interleaved guarded+unguarded requests; fragmented
  chunks; 50-ID cap behavior documented and bounded.

Details: evidence in PR #30 audit addendum (`.planning` + OpenViking
`citri-dashboard/notes/pr30-final-audit-addendum-2027-01-01.md`). Files:
`lib/citri/router/loop_guard.rb`, `lib/citri/router.rb`, frontend badge
consumers. Hard-stop semantics explicitly out of scope unless a real upstream
cancellation contract appears.

### Phase 15: Settings batch atomicity (Captured — audit 2027-01-01)

`Server#persist_settings` calls `Config.set_key` sequentially — atomic per key
only. A later-key failure leaves earlier keys written to `server.conf` while
runtime state is unchanged; response is `500 conf_write_failed`. The loop-guard
form saves 3 fields (`loop_guard_enabled`, `loop_guard_threshold`,
`loop_guard_similarity`) in one PUT. No test asserts second/third-key failure.

- [ ] R-66: Batch write path — all keys staged then committed atomically (tmp +
  rename), or explicit reconciliation with a truthful error contract.
- [ ] R-67: Tests — multi-key failure leaves no partial file and unchanged
  runtime; per-key atomicity preserved for single-key controls.

Details: evidence in PR #30 audit addendum. Files: `lib/citri/dashboard/config.rb`,
`lib/citri/dashboard/server.rb`, `test/config_test.rb`, `test/server_test.rb`.
Distinct from single-key controls UI (already tested).

### Phase 16: Static route hardening + docs reconciliation (Captured — audit 2027-01-01)

PR #30 contains an accepted static-serving change (`rack_support.rb`
extensionless → `#{decoded}.html`, rescuing `ArgumentError` for decoded null
bytes before `contained_in_build_root?` — audit F8) and six reproduced doc
add/add conflicts against `main` (CONTRIBUTING, ARCHITECTURE, CONFIGURATION,
DEVELOPMENT, GETTING-STARTED, TESTING). PR #30 itself stays unmerged (PO gate);
its accepted findings are re-implemented cleanly here.

- [ ] R-68: Static route hardening re-implemented with its own tests
  (extensionless resolution, null-byte ArgumentError rescue, containment check).
- [ ] R-69: Docs reconciliation — resolve the six doc conflicts independently of
  PR #30 (public docs must not mention Gitea/private infra per PO doctrine).

Details: evidence in PR #30 audit addendum + `/tmp/pr30-merge-tree-check.txt`.
Files: `lib/citri/dashboard/rack_support.rb`, `docs/*.md`, `CONTRIBUTING.md`.

## Backlog

Items captured from `.planning/BACKLOG-HOTFIXES.md` (file removed 2027-01-01
after backlog review — delivered HF8-HF21 + HF-LOGIN-FIX + HF25 purged, they
live in Phase 6 / quick tasks / Phase 10). Dispatch serial mono-slot
(`omniroute/combo-coding-local`), one child at a time.

### B1 — PWA + service worker (SvelteKit statique) — ex HF22
- PO demande 2026-12-25. adapter-static + `serviceWorker` (ou vite-plugin-pwa).
- Cache : shell statique uniquement (assets hashés cache-first, /monitor HTML
  network-first) ; JAMAIS les données live (SSE + /metrics frais). Manifest PWA
  (icônes, theme-color dark). Le SW doit être émis par le build SvelteKit et copié
  dans `lib/citri/dashboard/build/`.
- Route : investigation (adapter vs vite-plugin-pwa) puis gsd-quick si validé PO.

### B2 — Rotation des logs engine (`engine-*.log`) — ex HF23
- Constat 2026-12-26 : `log_io` (server.rb:970-974) ouvre en append sans limite —
  `engine-muse.log` 31 Mo, disque à 98 %. Croissance non bornée.
- Fix : rotation au spawn (rename `.log` → `.log.1`, garde N=2) ou stdlib
  `Logger.new(path, 5, 10*1024**2)` ; zéro dépendance. Tests avec fakes.
- Route : gsd-quick.

### B3 — Tab controls : CTA switch par backend + backends 2/3 — ex HF24
- PO 2026-12-28 : CTA par backend disparu (selectbox actuel, ControlsView.svelte) ;
  switch n'affiche que 2 backends au lieu de 3 découverts.
- À investiguer : découverte dynamique (filtre ready ?) + restauration CTA par backend.
- Route : investigation puis gsd-quick.

### B4 — 6 failures Ruby préexistantes : 4 SseTest + 2 ServerInstallerTest — ex HF26
- Baseline 2026-12-30 : 516 runs / 2972 assertions / 6 failures ; persistent sur
  main après PR #25 (CI verte = acceptées, à trier quand même).
- SseTest : keepalive 15 s / sortie body instables (timing) ou vraie régression
  publisher ? ServerInstallerTest : regex chemins systemd/OpenRC périmées ?
- Route : gsd-debug puis fix ou exclusion documentée.

### B5 — Impeccable re-critique post-merge, P1/P2 restants (score 30/40) — ex HF27
- Source : re-critique 2027-01-01 sur dev `67dc6f4`. Restants :
  - P1-1 bannière stale/offline sous le voile `dimmed` (+page.svelte) — sortir du dimming.
  - P2-1 rail left 4px `.kpi-primary` non documenté (DESIGN.md) — documenter (recommandé PM).
  - P2-2 âge bannière stale figé (LiveView `ageSec` sans horloge active) — âge vivant 1 Hz.
  - P2-3 « Dismiss » ne dismiss pas (ControlsView) — renommer Retry ou vrai dismiss.
  - P3 regroupé : % Memory ambigu, focus confirm bouton destructeur, restauration
    focus annulation, tabpanel Backends, `idleLine` code mort, StatsView omet
    engine_lost, cibles tactiles < 44pt.
- Route : un enfant « polish re-critique » couvrant P1-1 + P2-1 + P2-2 + P2-3,
  TDD RED→GREEN, respect DESIGN.md.

### B6 — Dashboard KPI VRAM — ex HF28, Gitea #19 (rouvert 2027-01-01)
- Probe VRAM existe (`c3cd632`, server.rb:975-993, sysfs `mem_info_vram_used`)
  mais non exposé dans le snapshot `/monitor` ni affiché (zéro `vram` frontend/recorder).
- Route : gsd-quick — exposition snapshot + carte KPI frontend.

### B7 — Modal/popover répartition RAM/VRAM au clic des KPI — ex HF29, Gitea #20
- PO 2026-12-28 : au clic KPI RAM engine + VRAM, répartition Moteur/model/KV Cache/
  Cache conversation. « Si possible sinon abandonner » ; ponytail, cosmétique.
- À investiguer : granularité disponible dans les données engine ? Si oui → popover
  frontend ; si non → évaluer citri-core/backend ponytail, sinon abandon (décision PO).
- Route : investigation puis gsd-quick ou abandon documenté.

### B8 — Bug auto-update : logs et résilience — ex HF30, Gitea #27
- PO 2026-12-31 : logs `installing/fetching/verifying` sans dire QUOI on vérifie
  (SHA sans version actuelle, réinstalle même si identique) ; erreur ne nomme pas
  l'élément en échec ; restart partiel possible si les autres éléments ont réussi.
- **Chevauchement Phase 11** : R-48 (logs explicites par étape) déjà livré via
  `8b16a50`/PR #25. Restent les gaps : SHA/version dans les logs, élément en échec
  nommé, politique de restart partiel.
- **Statut (2027-01-01)** : diagnostiqué — `.planning/debug/b8-autoupdate-logs-resilience.md`.
  Cause racine par symptôme établie, reproduction isolée Docker ruby:3.3, baseline
  156 runs / 647 assertions verte. Scope : **phase GSD dédiée** (PO 2027-01-01).
- **Décisions PO (2027-01-01)** : restart partiel = `ok:false + restart:true +
  installed: + failed:` ; SHA local = `checksums.yaml.gz` RubyGems, fallback
  « inconnu → installer ».
- Route : phase dédiée (discuss → plan → execute), TDD RED→GREEN, invariants
  préservés (Updater never raises, AUDIT_KEYS code-only, UPDATE_TIMEOUT,
  maybe_restart fire-once).
