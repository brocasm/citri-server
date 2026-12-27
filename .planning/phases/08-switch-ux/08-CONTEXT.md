---
phase: 08-switch-ux
status: discussed
discussed: 2026-12-26
source: ROADMAP R-36..R-39 + brainstorms phases 7-8 + 07-CONTEXT + discuss 8 autonome (aucune question PO bloquante)
---

# Phase 8 — Switch backend : état `restarting`, journal et polling : CONTEXT (décisions verrouillées)

## Objectif

Rendre le switch/restart/stop d'un backend lisible en continu : exposer la phase
réelle du superviseur (`stopping`, `waiting_ready`, `restarting`, …), un journal
d'étapes horodatées par backend, garder `busy` tant que le backend n'est pas
revenu à un état stable, poller à ~1 s pendant la transition (retour 5 s), et
afficher un panneau de progression + `log_tail` en échec dans la carte Engine
control. Aucun changement du protocole daemon, aucun nouvel endpoint, aucun SSE.

Critères de succès :

- `/control/status` porte par backend `phase`, `phase_since`, `phase_elapsed`,
  `journal` (≤ 20 entrées `{ts, step, detail?}`), `log_tail` (seulement en phase
  `failed`), et liste **aussi** les backends présents dans la table superviseur
  mais absents de `BACKENDS` (ex. `mock`), avec `state`/`active` dérivés.
- Le superviseur écrit l'état et l'étape **avant** de bloquer (`stopping` avant
  `terminate`, `starting` → `waiting_ready` avant `wait_ready`, `restarting`
  avant le backoff).
- `controls.js#action()` lit le HTTP status (helper `requestJson` de la phase 7),
  remonte le `code` serveur, garde `busy` jusqu'à un état stable (ou un échec /
  timeout serveur), et fait tourner le polling à 1 s pendant une phase
  transitoire ou une action en vol, sinon 5 s.
- `derive.js` gagne `restarting` (variant `warning`) dans
  `ENGINE_STATE_VARIANT` (6 états) et le prédicat partagé `isTransient(backends)`
  utilisé par `engineState` et par la cadence de poll.
- ControlsView montre un panneau de progression (backend concerné, phase,
  durée écoulée, étapes horodatées, `log_tail` en échec) dans la carte existante.
- `07-CONTEXT` reste intact : `settings` inchangé côté phase 8, `requestJson`
  partagé sans duplication, aucun test de la phase 7 cassé.

## Décisions PO verrouillées (ne pas rouvrir)

- **Les trois** : statut `restarting` exposé + polling rapide borné + panneau de
  progression/journal dans ControlsView.
- **Journal d'étapes + `log_tail`** : journal horodaté dans le superviseur,
  exposé via `/control/status` ; `log_tail` affiché à l'échec ; pas de SSE.
- **Polling** : ~1 s tant qu'un backend est en phase transitoire, `busy` maintenu
  jusqu'à l'état stable ou au timeout serveur, puis retour à 5 s.

## Résolutions des points ouverts (brainstorm §2, phase 8, points 1–8)

### Q8.1 — Contrat état/phase et backends superviseur absents de `BACKENDS`

- **Vocabulaire daemon inchangé** : `state` reste `active|activating|inactive|failed`
  (`SupervisorRunner#state_of` mappe et n'est pas étendu au-delà des nouveaux
  phases, voir ci-dessous). `status_reply` et `BACKENDS` ne changent pas.
- **`phase` = `entry[:state]` du superviseur** (source unique, fine) :
  `stopped | stopping | starting | waiting_ready | restarting | ready | failed`.
  `entry[:state]` devient ce vocabulaire fin ; tous les prédicats internes du
  superviseur qui testaient `starting/ready/restarting` sont mis à jour :
  - `BUSY_STATES = starting, waiting_ready, ready, restarting, stopping`
    (garde `start` : `busy` pendant un `stopping`, on ne spawne pas sur un
    enfant qui libère encore la VRAM).
  - `switch`/`mounted`/`publisher_reachable?`/`completions`/reaper :
    « running » = `starting, waiting_ready, ready, restarting` ;
    `mounted` = `ready` uniquement (un backend `stopping` n'est plus monté :
    nouvelles requêtes → 503 `model_not_loaded`, comportement voulu) ; le
    reaper ignore les morts en `stopping` (déjà vrai aujourd'hui,
    supervisor.rb:299 — le plan ne doit pas y toucher ; seul `waiting_ready`
    → `activating` dans `state_of` est un changement réel).
