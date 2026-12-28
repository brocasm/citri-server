---
phase: 09-update-log-tail
status: discussed
discussed: 2026-12-28
source: ROADMAP R-40..R-43 + EXPLORE-update-log-tail-2026-12-28.md + research pm-researcher (2026-12-28) + discuss autonome (décisions PO déléguées au PM, aucune question bloquante)
---

# Phase 9 — Update : journal de progression + log_tail : CONTEXT (décisions verrouillées)

## Objectif

Rendre le processus d'update lisible en continu, comme le switch (phase 8) :
exposer la progression par gem (`fetching`, `verifying`, `installing`, `ready`,
`failed`) via un journal d'étapes horodaté dans `/control/status`, garder
`busy` tant que l'update n'a pasabouti, et afficher un panneau de progression +
`log_tail` stderr en échec dans la carte `update` de `InfoView`. Aucun
changement du contrat HTTP : le POST `update` reste synchrone ; la progression
devient visible pendant son vol via `/control/status` (déjà pollé à 1 s tant que
`busy`). Pas de SSE, pas d'async-isation du POST, pas de nouvel endpoint.

Critères de succès :

- `/control/status` porte un bloc `update` : `{ phase, phase_since, phase_elapsed,
  journal }` pendant l'update, et `log_tail` (seulement en `failed`).
- Le Daemon (`server.rb`) tient l'état d'update (`@update_state` + mutex propre),
  reset au démarrage de `run_update`, fermé sur terminal ; `status_reply` expose
  le bloc `update` (répondable pendant que `run_update` tient `@mutex`).
- `Updater#update` émet des événements de progression par gem (callback) et
  conserve le tail stderr de `gem_install` dans le hash de failure
  (`failed: {gem, code, log}`) ; contrat never-raises et codes inchangés.
- `controls.js` maintient `busy` jusqu'à l'état terminal du bloc `update`
  (ou réponse POST), puis poll continue ; `updateMessage` inchangé.
- `InfoView` montre un panneau de progression (phase courante, durée écoulée,
  étapes horodatées, `log_tail` en échec) dans la `.update-card` existante.
- `derive.js` gagne une whitelist de labels d'étapes d'update (`UPDATE_STEP_LABELS`
  / `updateStepLabel`) ; aucun texte/classe serveur hors de ces maps.
- La phase 8 reste intacte : `ControlsView`/`isTransient`/`ENGINE_STEP_LABELS`
  sans régression ; la colonne `State` du switch inchangée.

## Décisions verrouillées (PO déléguées au PM, ne pas rouvrir)

- **Ampleur : async + polling, SANS async-isation du POST.** Le POST `update`
  reste synchrone (contrat `UPDATE_TIMEOUT=3860`, `@restart_pending`, `on_restart`
  inchangés). La progression est lue par `/control/status` pendant le vol.
- **Journal côté Daemon** (`@update_state`), pas côté `Updater` (reconstruit à
  chaque appel : `(@updater || Updater.new).update`, server.rb:282 — illisible
  depuis `status_reply`).
- **`log_tail` : stderr brut de `gem install`, borné 2048 octets, `failed`
  seulement** — même régime que le switch. Tension avec la règle « pas de
  token/URL/chemin dans audit/réponse » (PLAN info-update-release) **notée pour
  la revue sécurité de la phase**, pas arbitrée à l'explore.
- **Pas de persistance disque** du journal (mémoire seulement, perdu au
  restart — comme le switch ; le restart de l'update efface l'état de toute
  façon via `on_restart`/`Process.kill TERM`).

## Résolutions des points ouverts

### Q9.1 — Où vit l'état d'update, forme du bloc

- **`@update_state` sur le `Daemon`** (instance `lib/citri/dashboard/server.rb`),
  protégé par son propre mutex (`@update_mutex`), distinct de `@mutex` (busy lock
  des actions) et de `@restart_mutex`. Forme :
  `{ phase:, phase_since:, journal: [] }` + `log_tail:` en `failed` seulement.
  `phase` ∈ whitelist fermée : `installing`, `failed`, `done` (et `nil` hors
  update en vol — le bloc est absent du status hors update).
- **Reset au démarrage** : `run_update` pose `@update_state` = `{ phase:
  'installing', phase_since: <clock>, journal: [<étape initiale>] }` avant
  d'appeler `Updater#update`. Fermeture terminal : `done` (succès) ou `failed`
  (échec, avec `log_tail`).
