# Phase 11 — Auto-update workflow : PLAN

Base: branche `fix/auto-update-workflow` (off `dev`), worktree
`.agents/worktrees/auto-update-workflow`. L'executor est déjà lancé sur cette
branche : toutes les tâches ci-dessous s'exécutent en **série, mono-slot**
(`omniroute/combo-coding-local`), dans **ce même worktree**
`auto-update-workflow` (pas de worktree supplémentaire — la livraison reste un
seul commit/PR). Les tâches marquées `serial` partagent `server.rb` ou dépendent
d'une précédente ; 11-03 et 11-04 touchent des fichiers disjoints mais restent
sérielles du fait du mono-slot.

Références : `.planning/debug/autoupdate-workflow-eval.md` §1-§4,
`.planning/notes/AUTOU-UPDATE-BRAINSTORM.md` §4-§6,
`.planning/debug/update-fail-no-log-restart.md`, `11-CONTEXT.md`.
Aucune modification de production par le planner ; aucun push/PR/merge/tag.

## Goal

Après un update réussi, le service sort réellement et redémarre (systemd
`Restart=always` ou OpenRC `supervise-daemon`) sur le gem neuf ; si l'update
échoue, le service reste sur l'ancien gem sans restart ; et chaque étape/issue
est identifiable dans le service log (gem, version, code, durée, tail), avec un
message d'échec UI spécifique. `audit.jsonl` reste code-only.

## Success criteria (acceptation)

1. `install_signal_traps` (server.rb:639-646) exécute `exit!(0)` même si `stop`
   lève ; un TERM réel avec `stop` raising sort le process en ≤ 5 s (statut 0).
2. `on_restart` (server.rb:736) écrit `control restart requested: TERM self pid=<pid>`
   avant `Process.kill('TERM', Process.pid)` (délai 1 s conservé) ; les deux
   lignes de boot (server.rb:776 et 780) incluent `(citri-server <VERSION>)`.
3. `note_update_step` (server.rb:341-352) miroite chaque step sur `@logger` avec
   `gem`, `step`, `detail` (apres le mutex, jamais d'exception) ; le journal
   mémoire `/control/status` garde sa forme `{ts, step, detail}` et sa borne 20.
4. `Updater#update` (updater.rb:54-98) enrichit les détails d'étape (`verifying`
   = `<version> sha=<12>`, `installing`/`ready` = `<version>`, `fetching` nil,
   `failed` = code) et écrit une ligne d'issue par gem via un logger injecté
   (`gem`, `version`, `outcome`, `code`, `duration_ms`, `tail`).
5. `Updater#gem_install` (updater.rb:121-159) garde un tail stderr borné à 2048
   octets (au lieu de 200) + scrub UTF-8, inclut le message d'exception dans le
   rescue ; le contrat `[ok, tail]` et `failed: {gem, code, log}` est conservé.
6. `templates/citri-server.openrc` contient `supervisor=supervise-daemon`,
   `respawn_delay=3`, `respawn_max=0` et plus de `command_background=false` ; le
   test d'install OpenRC vérifie le rendu.
7. `frontend/src/lib/controls.js` `update()` (191-210) lit le corps non-2xx et
   affiche `Update failed: <error sans préfixe>` ou `Update failed (<code>)` ou
   le message générique si corps absent/invalide ; busy/erreur inchangés.
8. `audit.jsonl` (clés, format, code-only) et le contrat HTTP update sont
   inchangés ; aucun token/URL/chemin dans l'audit ou la réponse.
9. Gates : suite Ruby complète verte (Docker `ruby:3.3`), tests frontend verts,
   `npm run build` OK, bundle local reconstruit pour `dashboard_build_test`,
   CHANGELOG `Unreleased` mis à jour, artefacts `11-CONTEXT.md`/`11-PLAN.md`
   présents (cette phase est rétroactive).

## Évidence vérifiée (ne pas re-rechercher)

- Eval §1.1 : chaîne restart `server.rb:404-419` (`maybe_restart`),
  `server.rb:732-736` (`on_restart` self-TERM, `sleep 1`), `server.rb:639-645`
  (`install_signal_traps`, `Thread.new { stop; exit!(0) }`), template systemd
  `citri-server.service:10-24` (`Restart=always`, `RestartSec=3`), OpenRC
  `citri-server.openrc:1-17` (aucun respawn).