- **`enrich_status` (router.rb)** fusionne toujours par nom pour les entrées
  existantes, et **ajoute** en fin de tableau chaque clé de la table superviseur
  absente des `backends` du daemon, triée par nom, avec :
  `{ 'backend' => name, 'unit' => nil, 'state' => <même table que state_of, 3 lignes>,
     'active' => phase == 'ready', 'ip' => '127.0.0.1', 'port' => …, 'requests' => …,
     'uptime' => …, 'phase' => …, 'phase_since' => …, 'phase_elapsed' => …,
     'journal' => ..., 'log_tail' => ... }`.
  Les entrées existantes **ne sont pas réécrites** côté `state`/`active`
  (le `state` daemon reste la vérité du daemon).
- **Champs par entrée (toutes entrées enrichies)** :
  - `phase` : string whitelistée (ci-dessus) — `info[:state]`.
  - `phase_since` : epoch secondes (entier, `@clock.call` du superviseur) ou
    `null` si absent.
  - `phase_elapsed` : entier secondes = `now - phase_since`, calculé dans
    `enrich_status` avec le même `Time.now.to_i` que `uptime` (`null` si
    `phase_since` absent/non numérique, `max(0, …)`). **La durée affichée vient
    de ce champ**, jamais de l'horloge du navigateur (dérive d'horloge client).
  - `journal` : tableau (éventuellement vide) des étapes, copie du tableau.
  - `log_tail` : **seulement** si `phase == 'failed'` et que l'entrée porte
    `:log_tail` (déjà borné à `LOG_TAIL_BYTES` par le superviseur) ; `nil`
    sinon. Jamais de lecture du fichier log dans `enrich_status`, jamais de
    `log_tail` sur un poll stable non-`failed`.
- **`log_tail` / `journal` ne dépassent jamais leurs bornes** ; `enrich_status`
  reste tolérant (table non-Hash → payload inchangé ; entrée superviseur sans
  `:state` → champs ajoutés à `nil`/`[]`, pas de crash).
- Auth/CSRF/`MAX_*_BODY` inchangés.

### Q8.2 — `phase_since` et alignement `@clock`

- `entry[:phase_since]` = epoch secondes, estampillé par `@clock.call` du
  superviseur (déjà injecté, `-> { Time.now.to_i }` en prod) à **chaque**
  changement d'état, dans le même point d'écriture sous `@mutex` que
  `entry[:state]` (helper privé unique `transition(entry, state, step:, detail:)`,
  nom définitif au plan).
- `started_at` reste l'ancrage uptime-only, estampillé seulement au passage
  `ready` (HF15) — jamais réutilisé pour la durée de phase.
- `phase_since` est initialisé à la création de l'entrée (`start`).
- Qui tick la durée : le poll 1 s ; `phase_elapsed` est recalculé par le serveur
  à chaque `/control/status`. Aucun tick client séparé, aucun `setInterval`
  supplémentaire.

### Q8.3 — Forme du journal, vocabulaire, rétention/reset

- Entrée : `{ "ts" => <epoch int @clock>, "step" => <string>, "detail" => <string|nil> }`
  (`detail` omis ou `nil` si absent ; clés string dans le JSON).