- **Lecture** : `status_reply` (server.rb:249) ajoute `update` au payload
  quand `@update_state` est non-nil. `status_reply` répond AVANT le `try_lock`
  de `run_update` (server.rb:182 vs 194) → le status reste répondable pendant
  que l'update tient le busy lock. Pas de deadlock (mutex distincts).
- **Bornes** : `journal` ring buffer `UPDATE_JOURNAL_MAX = 20` (même constante
  que le switch) ; `log_tail` borné à 2048 octets, `byteslice(-2048..).scrub`
  (UTF-8 safe), `failed` seulement, `nil` sinon.

### Q9.2 — Vocabulaire `step` de l'update (whitelist fermée)

- `fetching` : début du fetch d'un gem (metadata + bytes).
- `verifying` : SHA-256 vérifié, écriture du fichier `.gem` en cours.
- `installing` : `gem install` lancé (process `Open3.popen3`, sous
  `INSTALL_TIMEOUT_S=900`).
- `ready` : gem installé, cache refreshé, ajouté à `installed`.
- `failed` : fin d'update en échec (`detail` = code serveur).
- `done` : update réussi (phase terminal ; pas de `step`, phase=`done`).
- `detail` : **code serveur fixé** (gem déjà installé, `attempt`/`N`, ou code
  `metadata_failed`/`download_failed`/`checksum_mismatch`/`install_failed`) —
  jamais de sortie d'engine brute, de pid, de chemin ou de message libre. Rendu
  en texte échappé.
- Émission : callback `on_step(gem, step, detail)` passé à `Updater#update`
  (kwarg optionnel, défaut nil → no-op). `Updater` appelle le callback à chaque
  transition ; le callback (côté Daemon) écrit dans `@update_state` sous
  `@update_mutex`. Le callback ne lève jamais (rescue interne).

### Q9.3 — Conservation du stderr `gem_install` en échec

- `gem_install` retourne déjà `[ok, err[0,200]]` (updater.rb:147) — mais
  `update` jette `_err` (`ok, _err = @install.call(path)`, updater.rb:73).
- **Delta** : capturer `err` et le placer dans le hash de failure :
  `failed: { gem:, code:, log: <tail borné> }`. Borné à `LOG_TAIL_BYTES = 2048`
  (même constante que le switch, `router.rb:238`). Le tail est passé au bloc
  `update` du status par le Daemon (`@update_state[:log_tail] = failed[:log]`).
- `gem_install` inchangé dans sa signature (`[ok, err]`) ; seul `update` le
  consomme. `FakeUpdater` des tests peut renvoyer un `failed` avec `:log`.

### Q9.4 — `controls.js` : `busy` tenu pendant l'update

- `update()` (controls.js:160-191) pose `busy=true`, `pendingKind='update'`,
  POST, puis `finally` libère `busy` + `refresh()`. La cadence est déjà 1 s tant
  que `busy` (`nextPollMs`, controls.js:42-44) → le poll lit le bloc `update`.
- **Delta minimal** : `update()` peut libérer `busy` dès la réponse POST (le
  service peut se restart juste après). Mais pour rendre le panneau visible
  pendant l'update, il faut que `busy` reste vrai (cadence 1 s) tant que le bloc
  `update` du status n'est pas terminal. Option retenue : **`busy` maintenu
  jusqu'à ce qu'un refresh de confirmation montre `update.phase` absent (update
  fini/restart) ou `done`/`failed`**, libéré sinon. Pas de timeout client dur
  (le verdict POST arrive) ; un rejet réseau libère `busy` avec
  `updateMessage='…reconnecting…'` (déjà géré, controls.js:181-184).
- `updateMessage` inchangé (les trois messages existants). Pas de nouveau
  champ d'état, pas de nouvel `AbortController`.

### Q9.5 — Panneau de progression dans `InfoView`

- **Emplacement** : dans la `.update-card` existante (`InfoView.svelte:82`),
  sous le bouton `Confirm update` / le message `updateMessage`.
  `<section class="progress-panel" aria-label="Update progress">` (réutilise la
  classe `.progress-panel` du switch, phase 8 — pas de nouvelle CSS structurelle,
  éventuellement `.update-progress` pour le détail). **Pas d'`aria-live`** (poll
  1 s spammerait) — déjà le cas du switch.