- Eval §1.3 : hazards résiduels — `exit!(0)` hors `ensure` (644), `stop` sans
  garde (129-133), pas de log restart/completion.
- Eval §2.2-2.3 : pas de troisième service ; changements minimaux = trap
  `ensure` (644), log restart (404-419/736), logs de §3.3, `controls.js:191-197`.
- Eval §3.1-3.2 : audit JSONL code-only (`AUDIT_KEYS server.rb:52`, colonne
  audit), journal en mémoire `/control/status` (`server.rb:331-398`, perdu au
  restart), `Updater#gem_install` jette stdout et tronque stderr à 200
  (`updater.rb:128-156`), rescue `e.class.name` (158), logs de restart absents.
- Eval §3.3 : recommandations exactes par fonction (gem_install, update,
  note_update_step, maybe_restart/on_restart, controls.js).
- Eval §4.2 : `147c820` sur `dev` seulement ; logs/restart silencieux ; UI
  générique ; trap/shutdown ; suite Ruby Docker 3.3 501 runs / 2971 assertions.
- Brainstorm §5(f), §6 : option recommandée Restart=always + exit path ;
  logs étape/issue, tail borné, version au boot, toast code serveur.
- Code actuel (worktree executor) : `server.rb:341-352` `note_update_step`
  ignore `gem` dans le payload et n'écrit pas au logger ; `404-419` ne loggue
  pas le succès ; `639-646` `Thread.new { stop; exit!(0) }` ; `736`
  `Thread.new { sleep 1; Process.kill('TERM', Process.pid) }` ; `776/780`
  lignes listening sans version ; `updater.rb:54-98` émet des steps sans
  version ; `121-159` `[ok, err[0, 200]]` et `[false, e.class.name]` ;
  `controls.js:191-197` message générique ; `citri-server.openrc:14`
  `command_background=false`.
- Tests existants : `test/shutdown_test.rb` (topologie réelle TERM/INT, SSE),
  `test/server_test.rb:740-1160` (FakeUpdater, update_daemon, journal/status),
  `test/server_test.rb:1697-1716` (rendu OpenRC), `test/updater_test.rb:195-286`
  (steps/detail), `frontend/test/controls.test.js:603-844` (update messages).
- `lib/citri/dashboard/version.rb` : `VERSION = '0.1.11'` (la constante chargée
  est `Citri::Dashboard::VERSION`).

## Implémentation par sous-système

### A. Restart hardening + logs de cycle de vie (server.rb)

- **Trap (639-646)** :
  ```ruby
  Signal.trap(sig) do
    Thread.new do
      begin
        stop
      ensure
        exit!(0)
      end
    end
  end
  ```
  `stop` (129-133) reste inchangé (l'`ensure` garantit la sortie même si
  `@server&.close` lève) ; commentaire actualisé.
- **Restart (736)** : ajouter le helper module
  ```ruby
  def self.restart_after_update(stderr:, delay: 1)
    Thread.new do
      sleep delay
      stderr.puts("control restart requested: TERM self pid=#{Process.pid}")
      Process.kill('TERM', Process.pid)
    end
  end
  ```
  et remplacer le lambda par
  `on_restart = async ? nil : -> { restart_after_update(stderr: stderr) }`.
  Le délai 1 s et l'ordre reply→log→TERM sont conservés ; `maybe_restart`'
  `control restart failed` (417) reste inchangé.
- **Boot (776, 780)** : suffixer les deux lignes
  `stdout.puts("citri-server: listening on http://#{bind_addr}:#{...} (citri-server #{Citri::Dashboard::VERSION})")`
  (respectivement `webrick.config[:Port]` en async et `http_port` en bloquant).
- Ne pas toucher : `UPDATE_TIMEOUT`, `ActionGuard`, `maybe_restart` logique,
  `@restart_pending`, `citri-server.service`.

### B. Logs d'update (server.rb + updater.rb)