- **Vocabulaire `step` whitelisté (10 valeurs, fermé)** :
  `stopping`, `terminating`, `exited`, `restarting`, `starting`, `spawning`,
  `waiting_ready`, `ready`, `stopped`, `failed`.
  - `stopping` : début d'une opération stop/restart/switch sur ce backend
    (état → `stopping`).
  - `terminating` : TERM envoyé (début réel de `terminate` avec un pid) ;
    `exited` : enfant confirmé mort (fin de `terminate`, après le join).
  - `restarting` : entrée en backoff (manuel `detail: "attempt N"`, auto
    `detail: "auto attempt N"`).
  - `starting` : début de spawn ; `spawning` : un enfant vient d'être spawné
    (répété une fois par tentative, max 3 sur EADDRINUSE) ;
    `waiting_ready` : boucle de readiness commencée.
  - `ready` : état `ready` atteint (après `started_at` estampillé).
  - `stopped` : `stop` terminé. `failed` : `detail` = code superviseur
    (`engine_exited`, `timeout`, `port_exhausted`, `spawn_failed`, …).
  - `detail` est toujours un code/numéro fixé côté serveur (jamais de sortie
    d'engine, de pid, de port ni de message libre) ; rendu en texte échappé.
- **Rétention** : ring buffer en mémoire, **`JOURNAL_MAX = 20`** dernières
  entrées par backend ; au-delà on jette les plus anciennes. Perdu au restart du
  serveur (pas de disque). Le superviseur remplace le tableau
  (`entry[:journal] = (old + [new]).last(JOURNAL_MAX)`), ne le mute jamais en
  place — `status`/`statuses` font `entry.dup` (peu profond), les snapshots
  restent donc stables.
- **Reset** : le journal d'un backend est remis à `[]` au **début** de chaque
  nouvelle opération sur ce backend (`start`, `stop` non-idempotent, `switch`
  pour le backend cible, `restart` accepté). Un `stop` sur déjà `stopped`
  (retour ok immédiat) ne touche rien. Un `restart` refusé
  (`restart_limit`/`restart_refused`) ne touche ni le journal, ni l'état, ni
  `phase_since`. L'auto-restart du reaper (`maybe_restart`) **continue** le
  journal de l'échec (pas de reset) : on voit `failed` → `restarting` →
  `starting` → `ready` dans le même panneau.
- Toutes les écritures d'état/journal sous `@mutex` ; `stop` doit écrire
  `stopping` **avant** `terminate` (aujourd'hui l'entrée reste `ready` pendant
  tout TERM/KILL — c'est le bug racine du délai invisible).

### Q8.4 — `engineState` + `restarting` : précédence et cas `stopping`

- `ENGINE_STATE_VARIANT` (derive.js) = whitelist gelée de **6** états :
  `running: success`, `stopped: secondary`, `starting: warning`,
  `stopping: warning`, `restarting: warning`, `unknown: danger`.
  Le test « exactly five states » devient six.
- Phase labels (nouvelle whitelist `ENGINE_PHASE_LABELS` / `enginePhaseLabel` dans derive.js — les noms `PHASE_LABELS` / `phaseLabel` sont déjà pris par le vocabulaire live `prefill`/`thinking`/`writing`/`tool_call`, derive.js:76,188 ; ne pas réutiliser,
  vide → `EM_DASH`) : `stopped: Stopped`, `stopping: Stopping`, `starting:
  Starting`, `waiting_ready: Waiting for readiness`, `restarting: Restarting`,
  `ready: Ready`, `failed: Failed`. Aucune chaîne serveur utilisée comme texte
  ou classe hors de ces maps.
- Prédicat partagé exporté : `isTransient(backends)` → vrai si un backend a
  `phase` (ou `state` si `phase` absent) ∈ `TRANSIENT_PHASES = stopping,
  starting, waiting_ready, restarting`. Utilisé par `engineState` et par la
  cadence de poll dans `controls.js` (import depuis `derive.js`).
- **Précédence `engineState` (remplace la table actuelle, ordre exact)** :
  1. aucune entrée `backends` → `unknown` ;
  2. un backend `state === 'failed'` ou `phase === 'failed'` → `unknown`
     (`failed` reste `unknown`, inchangé ; le détail est dans le panneau +
     `log_tail` + err-banner) ;
  3. `busy && pendingKind === 'start'` → `starting` ;
  4. `busy && (pendingKind === 'stop' || pendingKind === 'switch')` → `stopping` ;
  5. un backend `phase === 'restarting'` → `restarting` (prime sur
     `activating`/`starting`/`stopping`) ;
  6. un backend `phase === 'stopping'` → `stopping` (visible en continu, plus
     seulement via busy+pendingKind) ;
  7. un backend `phase === 'starting' || phase === 'waiting_ready'` ou
     `state === 'activating'` → `starting` ;
  8. `active` (`active === true || state === 'active'`) et `publisherReachable`
     → `running` ;
  9. `active` mais pas encore reachable → `starting` ;
  10. sinon → `stopped`.
- `stopping` pendant un switch : `busy+pendingKind='switch'` couvre la fenêtre
  POST en vol ; une fois le POST rendu et `busy` libéré, la phase `stopping`
  résiduelle (switch lancé par auto_switch ou par un autre client) garde le
  badge `stopping` via la règle 6.

### Q8.5 — Boucle busy/poll, garde 300 s vs `wait_ready` 600 s

- **Pas de timeout client dur** (ni 90 s, ni 300 s, ni 600 s) : la réponse du
  POST porte le verdict. `ACTION_TIMEOUT = 300` est la garde du daemon
  (`ActionGuard` → réponse 504 `timeout`, qui arrive comme une réponse HTTP
  normale) ; le `wait_ready` superviseur (600 s) n'est donc JAMAIS atteint via
  `/control/action` : la garde tue le child à 300 s et le backend aboutit à
  `failed`/`engine_exited` (pas à « souvent waiting_ready »). La borne
  effective vue par le dashboard est 300 s. Un rejet réseau de `fetch` libère
  `busy` avec l'erreur.
- **`action(kind, backend)` :**
  1. `if (busy) return` (inchangé) ; `busy = true`, `pendingKind = kind`,
     `emit()`.
  2. Annule le timer de poll en attente et déclenche un `refresh()` immédiat
     (le panneau montre la phase dès le début du POST) ; la cadence passe à
     `fastPollMs` (1000) tant que `busy` ou transitoire.
  3. `requestJson(actionUrl, { method POST, JSON body {action, backend,
     confirm:true} })` (helper de la phase 7, réutilisé tel quel).
     - 2xx (`{ok:true,…}`) : `error` inchangé (le refresh suivant le vide).
     - non-2xx : `error = "action ${kind} failed: ${code}"` quand `code` existe
       (ex. `action switch failed: timeout`), sinon `action ${kind} failed` ;
       `emit()`.
     - rejet réseau : même format sans code.
  4. Dans les deux cas, un refresh de confirmation est attendu (relecture
     serveur, pas de devinette).
  5. **Libération de `busy`** : après ce refresh de confirmation,
     - succès ET état stable (`!isTransient(backends)`) → `busy = false`,
       `pendingKind = null` ;
     - succès ET encore transitoire → `busy` reste vrai, `pendingKind` reste
       `kind`, le poll continue à 1 s ; chaque poll réussi stable libère `busy`
       (même chemin dans le handler de `refresh`) ;
     - échec HTTP/réseau (y compris `timeout`) → `busy = false`,
       `pendingKind = null` dès que le refresh de confirmation est terminé
       (l'état transitoire éventuel reste affiché par le badge et le panneau) ;
     - `daemonDown` (refresh en échec) → `busy = false`, `pendingKind = null`.
  6. `emit()` après chaque transition ; `refresh()` parcourt le même chemin
     (pas de timer zombie, pas de double poll).
- **Cadence de poll** : `nextPollMs() = (busy || isTransient(data?.backends))
  ? fastPollMs : pollMs`, avec options injectées `pollMs = 5000`,
  `fastPollMs = 1000`. Le timer est armé dans le `finally` existant avec
  `nextPollMs()` ; quand `busy` passe vrai/faux ou qu'un refresh montre un
  changement transitoire/stable, le timer en attente est recalculé (annuler +
  réarmer) pour ne pas attendre 5 s après la fin d'une transition.
  Plancher 1 s, aucune cadence plus rapide, aucun poll en plus quand tout est
  stable (retour 5 s existant).
- **`update()`** : inchangé (libère `busy` à la réponse comme aujourd'hui) ;
  il hérite seulement de la cadence rapide pendant son vol.
- **Pas de nouveau TIMEOUT côté JS, pas de nouvel AbortController lié au POST.**

### Q8.6 — Erreurs d'action : exploiter `code`/`error`

- Réutiliser exactement `requestJson` de la phase 7 (fetch → si
  `!response.ok`, tente `response.json()`, extrait `json.code` et lève une
  `Error` portant `.code`, null si absent ; retourne le JSON parsé).
- `action()` branche ce helper ; `setSetting`/`loadSettings` ne changent pas en
  phase 8.
- Format `err-banner` : `action ${kind} failed: ${code}` si code (valeurs
  serveur existantes : `engine_exited`, `timeout`, `port_exhausted`,
  `restart_limit`, `restart_refused`, `busy`, `invalid_backend`, `spawn_failed`,
  `stop_failed`, `start_failed`, `unknown_error`), sinon `action ${kind} failed`.
- `refresh()` conserve `control status unavailable` + `daemonDown` (inchangé).
  Un refresh réussi vide `error` (inchangé).

### Q8.7 — Panneau progression/log dans ControlsView

- **Emplacement** : dans la carte `Engine control` existante, entre la
  bannière d'état/hint du sélecteur et la table « Backend details » (ou juste
  après cette table — au plan ; pas de nouvelle vue, pas de nouvelle carte).
  `<section class="progress-panel" aria-label="Switch progress">`, **pas
  d'`aria-live`** (le poll 1 s spammerait).
- **Backend concerné (un seul, pas d'agrégat)** :
  `progressBackend = backends.find(b => isTransientPhase(b.phase)) || backends.find(b => b.backend === selected) || backends.find(b => b.backend === backendName) || null`
  (préfère le backend transitoire pour rendre visibles les switchs auto ;
  sinon le backend sélectionné dans « Engine unit » ; sinon le backend actif).
- **Visibilité** : panneau **caché** quand `progressBackend` est null, ou bien
  sans `journal` non vide ET sans `log_tail` (premier chargement inchangé, pas
  d'état vide verbeux). Dès qu'une opération démarre (journal non vide),
  il apparaît ; il reste affiché après `ready`/`stopped` (dernier journal) et
  après `failed` (journal + `log_tail`).
- **Contenu (dans l'ordre)** :
  - titre : `Switch progress — {backend}`
  - ligne phase : `Phase: {enginePhaseLabel(phase)} · {fmtUptime(phase_elapsed)}`
    (reuse `fmtUptime`, `EM_DASH` si absent)
  - liste des étapes : `{#each journal as e (e.ts + e.step)}` →
    `{timeLabel(e.ts)} {stepLabel(e.step)}` + ` — {e.detail}` si `detail` non
    vide. `stepLabel` = whitelist 10 steps ci-dessus (mêmes libellés anglais que
    `enginePhaseLabel` : `terminating: Terminating`, `exited: Exited`,
    `spawning: Spawning`, `stopped: Stopped`, …) ; step inconnu → `EM_DASH`
    (jamais de chaîne serveur brute).
  - si `phase === 'failed'` et `log_tail` non vide :
    `<pre class="log-tail">{log_tail}</pre>` (texte échappé, scrollable
    `overflow:auto; max-height: 12rem`, jamais tronqué côté client : le serveur
    a déjà borné à 2048 o).
- **CSS** : réutiliser les classes existantes (`side-line`, `badge`, `num`,
  `err-banner`) ; ajouter au plus `.progress-panel` et `.log-tail` dans
  `app.css`, zéro nouveau token de palette. Light/dark validés visuellement.
- La colonne `State` de la table « Backend details » reste inchangée (state
  daemon) ; la phase vit dans le badge d'état et le panneau. Les backends
  ajoutés par `enrich_status` (ex. `mock`) apparaissent dans la table comme les
  autres (port/requests/uptime/state dérivé).

### Q8.8 — Rétention du journal dans les polls stables (5 s)

- `journal` est renvoyé à **chaque** `/control/status` (poll 1 s et 5 s) pour
  chaque entrée superviseur ; il n'est vidé par aucun poll. Il ne disparaît que
  par reset à la prochaine opération sur ce backend, par débordement (>20), ou
  au restart du serveur.
- `log_tail` n'est renvoyé qu'en `failed` ; il reste donc visible pendant les
  polls 5 s suivants tant que la phase est `failed`.
- Conséquence UI : après un switch réussi ou un échec, le panneau garde le
  dernier journal quand le poll retombe à 5 s.

## Contrat / flux de données

- **Superviseur** (`supervisor.rb`) :
  - `entry` gagne `:phase_since` (int) et `:journal` (array). `:state` prend le
    vocabulaire fin. Écritures via un helper privé unique sous `@mutex`.
  - Séquence `start` : entrée créée `{state:'starting', phase_since:, journal:[starting], …}`
    → spawn → `state:'waiting_ready'` + steps `spawning`,`waiting_ready` →
    `state:'ready'` + `started_at`, step `ready` ; échec → `state:'failed'` +
    step `failed` (detail code), `:log_tail` comme aujourd'hui.
  - Séquence `stop` : si déjà `stopped` → ok sans écriture ; sinon reset
    journal, `state:'stopping'` + step `stopping` → `terminate` (steps
    `terminating` si pid, `exited` à la fin) → `state:'stopped'` + step
    `stopped`.
  - Séquence `restart` (accepté) : reset journal, `stopping`/`terminating`/
    `exited` → `state:'restarting'` + step `restarting` (detail `attempt N`)
    → backoff → `starting`… comme `start` ; les refus (`restart_limit`,
    `restart_refused`) ne touchent rien.
  - Séquence `switch` : `stop` sur chaque running != cible (reset propre au
    backend), `start` sur la cible.
  - Reaper : `failed` + step `failed` (detail `engine_exited`) ; `maybe_restart`
    enchaîne `restarting` (detail `auto attempt N`) → `starting` sans reset.
  - `terminate` : note `terminating` (pid présent) et `exited` (fin).
  - `status`/`statuses` : `entry.dup` inchangé (journal remplacé, jamais muté).
- **Router** (`router.rb` `enrich_status`) : merge par nom pour les entrées
  existantes + ajout des entrées superviseur manquantes (triées, `state`
  dérivé, `active` = phase ready) ; champs `phase`, `phase_since`,
  `phase_elapsed`, `journal`, `log_tail` (failed seulement). `server_reply` /
  `settings_route` inchangés.
- **Daemon** (`server.rb`) : `status_reply` et `BACKENDS` inchangés ;
  `SupervisorRunner#state_of` couvre seulement les nouveaux noms de phase
  (`waiting_ready`→`activating`, `stopping`→`inactive`, etc.).
- **Frontend derive.js** : `ENGINE_STATE_VARIANT` 6 états ; `engineState`
  réécrit selon la précédence Q8.4 ; `ENGINE_PHASE_LABELS`, `stepLabel` (B1 corrigé : `PHASE_LABELS`/`phaseLabel` sont déjà pris, derive.js:76,188 — ne pas réutiliser),
  `isTransient(backends)` / `isTransientPhase(phase)` exportés.
- **Frontend controls.js** : options `fastPollMs = 1000` ; `nextPollMs()`
  (busy || transitoire) ; `action()` utilise `requestJson` ; règle de
  libération de `busy` ; réarmement du timer quand la cadence change ;
  `state` (data/error/busy/pendingKind/daemonDown/settings/settingsError/
  updateMessage) inchangé — aucun champ nouveau.
- **Frontend ControlsView.svelte** : panneau `Switch progress` (Q8.7) ; import
  `isTransient`, `enginePhaseLabel`, `stepLabel`, `fmtUptime` depuis `derive.js` ;
  `controls.svelte.js` inchangé (rien de nouveau à forwarder).

## Fichiers et surfaces touchés

| Fichier | Changement |
|---|---|
| `lib/citri/router/supervisor.rb` | `:state` fin, `:phase_since`, `:journal`, helper de transition, steps aux points de transition, reset/retention, `BUSY_STATES` et prédicats mis à jour, `state_of` n'est pas ici |
| `lib/citri/router.rb` | `enrich_status` : `phase`/`phase_since`/`phase_elapsed`/`journal`/`log_tail`, ajout des backends superviseur absents de `backends` |
| `lib/citri/dashboard/server.rb` | `SupervisorRunner#state_of` : mapping des nouveaux noms de phase (seule ligne utile ; `status_reply`/`BACKENDS` intacts) |
| `frontend/src/lib/derive.js` | `ENGINE_STATE_VARIANT` +`restarting`, `engineState` réécrit, `ENGINE_PHASE_LABELS`, `stepLabel`, `isTransient`/`isTransientPhase` |
| `frontend/src/lib/controls.js` | `fastPollMs`, `nextPollMs`, cadence, `action()` via `requestJson`, libération `busy` sur état stable/échec, `err-banner` code serveur |
| `frontend/src/lib/ControlsView.svelte` | panneau `Switch progress` (phase, durée, journal, `log_tail`) |
| `frontend/src/app.css` | `.progress-panel`, `.log-tail` (aucun token nouveau) |
| `test/router_supervisor_test.rb` | phases écrites avant blocage, journal (forme, bornes, reset, reaper), `phase_since` |
| `test/router_test.rb` | `enrich_status` : champs ajoutés, backend superviseur absent, `log_tail` failed-only |
| `test/server_test.rb` | `state_of`/`is_active` sur les nouveaux phases |
| `frontend/test/controls.test.js` | `engineState` restarting/stopping/phase, 6 variants, `isTransient`, cadence 1 s/5 s, `busy` tenu, codes d'action |
| `frontend/test/page-controls.test.js` | assertions statiques du panneau (aria-label, journal, `<pre>`, pas d'aria-live, labels via derive) |

Non touchés : `frontend/src/lib/controls.svelte.js`, `lib/citri/dashboard/config.rb`,
`lib/citri/router/catalog.rb`, `/control/settings` (phase 7), `status_reply`,
`BACKENDS`, allowlist `/control/action`, audit log.

## Cas limites et modes d'échec

- **Daemon down pendant un switch** : `refresh()` échoue → `daemonDown`, `busy`
  libéré, panneau garde les dernières données (ou caché si aucune) ; pas de
  timer 1 s zombie (cadence calculée sur `data` null/busy false → 5 s).
- **POST qui ne répond jamais** : `busy` reste vrai (boutons désactivés), le
  poll continue à 1 s ; si le fetch rejette (socket coupé), `error` est posé et
  `busy` libéré. Pas de timeout client dur — un timeout plus court que les
  gardes serveur couperait un switch en cours (rejeté, brainstorm §3).
- **Réponse 504 `timeout`** : `error = "action <kind> failed: timeout"`, `busy`
  libéré ; la phase réelle visible au poll suivant (souvent `waiting_ready` ou
  `failed`) continue d'alimenter le panneau ; le badge reste `starting`/etc.
- **POST ok mais état encore transitoire** (auto-switch concurrent, reaper) :
  `busy` tenu, polls 1 s, libération au premier refresh stable.
- **Backend hors `BACKENDS` (ex. `mock`) démarré au boot** : présent dans
  `/control/status` via `enrich_status` (state dérivé, `active` = ready,
  `phase`/`journal`), visible dans la table et le panneau ; non pilotable via
  `/control/action` (inchangé, 400 `invalid_backend`).
- **Backend jamais démarré** : pas d'entrée superviseur → l'entrée daemon
  existante n'a ni `phase` ni `journal` ; badge `stopped` (ou `unknown`), panneau
  caché.
- **`stopping` long (TERM_GRACE 15 s → KILL, TERM_DEADLINE 90 s)** : phase
  `stopping` visible dès le clic, étapes `stopping` → `terminating` → `exited`
  → `stopped` (ou `restarting` pour un restart) ; `mounted` nil pendant la
  phase → requêtes 503 `model_not_loaded` au lieu d'être envoyées à un engine
  mourant.
- **`wait_ready` long (jusqu'à 600 s)** : phase `waiting_ready` + step, durée
  qui avance à chaque poll 1 s ; `timeout` → `failed` + step `failed`
  (detail `timeout`) + `log_tail`.
- **Refus de restart** (`restart_limit`, `restart_refused`) : 502 avec code,
  err-banner, journal/état inchangés.
- **Entrée superviseur sans `:state` / fake de test** : champs `phase: nil`,
  `journal: []`, pas de crash.
- **Table superviseur non Hash / `statuses` indisponible** : payload inchangé
  (test existant `test_control_status_without_supervisor_table_is_unchanged`).
- **Journal > 20 étapes** (boucle de retry/auto-restart) : seules les 20
  dernières restent.
- **Poll stable (5 s)** : `journal`/`log_tail` toujours inclus (Q8.8), donc pas
  de clignotement du panneau au retour à 5 s.

## Non-goals (Ponytail scope notes)

- Pas de SSE, pas de nouvel endpoint, pas de fetch séparé pour le journal.
- Pas de changement du vocabulaire protocole daemon (`active|activating|inactive|failed`)
  ni de `status_reply`/`BACKENDS`/allowlist `/control/action`.
- Pas de persistance du journal (mémoire seulement), pas de lecture fichier log,
  pas de correspondance avec l'audit log.
- Pas de refonte de la politique retry/backoff ni des constantes
  `wait_ready`/`TERM_GRACE`/`TERM_DEADLINE`/`ACTION_TIMEOUT`.
- Pas de timeout client dur, pas de cadence < 1 s, pas de poll en plus en état
  stable.
- Pas de viewer de logs, pas de filtre, pas d'historique d'actions transverse,
  pas d'agrégat multi-backends dans le panneau.
- Pas de nouvelle dépendance frontend, pas de nouveau token de palette, pas de
  changement de la colonne `State` de la table backend.
- Pas de toucher à `settings` (phase 7), `loadSettings`, `setSetting`,
  `update()`, `controls.svelte.js`.

## Points de test

### `test/router_supervisor_test.rb`

- `start` écrit `starting` avant le spawn puis `waiting_ready` pendant le poll
  de readiness (fake spawn/prober bloquant) ; au final `ready` + step `ready`.
- `stop` écrit `stopping` avant `terminate` (fake kill/sleep bloquant : l'état
  lu pendant TERM est `stopping`, pas `ready`) et finit `stopped` ; journal
  `stopping, terminating, exited, stopped`.
- `restart` accepté : `stopping` → `restarting` (detail `attempt 1`) →
  `starting`…`ready` ; `restart_limit`/`restart_refused` : état/journal/
  `phase_since` inchangés.
- Journal : forme exacte `{ts: <clock>, step:, detail:}` ; ordre ; reset au
  début d'un `stop`/`start` ; cap à 20 ; auto-restart du reaper continue le
  journal (`failed` → `restarting` → `starting`).
- `phase_since` : estampillé au `@clock` injecté à chaque transition ;
  `started_at` toujours seulement au `ready`.
- `stop` sur déjà `stopped` : aucun journal/état modifié.
- Reaper en `stopping` : mort de l'enfant ne passe pas à `failed`.

### `test/router_test.rb` (`enrich_status`)

- Entrée existante : `phase`, `phase_since`, `phase_elapsed`, `journal`
  présents, `state`/`active` daemon inchangés.
- Entrée superviseur absente de `backends` (ex. `mock` en `ready`) : ajoutée en
  fin de tableau, `state:'active'`, `active:true`, champs de phase présents.
- `log_tail` présent quand `phase == 'failed'`, absent/nil sinon (y compris
  `ready` avec un `:log_tail` résiduel).
- Fake sans `:state`/`:journal`/`:phase_since` → pas de crash, valeurs
  nil/[].
- Les tests existants d'uptime (:338), `publisher_reachable` et
  « sans table superviseur » restent verts.

### `test/server_test.rb`

- `SupervisorRunner#is_active` : `starting|waiting_ready|restarting` →
  `activating`, `ready` → `active`, `failed` → `failed`,
  `stopping|stopped|absent` → `inactive`.

### `frontend/test/controls.test.js`

- `engineState` : `phase:'restarting'` → `restarting` (prime sur
  `activating`/busy start) ; `phase:'stopping'` → `stopping` sans busy ;
  `phase:'waiting_ready'` → `starting` ; `failed` → `unknown` ; table
  existante à préserver.
- `ENGINE_STATE_VARIANT` : 6 clés gelées, `restarting` = `warning`.
- `isTransient` : vrai pour stopping/starting/waiting_ready/restarting, faux
  pour ready/stopped/failed/absent.
- Cadence : poll 5 s stable ; un `data.backends` transitoire → poll suivant à
  1 s ; `busy` → 1 s ; retour 5 s dès stable + POST terminé (fakeClock avance
  de 1000/5000).
- `busy` : tenu après POST 2xx tant que le refresh de confirmation montre une
  phase transitoire, libéré au premier refresh stable ; libéré immédiatement
  sur réponse non-2xx (ex. 504 `timeout`) après le refresh de confirmation ;
  `daemonDown` libère `busy`.
- Codes d'action : 502 `{code:'engine_exited'}` → `error` contient
  `action switch failed: engine_exited` ; 504 `timeout` → `timeout` ;
  réponse sans code → `action stop failed` ; rejet réseau → même format.
- Un seul POST par action malgré busy tenu ; `action()` pendant busy tenu est
  ignoré.
- `requestJson` réutilisé (pas de second helper) ; tests `setSetting` de la
  phase 7 inchangés.

### `frontend/test/page-controls.test.js`

- Panneau : `aria-label="Switch progress"`, `enginePhaseLabel`, `stepLabel`,
  `fmtUptime`, `{#each journal as e`, `log_tail`, `<pre class="log-tail">`,
  absence d'`aria-live`, import `isTransient` depuis `#lib/derive.js`.
- `ControlsView` ne construit aucune classe/texte à partir de `b.phase` /
  `e.step` hors helpers whitelistés.

### Vérification manuelle (gate PO)

- Captures light/dark : switch en cours (badge `stopping`/`starting`, panneau
  avec étapes horodatées + durée qui avance), échec (`failed` + `log_tail`),
  stable après switch (panneau dernier journal, poll revenu à 5 s).

## Déféré au plan (choix d'implémentation, aucune décision produit)

- Noms des helpers privés Ruby (`transition`, `note`, `reset_journal`,
  `derive_state` dans enrich_status) et factorisation exacte mutex/lectures.
- Emplacement exact du panneau dans la carte (avant ou après la table
  « Backend details »), structure HTML/CSS fine de `.progress-panel` /
  `.log-tail` (max-height, scroll, spacing).
- Mécanique exacte de réarmement du timer de poll dans `controls.js` (annuler +
  réarmer vs déclencher immédiatement) et de l'attente du refresh de
  confirmation dans `action()` (chaînage promesses).
- Découpage en vagues/tâches et affectation de worktrees (backend superviseur,
  router enrich, frontend derive+controls, ControlsView+CSS, tests).
- Noms des tests et ordre des assertions dans les suites existantes.
- Mise à jour éventuelle du README (non requise par la phase).

## Hypothèses vérifiées

- `Supervisor` : `@clock` déjà injecté (`-> { Time.now.to_i }` en prod,
  `server.rb:824`) ; `entry.dup` dans `status`/`statuses` ; le reaper capterait
  une mort d'enfant pendant `stop` s'il n'est pas exclu explicitement
  (`supervisor.rb:293-304`).
- `enrich_status` (`router.rb:196-221`) fusionne par nom et laisse le payload
  intact si la table est absente/non Hash.
- `status_reply` (`server.rb:244-253`) et `SupervisorRunner#state_of`
  (`server.rb:922-931`) sont le seul mapping vers le vocabulaire daemon.
- `controls.js` : `refresh()` arme le timer dans `finally` avec `pollMs` fixe
  (`controls.js:66-74`) ; `action()` ignore le status et libère `busy` dans
  `finally` (`:78-103`) ; `update()` a son propre cycle (`:110-141`).
- `derive.js` : `ENGINE_STATE_VARIANT` est une whitelist gelée de 5 clés testée
  en `controls.test.js:46-56` ; `engineState` suit la table documentée
  (`:38-55`).
- `ControlsView.svelte` : `busy`/`pendingKind`/`data`/`selected`/`backendName`
  déjà dérivés ; `settingsEnabled = !daemonDown` (ne change pas) ;
  `ENGINE_STATE_VARIANT[state] || 'secondary'` pour le badge.
- La phase 7 fournit `requestJson` dans `controls.js` (07-CONTEXT Q7.8) et ne
  touche ni `action()`, ni `update()`, ni le superviseur. La phase 8 exécutée
  après la 7 réutilise ce helper tel quel.

## Questions ouvertes bloquantes

Aucune.