- **Visibilité** : panneau caché quand il n'y a pas de `update` en vol ni de
  `journal`/`log_tail` (premier chargement inchangé). Dès qu'une update démarre
  (phase `installing`, journal non vide), il apparaît ; il reste affiché après
  `done`/`failed`.
- **Contenu (dans l'ordre)** :
  - titre : `Update progress` (ou `Update — restarting` en `done`) ;
  - ligne phase : `Phase: {updatePhaseLabel(phase)} · {fmtUptime(phase_elapsed)}`
    (reuse `fmtUptime`, `EM_DASH` si absent) ;
  - liste des étapes : `{#each journal as e (e.ts + e.step)}` →
    `{timeLabel(e.ts)} {updateStepLabel(e.step)}` + ` — {e.detail}` si `detail`
    non vide. Step inconnu → `EM_DASH` (jamais de chaîne serveur brute) ;
  - si `phase === 'failed'` et `log_tail` non vide :
    `<pre class="log-tail">{log_tail}</pre>` (texte échappé, scrollable,
    déjà borné côté serveur).
- **CSS** : réutiliser `.progress-panel`, `.log-tail`, `side-line`, `badge`
  existants ; au plus ajouter `.update-progress` dans `app.css`, zéro nouveau
  token de palette. Light/dark validés visuellement.
- `controls.svelte.js` : forwarder `update` (le bloc) depuis le status vers
  `InfoView` (le bloc arrive via `data.update`, pas via l'état controls — le
  status est déjà dans `controls.data`). Vérifier au plan que `InfoView` reçoit
  `controls.data.update`.

### Q9.6 — Réserve sécurité `log_tail` (à trancher en revue sécurité)

- Le `log_tail` expose le stderr brut de `gem install`, qui contient
  typiquement des chemins (`/root/.gem/...`, `/tmp/...`) et des URLs
  RubyGems. La règle « pas de token/URL/chemin dans audit/error/réponse »
  (PLAN info-update-release §audit) vise l'audit et le code d'erreur ; le
  `log_tail` est un **panneau de diagnostic** distinct (comme le `log_tail` du
  switch, déjà exposé brut). **La revue sécurité de la phase doit confirmer**
  que le `log_tail` update (borné, échec seulement, affiché dans le dashboard
  authentifié) reste acceptable, ou exiger un scrub chemins/URLs.
- À ce stade : pas de scrub (cohérence switch). Noté comme point de revue.

## Contrat / flux de données

- **Updater** (`lib/citri/dashboard/updater.rb`) : kwarg `on_step:` (callback
  `->(gem, step, detail)`), appelé à chaque transition de gem ; capture du
  stderr dans `failed: {gem, code, log}` ; contrat never-raises et codes
  inchangés. `gem_install` signature inchangée.
- **Daemon** (`lib/citri/dashboard/server.rb`) : `@update_state` + `@update_mutex` ;
  `run_update` reset/remplit/ferme ; callback `on_step` écrit dans
  `@update_state` ; `status_reply` ajoute `update` (phase/phase_since/
  phase_elapsed/journal, log_tail failed seulement, borné 2048, UTF-8 safe) ;
  audit inchangé (codes uniquement). `UPDATE_TIMEOUT`, `@restart_pending`,
  `on_restart` inchangés.
- **Frontend derive.js** : `UPDATE_STEP_LABELS` + `updateStepLabel` (whitelist) ;
  éventuellement `UPDATE_PHASE_LABELS` + `updatePhaseLabel` ; réutilisation de
  `fmtUptime`, `timeLabel`, `EM_DASH`.
- **Frontend controls.js** : `update()` maintient `busy` jusqu'à l'état terminal
  du bloc `update` (ou réponse POST) ; `updateMessage` inchangé ; cadence
  1 s héritée de `busy`.
- **Frontend InfoView.svelte** : panneau `Update progress` dans `.update-card` ;
  import `updateStepLabel`, `updatePhaseLabel`, `fmtUptime`, `timeLabel`,
  `EM_DASH` depuis `#lib/derive.js`.
- **Frontend controls.svelte.js** : forwarder `data.update` vers `InfoView` si
  non déjà disponible (à vérifier au plan).

## Fichiers et surfaces touchés

| Fichier | Changement |
|---|---|
| `lib/citri/dashboard/updater.rb` | kwarg `on_step:` ; capture stderr dans `failed[:log]` ; contrat inchangé |
| `lib/citri/dashboard/server.rb` | `@update_state` + `@update_mutex` ; `run_update` reset/remplit/ferme ; callback `on_step` ; `status_reply` ajoute `update` (borné, UTF-8 safe) |
| `frontend/src/lib/derive.js` | `UPDATE_STEP_LABELS`/`updateStepLabel` (+ phases si besoin) |
| `frontend/src/lib/controls.js` | `update()` busy maintenu jusqu'à terminal du bloc `update` |
| `frontend/src/lib/InfoView.svelte` | panneau `Update progress` (phase, durée, journal, `log_tail`) |
| `frontend/src/lib/controls.svelte.js` | forward `data.update` vers InfoView (si nécessaire) |
| `frontend/src/app.css` | `.update-progress` (au plus), réutilisation `.progress-panel`/`.log-tail` |
| `test/updater_test.rb` | callback `on_step` ; `failed[:log]` conservé ; contrat inchangé |
| `test/server_test.rb` | `status_reply` porte `update` (phase/journal/log_tail failed-only) ; audit propre ; reset au démarrage |
| `frontend/test/controls.test.js` | `update()` busy maintenu ; cadence ; pas de régression switch |
| `frontend/test/page-controls.test.js` (ou page-info) | assertions statiques du panneau update (aria-label, journal, `<pre>`, labels via derive) |

Non touchés : `lib/citri/router.rb` (`enrich_status` — l'update n'est pas un
backend superviseur ; le bloc `update` est ajouté directement dans
`status_reply` côté Daemon), `lib/citri/router/supervisor.rb`,
`/control/settings` (phase 7), `BACKENDS`, allowlist `/control/action`,
audit log (codes uniquement), `ControlsView` (phase 8 intact).

## Cas limites et modes d'échec

- **Update qui réussit** : phase `done`, reply `{ok:true, restart:true}` ;
  `on_restart` fire 1 s après ; le bloc `update` peut disparaître au restart.
  Le frontend libère `busy` sur la réponse POST (ou au refresh stable).
- **Update en échec (`checksum_mismatch`, `install_failed`, `metadata_failed`,
  `download_failed`)** : phase `failed`, `log_tail` stderr exposé ; audit
  inchangé (code court). Pas de restart.
- **Update en timeout (`UPDATE_TIMEOUT` 3860 s)** : `ActionGuard` tue le worker ;
  reply 504 `timeout` ; phase `failed` côté `@update_state` (ou absente après
  kill). Le frontend libère `busy` sur la réponse.
- **Daemon down pendant l'update** : `refresh()` échoue → `daemonDown`, `busy`
  libéré (chemin existant controls.js:97-105), panneau garde dernières données.
- **POST qui ne répond jamais / rejet réseau** : `updateMessage`
  `…reconnecting…` ; `busy` libéré sur rejet ; pas de timeout client dur.
- **Update concurrent** : `busy` garde `update()` non-réentrant ; `run_update`
  sous `@mutex` busy lock → un seul update à la fois.
- **`@update_state` non-nil au restart** : perdu (mémoire) — le bloc `update`
  disparaît du status au prochain démarrage ; pas de persistance.
- **Gem déjà installé avant échec** : `installed` partiel conservé dans le hash
  de failure ; journal `ready` pour les gems passés, `failed` pour le gem en
  échec ; le service ne restart pas (gems côte à côte, ancien actif).
- **Boucle > 20 étapes** : ring buffer 20 dernières (comme switch).

## Non-goals (Ponytail scope notes)

- Pas d'async-isation du POST `update` (contrat, timeout, restart inchangés).
- Pas de SSE, pas de nouvel endpoint, pas de fetch séparé pour le journal.
- Pas de scrub chemins/URLs du `log_tail` (décision ci-dessus ; sécurité de
  phase à confirmer ; fallback : codes+journal seuls).
- Pas de persistance disque du journal (mémoire seulement).
- Pas de changement de `UPDATE_TIMEOUT`/`INSTALL_TIMEOUT_S`/`BASE_GEMS`/
  `default_gems` (liste server-owned).
- Pas de nouvelle dépendance frontend, pas de nouveau token de palette.
- Pas de toucher au `ControlsView`/supervisor/router `enrich_status` (phase 8
  intacte), ni à `/control/settings` (phase 7).

## Points de test

### `test/updater_test.rb`
- Callback `on_step` : appelle `fetching`/`verifying`/`installing`/`ready` par
  gem dans l'ordre ; `failed` sur échec avec `detail` = code.
- `failed[:log]` : stderr de `gem_install` conservé (borné 2048) sur
  `install_failed` ; absent sur `metadata_failed`/`checksum_mismatch` (pas de
  process).
- Contrat inchangé : never-raises, codes existants, `installed` partiel.

### `test/server_test.rb`
- `run_update` reset `@update_state` (phase `installing`, journal non vide) ;
  `status_reply` pendant l'update porte `update: {phase, journal, …}`.
- `status_reply` en `failed` porte `log_tail` ; en `done`/hors update : absent
  ou `nil`.
- Audit inchangé : `update/ok` (duration), `update_failed` (code court), pas de
  token.
- Callback `on_step` alimente le journal ; reset au démarrage de `run_update`.

### `frontend/test/controls.test.js`
- `update()` : `busy` maintenu tant que le bloc `update` n'est pas terminal ;
  libéré sur réponse POST / état terminal ; `updateMessage` inchangé ; pas de
  régression sur `action()`/switch (phase 8).
- Cadence 1 s pendant l'update (héritée de `busy`).

### `frontend/test/page-controls.test.js` / page-info
- Panneau `Update progress` : `aria-label`, `updateStepLabel`, `fmtUptime`,
  `timeLabel`, `{#each journal as e`, `log_tail`, `<pre class="log-tail">`,
  absence d'`aria-live`, import depuis `#lib/derive.js`.
- `InfoView` ne construit aucune classe/texte hors helpers whitelistés.

### Vérification manuelle (gate PO)
- Captures light/dark : update en cours (panneau avec étapes horodatées + durée
  qui avance), échec (`failed` + `log_tail`), succès (`done`/restart). Thèmes
  clair/sombre + état busy/generating.

## Déféré au plan (choix d'implémentation, aucune décision produit)

- Noms des helpers privés Ruby (`reset_update_state`, `note_update_step`,
  bornage du tail) et factorisation mutex/lectures dans `run_update`.
- Emplacement exact du panneau dans `.update-card` et structure HTML/CSS fine
  (`.update-progress`, max-height, scroll).
- Mécanique exacte de maintien de `busy` dans `update()` (chaînage promesses,
  refresh de confirmation, libération sur terminal).
- Découpage en vagues/tâches et worktrees (backend updater+daemon, frontend
  derive+controls+InfoView, tests).
- Noms des tests et ordre des assertions dans les suites existantes.
- Mise à jour éventuelle du README/CHANGELOG (non requise par la phase).

## Hypothèses vérifiées

- `run_update` (server.rb:279-306) est synchrone sous `@mutex` busy lock ;
  `status_reply` (server.rb:249) répond avant le `try_lock` (server.rb:182) →
  status répondable pendant l'update ; `@restart_pending`/`on_restart`
  inchangés (server.rb:288, 641-645).
- `Updater#update` (updater.rb:54-89) n'a aucun état d'instance persistant ;
  `(@updater || Updater.new).update` (server.rb:282) reconstruit → journal
  côté Daemon obligatoire.
- `gem_install` retourne `[ok, err[0,200]]` (updater.rb:147) ; `_err` jeté
  (updater.rb:73) ; `INSTALL_TIMEOUT_S=900` (updater.rb:33) ; `BASE_GEMS`
  (updater.rb:24).
- `status_reply` payload (server.rb:249-258) : `ok, action, busy, backends,
  recent` ; aucun champ `update` aujourd'hui.
- `controls.js#update()` (controls.js:160-191) : `busy` pendant le round-trip,
  cadence 1 s héritée (`nextPollMs`, controls.js:42-44) ; `updateMessage` trois
  messages ; corps de réponse jamais lu.
- `InfoView.svelte:82-96` : `.update-card`, bouton confirm, `updateMessage`
  `role="status"` ; `canUpdate = hasUpdates(info) && controls && !controls.busy`.
- `derive.js` : `ENGINE_STEP_LABELS`/`stepLabel` (phase 8) ; whitelist pattern
  `whitelistLabel` réutilisable ; `fmtUptime`, `timeLabel`, `EM_DASH` existants.
- Phase 8 livrée sur cette base (`origin/dev` contient `ControlsView` panneau,
  `JOURNAL_MAX`, `enrich_status`) → réutilisation des classes `.progress-panel`
  / `.log-tail`.

## Questions ouvertes bloquantes

Aucune. (Réserve sécurité `log_tail` → revue sécurité de la phase, pas bloquant
pour le plan.)