- **`note_update_step(gem, step, detail)` (server.rb:341-352)** :
  - inchangé pour le journal (`{ ts, step, detail[0,64] }`, anneau 20).
  - après le bloc `@update_mutex.synchronize` (ne pas tenir le mutex pendant
    l'IO) : si `@logger`, écrire
    `update gem=<gem|-> step=<step> detail=<detail|->` via `@logger.puts`,
    sous `rescue StandardError; nil` (le callback ne lève jamais).
- **`run_update` (296)** : instancier l'Updater par défaut avec le logger :
  `(@updater || Updater.new(logger: @logger)).update(on_step: on_step)`.
  Ne pas changer le reste de `run_update` (audit, reply, restart pending).
- **`Updater#initialize`** : kwarg `logger: nil` ; `@logger = logger`.
- **`Updater#update` (54-98)** :
  - conserver l'ordre des étapes ; details :
    - `fetching` : `nil` (inchangé) ;
    - `verifying` : `"#{version} sha=#{sha[0, 12]}"` ;
    - `installing` : `version` ;
    - `ready` : `version` ;
    - `failed` : code (inchangé).
  - mesurer `gem_started` (monotonic ms) au début de chaque gem et
    `duration_ms` à l'issue ; écrire une ligne par gem via un helper privé
    `log_outcome(gem:, version:, outcome:, code: nil, duration_ms:, tail: nil)`
    (no-op si `@logger` nil ; `@logger.puts` sous rescue) :
    `update gem=<gem> version=<v|-> outcome=<installed|failed> code=<code|-> duration_ms=<n> tail=<tail|->`.
    - succès : `outcome=installed`, `code=-`, `tail=-` ;
    - échec `install_failed` not-ok : `outcome=failed`, `code=install_failed`,
      `tail=<err borné>` (le tail de l'erreur) ;
    - autres échecs : `outcome=failed`, `code=<code>`, `tail=-` ;
    - ne jamais laisser le logging changer le hash de retour ni lever.
  - tous les retours (`success`, failures, rescue) gardent leur forme actuelle ;
    `installed` partiel et `failed: {gem, code, log}` inchangés.
- **`Updater#gem_install` (121-159)** :
  - borne stderr à `INSTALL_LOG_TAIL_MAX = 2048` octets (tail = fin du flux,
    `byteslice(-MAX..)` avec garde pour les chaînes courtes, `.scrub`) ;
  - retourne `[ok, tail]` (signature 2-uplets conservée) ;
  - rescue : `[false, "#{e.class}: #{e.message}" borné/scrubbé]` ;
  - constante ajoutée dans Updater (ne pas dépendre de Server) ;
  - pas de nouveau code `install_timeout` (Ponytail note).
- **Ne pas toucher** : `fetch_gem`, `default_gems`, `catalog_engine_gems`,
  `BASE_GEMS`, `INSTALL_TIMEOUT_S`, `Signal`/audit, `close_update_state`,
  `update_state_payload`.

### C. OpenRC respawn (templates/citri-server.openrc)

- Remplacer `command_background=false` (l.14) par :
  ```sh
  supervisor=supervise-daemon
  respawn_delay=3
  respawn_max=0
  ```
  Garder le reste du template (`command`, `command_args`, `user`, `directory`,
  `start_pre`) ; `respawn_max=0` = illimité (parité `Restart=always`).
- Aucun changement du template systemd.

### D. Frontend error codes (frontend/src/lib/controls.js)

- Dans `update()` (176-210), le `.then` devient `async (response) => { ... }` :
  - `response && response.ok` : inchangé (`holding = true`,
    `updateMessage = 'Update installed — service restarting'`).
  - non-2xx : si `typeof response.json === 'function'`, `await response.json()`
    sous try/catch ; si objet :
    - `code = typeof body.code === 'string' ? body.code : null` ;
    - `error = typeof body.error === 'string' ? body.error.trim() : ''` ;
    - retirer le préfixe `update failed:` (regex insensible casse/espaces) ;
    - `error` non vide → `` `Update failed: ${error}` `` ;
    - sinon `code` → `` `Update failed (${code})` `` ;
    - sinon message générique actuel `'Update failed — see the service log'`.
  - corps absent/invalide/rejet → message générique (ne pas lever).
  - `.catch`/`.finally`, `holding`, `busy`, `pendingKind`, `updateMessage`
    sur succès et messages de rejet inchangés ; `update()` ne touche jamais
    `error`.
- Aucun changement de `InfoView.svelte`, `derive.js`, `controls.svelte.js`, CSS.

### E. CHANGELOG.md

- Sous `## Unreleased`, ajouter (sans bumper la version) :
  - `### Fixed` : trap de sortie durci (`ensure exit!(0)`), OpenRC
    `supervise-daemon` respawn, log restart + version au boot.
  - `### Changed` : logs d'update explicites par étape/gem (version, durée,
    tail stderr élargi 2048) dans le service log ; le toast UI affiche le code
    d'échec serveur.
- Ne pas dupliquer l'entrée existante `Restart after dashboard update` (47-52) ;
  la compléter ou ajouter une ligne distincte.

## Tâches (sérielles, mono-slot, worktree `auto-update-workflow`)

### Task 11-01 — Restart hardening + boot/restart logs (server.rb, tests) — serial (server.rb)

- **Files** : `lib/citri/dashboard/server.rb`, `test/shutdown_test.rb`,
  `test/server_test.rb`.
- **TDD RED** :
  1. `shutdown_test.rb` : étendre le script enfant `SERVE_CHILD_SCRIPT` avec un
     mode `stop_raises` (prepend/reopen `Daemon#stop` pour lever) ; nouveau test
     `test_serve_sigterm_exits_even_when_stop_raises` : TERM réel, sortie ≤ 5 s,
     statut 0. Avant fix, le thread trap meurt avant `exit!(0)` → timeout.
  2. `server_test.rb` : test unitaire du helper `restart_after_update` (stub
     `Process.kill` pour enregistrer sans tuer, `delay: 0.01`, StringIO stderr) :
     ligne `control restart requested: TERM self pid=<pid>` écrite AVANT
     l'appel `TERM` ; `assert_match(/\(citri-server #{Citri::Dashboard::VERSION}\)/, out)`
     dans le test serve existant (ou nouveau test de boot).
- **GREEN** : décisions A (trap `begin/ensure/exit!(0)`, helper
  `restart_after_update`, suffixe VERSION aux deux lignes listening).
- **Verification** : ciblé `ruby -Ilib -Itest test/shutdown_test.rb test/server_test.rb`
  (Docker ruby:3.3), puis full `rake test` après chaque tâche.
- **Commit** : `fix(11): harden restart trap and log restart/version at boot`.

### Task 11-02 — Explicit update step/outcome logs + widened stderr (serial: server.rb/updater.rb)

- **Files** : `lib/citri/dashboard/server.rb`, `lib/citri/dashboard/updater.rb`,
  `test/server_test.rb`, `test/updater_test.rb`.
- **Dependency** : 11-01 (server.rb), puis 11-02.
- **TDD RED** :
  - `server_test.rb` : avec `@logger` StringIO et `FakeUpdater` à steps, après
    update `@logger.string` contient `update gem=citri step=fetching`,
    `step=ready`, etc. ; journal et audit inchangés ; pas de token dans les logs.
  - `updater_test.rb` : mettre à jour les attentes de steps des tests existants
    (`verifying` = `"0.2.1 sha=<12 premiers caractères du SHA>"`,
    `installing`/`ready` = `"0.2.1"`) ; nouveaux tests
    `logger:` StringIO : ligne `update gem=citri-server version=0.2.1
    outcome=installed code=- duration_ms=<n> tail=-` ; échec install not-ok :
    `outcome=failed code=install_failed ... tail=<stderr>` ; `install` raising :
    `code=install_failed`, pas de crash ; taille tail ≤ 2048 ; logger qui lève
    ne casse pas le contrat ; `Updater#gem_install` retourne un tail ≤ 2048
    (helper/constant test).
- **GREEN** : décisions B ; `run_update` passe `logger: @logger` à
  `Updater.new` ; `note_update_step` log après mutex ; détails enrichis ;
  `gem_install` borne 2048 + message d'exception.
- **Verification** : ciblé `updater_test.rb server_test.rb` puis full `rake test`.
- **Commit** : `feat(11): log update steps/outcomes and widen install stderr`.

### Task 11-03 — OpenRC respawn (serial after 11-02, fichiers disjoints)

- **Files** : `lib/citri/dashboard/templates/citri-server.openrc`,
  `test/server_test.rb` (test openrc).
- **TDD RED** : étendre
  `test_install_renders_openrc_script_when_service_openrc` :
  `assert_includes script, 'supervisor=supervise-daemon'`,
  `respawn_delay=3`, `respawn_max=0`, `refute_includes script, 'command_background='`.
- **GREEN** : décision C.
- **Verification** : `ruby -Ilib -Itest test/server_test.rb` ; full `rake test`.
- **Commit** : `feat(11): respawn citri-server under OpenRC supervise-daemon`.

### Task 11-04 — Frontend failure codes (serial after 11-03; fichiers disjoints)

- **Files** : `frontend/src/lib/controls.js`, `frontend/test/controls.test.js`.
- **TDD RED** : ajouter les tests de messages :
  - `{ ok:false, status:409, json:() => Promise.resolve({ code: 'busy' }) }`
    → `'Update failed (busy)'` ;
  - `{ code: 'timeout' }` → `'Update failed (timeout)'` ;
  - `{ code: 'update_failed', error: 'update failed: citri (install_failed)' }`
    → `'Update failed: citri (install_failed)'` ;
  - JSON invalide / réponse sans `json` → `'Update failed — see the service log'`
    (tests existants conservés) ;
  - `busy`/`pendingKind`/`error`/`daemonDown` inchangés.
- **GREEN** : décision D.
- **Verification** : `NPM_CONFIG_CACHE=/tmp/citri-dashboard-npm-cache npm test`
  dans `frontend/` ciblé `node --test test/controls.test.js`, puis `npm test`
  complet ; `npm run build` et copie du bundle vers
  `lib/citri/dashboard/build/` (répertoire gitignored, prérequis
  `dashboard_build_test`, non commité).
- **Commit** : `feat(11): surface server update failure codes in the UI`.

### Task 11-05 — CHANGELOG (serial, après les tâches code)

- **Files** : `CHANGELOG.md`.
- **GREEN** : décision E.
- **Commit** : `docs(11): changelog for auto-update restart and logs`.

### Task 11-06 — Verification loop (serial, gate final)

1. Rebuild frontend bundle (si pas déjà fait) :
   `cd frontend && npm run build && rm -rf ../lib/citri/dashboard/build &&
   mkdir -p ../lib/citri/dashboard/build && cp -R build/. ../lib/citri/dashboard/build/`.
2. Ruby full gate (Docker `ruby:3.3`, gems minitest/rake/rack/rackup/webrick) :
   `docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc "gem install 'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"`.
   Attendu : 0 failures/errors (baseline eval §4.2 : 501 runs / 2971 assertions,
   plus les nouveaux tests).
3. Frontend : `npm test` (tout vert) ; vérifier `controls.test.js`.
4. Tests ciblés TDD : relancer `shutdown_test.rb`, `server_test.rb`,
   `updater_test.rb`, `controls.test.js`.
5. Vérifier `git diff` : aucun changement hors fichiers listés (pas d'audit,
   pas de service systemd, pas de nouveau schéma) ; CHANGELOG présent ;
   `audit.jsonl` code-only.
6. Vérification manuelle PO (hors executor) : update réel sur cachyos →
   journald montre `update gem=...`, `control restart requested`, boot
   `(citri-server <VERSION>)`, service actif sur la nouvelle version ; UI échec
   busy/timeout affiche le code. Release/déploiement = gate PO (deliver
   `147c820` + ce fix vers `main`, version > `0.1.12`).
- **Commit** : pas de commit de vérification (le cas échéant, commit unique
  d'artefacts `.planning/phases/11-autoupdate-workflow/`, `ROADMAP.md`,
  `STATE.md` sur la branche fix ; livraison `main` exclut `.planning`).

## Contract tables (exact, no design decisions left)

### Step log line (Daemon)
`update gem=<gem|-> step=<step> detail=<detail|->`
- ex : `update gem=citri-server step=verifying detail=0.2.1 sha=3f2a1b9c0d4e`
- ex : `update gem=citri step=ready detail=0.2.1`
- ex échec : `update gem=citri step=failed detail=install_failed`

### Updater step details
| step | detail |
|---|---|
| `fetching` | `nil` |
| `verifying` | `"#{version} sha=#{sha[0, 12]}"` |
| `installing` | `version` |
| `ready` | `version` |
| `failed` | code (`metadata_failed`, `download_failed`, `checksum_mismatch`, `install_failed`) |

### Updater outcome log line (per gem)
`update gem=<gem> version=<v|-> outcome=<installed|failed> code=<code|-> duration_ms=<n> tail=<tail|->`
- tail borné 2048 + scrub ; `-` si absent ; ligne supprimée/no-op si `@logger` nil.

### Restart/boot lines
- `control restart requested: TERM self pid=<pid>` (stderr, avant `Process.kill('TERM', pid)`).
- `citri-server: listening on http://<bind>:<port> (citri-server <VERSION>)` (stdout, les deux branches).

### UI update failure
- `error` non vide (préfixe `update failed:` retiré) → `Update failed: <reste>`
- sinon `code` → `Update failed (<code>)`
- sinon → `Update failed — see the service log`
- succès/rejet inchangés (`Update installed — service restarting`,
  `Update requested — service restarting; reconnecting…`).

### OpenRC template
```sh
supervisor=supervise-daemon
respawn_delay=3
respawn_max=0
```

## Edge cases / failure modes

| Cas | Comportement attendu |
|---|---|
| `stop` lève / double TERM | `ensure exit!(0)` sort le process (status 0) ; systemd/OpenRC relance |
| Reply update lent | `sleep 1` conservé ; log restart écrit juste avant le TERM |
| stderr > 2048 | tail tronqué fin de flux, UTF-8 scrub ; `/control/status.log_tail` ≤ 2048 |
| `gem install` lève | `install_failed`, log outcome avec message d'exception borné, pas de `:log` de process |
| logger nil / logger qui lève | aucun effet sur le contrat Updater/Daemon (no-op / rescue) |
| update échoue | pas de restart ; audit code-only ; logs étapes+outcome+tail |
| réponse UI non-JSON | message générique actuel ; busy libéré comme avant |
| OpenRC | supervise-daemon relance après sortie ; template rendu par install |
| boot après restart | ligne listening contient la version chargée |

## Assumptions

- Le dépôt worktree a déjà `147c820` (trap `serve_thread` + `exit!`) ; cette
  phase le durcit sans le réécrire.
- Le serveur tourne sous systemd (`Restart=always`) sur cachyos ; OpenRC
  `supervise-daemon` est disponible sur les distros supportées (à vérifier au
  rendu install si besoin).
- `@logger` Daemon est un IO-like répondant `puts` (StringIO en test) ; le
  `stderr` de `serve` est un IO.
- Aucun test ne dépend d'un timing > 5 s ; les nouveaux tests restent dans les
  bornes existantes (timeout 5 s dans shutdown_test).
- Le bundle frontend reconstruit localement est gitignored (R-07) ; CI le
  rebuild au release.

## Ponytail scope notes (skips délibérés)

- Pas de troisième service, broker, `systemd-run`, socket activation, rollback,
  health-check-on-port, ni zéro-downtime (brainstorm §4).
- Pas de persistance disque du journal d'update.
- Pas de refonte logger/rotation (stderr → journald).
- Pas de shutdown gracieux des engines avant `exit!(0)` (`shortcut:` commenté :
  systemd cgroup cleanup ; upgrade `supervisor.shutdown!` si engines orphelins/VRAM).
- Pas de nouveau code `install_timeout` ni `TimeoutStopSec` systemd dans cette
  phase (proposés par l'éval, hors brief d'exécution ; follow-ups séparés).
- Pas de scrub du tail stderr dans le service log (opérateur seulement) ; le
  status garde le scrub existant ; audit code-only.
- Pas de changement UI hors message d'erreur (InfoView/derive/CSS inchangés).
- Pas de nouveau worktree : un seul executor mono-slot sur
  `auto-update-workflow`.
- Tests : extension des suites existantes uniquement, pas de nouveau framework.

## Requirement coverage

| Requirement | Tasks |
|---|---|
| R-47 trap hardening + restart/boot logs | 11-01 |
| R-48 explicit update logs + widened stderr (audit inchangé) | 11-02 |
| R-49 OpenRC respawn | 11-03 |
| R-50 UI error codes + CHANGELOG + gates | 11-04, 11-05, 11-06 |

## Gates

- Executor : commits locaux sur `fix/auto-update-workflow` uniquement ; pas de
  push/PR/merge/tag/release.
- PO : release/déploiement cachyos (deliver `147c820` + phase 11 → `main`,
  publier > `0.1.12`, déployer, vérifier un update réel) ; validation visuelle
  éventuelle du toast.
