---
title: "Brainstorming conjoint — Phase 7 (engine par défaut au boot) + Phase 8 (switch UX : restarting, journal, polling)"
date: 2026-12-26
status: brainstorming (pré-discuss, aucun code)
scope: décisions partagées, points ouverts par phase, alternatives rejetées, notes ponytail
feeds: /gsd-discuss-phase 7, puis /gsd-discuss-phase 8
---

# Brainstorming Phases 7 + 8 — décisions partagées

Source PO : `.planning/ROADMAP.md` (R-33..R-39), `.planning/notes/EXPLORE-default-engine-2026-12-26.md`,
diagnostic vérifié au-dessus de R-36. Les décisions PO (défaut unique, effet au prochain
restart, validation catalogue, restarting + polling borné + journal/log_tail, pas de SSE)
ne sont pas rouvertes ici.

## 1. Décisions partagées recommandées (à trancher à la discuss 7 et porter à la 8)

### S1. Une seule source catalogue : `Router::Catalog.discover` (côté `@catalog` de `Router::Server`)

- **Phase 7** : options du `<select>` « moteur par défaut » et validation PUT =
  clés de `@catalog` déjà présent dans `Router::Server` (découverte `config_*.ru`,
  ordre trié déterministe). Aucun rescannage live : le catalogue est figé au démarrage
  comme celui du superviseur (`server.rb:868` et `822` découvrent déjà la même chose au
  boot).
- **Phase 8** : le journal/`phase` lit la table superviseur (elle-même alimentée par le
  catalogue). **Point de divergence à corriger dans la phase 8** : `status_reply` construit
  `backends` depuis `BACKENDS = { qwen4, muse }` (`server.rb:244-253`) et `enrich_status`
  ne fait que fusionner les entrées existantes (`router.rb:196-221`). Un engine du
  catalogue hors `BACKENDS` (ex. `mock`, hors liste fixe) démarré au boot via
  `CITRI_AUTOUP_BACKENDS` n'apparaît donc **pas** dans `/control/status` : ni état, ni
  phase, ni journal. Comme la phase 7 autorise le catalogue complet, `enrich_status` doit
  **ajouter** les entrées superviseur absentes de `backends` (État/phase dérivés,
  `active: state == 'ready'`) pour que défaut-au-boot et panneau de progression parlent des
  mêmes engines.
- **Ne pas élargir `/control/action`** : le daemon garde son allowlist `BACKENDS` (contrôle
  privilégié). Si `mock` est sélectionnable comme défaut mais pas contrôlable via Engine
  unit, l'aide du select doit le dire (voir Q7.5). Élargir l'allowlist = demande séparée.

### S2. Aucun nouvel endpoint — étendre les deux surfaces existantes

- **Phase 7** : `GET/PUT /control/settings` gagne `default_engine` (+ la liste des choix
  dans le GET, ex. `catalog: [...]`). Le GET settings est le seul endroit qui expose le
  catalogue ; pas besoin de le dupliquer dans `/control/status` (qui expose les backends
  runtime).
- **Phase 8** : `/control/status` gagne par backend `phase`, un timestamp de début de phase,
  `journal`, et `log_tail` (sur échec), fusionnés par `enrich_status` depuis
  `@supervisor.statuses`. **Ne pas changer le vocabulaire du protocole daemon**
  (`active|activating|inactive|failed`) : `state_of` (`server.rb:922-931`) continue de
  mapper `starting`/`restarting` → `activating` ; le détail `restarting`/phase arrive par
  `enrich_status`. (Alternative « faire remonter `restarting` par `state_of` » : casse le
  contrat daemon et ses tests pour zéro gain — rejetée, voir §3.)
- Auth session, règle CSRF JSON-only, `MAX_SETTINGS_BODY` (1024), `MAX_ACTION_BODY` : déjà
  couverts par les routes existantes, rien à ajouter.
- `log_tail` : ne jamais dépasser `LOG_TAIL_BYTES` (2048), seulement pour un backend en
  `failed`, via status (déjà authentifié).

### S3. `default_engine` (boot-only) et switch (runtime) sont totalement découplés

- Choisir un défaut n'appelle **jamais** `switch`/`start` ; un `switch`/`restart` réussi ne
  modifie **jamais** `CITRI_AUTOUP_BACKENDS`. Pas de case « appliquer maintenant ».
- **Interaction « défaut = engine actuellement running »** : rien de spécial — le PUT
  persiste, l'UI affiche juste « effet au prochain démarrage de citri-server ; utiliser
  Engine unit + Switch pour appliquer maintenant ». Si le défaut ≠ engine courant : même
  comportement (persistance seule), pas de bandeau de désaccord (déjà sauté en explore).
- **Settings vs busy d'action** : la section Settings garde son propre enablement
  (`settingsEnabled = !daemonDown`, inchangé HF14) même pendant un switch long (Phase 8
  tient `busy` jusqu'à ~minutes). Un PUT settings est rapide, boot-only, et n'interfère
  pas avec la boucle `/control/status` ; le désactiver pendant un switch ne ferait
  qu'ajouter un couplage sans besoin. (Si la discuss préfère verrouiller l'UI pendant
  `busy`, le faire côté ControlsView seulement, pas dans le core.)

### S4. Un seul traitement des réponses HTTP dans `controls.js` (réutilisé par les deux phases)

- Actuellement `action()` ignore le status (`controls.js:78-103`) et `setSetting()` jette
  le corps d'erreur (`controls.js:171-189` : « settings X failed »). Or le serveur répond
  déjà `{code:'invalid_settings'|'conf_write_failed'|'timeout'|...}` avec le bon status.
- **Décision partagée** : un petit helper interne (ex. `requestJson(url, init)`) qui lit
  `response.ok` + `json().code/.error` et alimente l'état d'erreur, utilisé par
  `setSetting` (Phase 7 : afficher `invalid_settings` / `conf_write_failed`) et par
  `action` (Phase 8 : plus de « ok » prématuré, code `timeout`/`engine_exited`/... remonté).
  Même pattern pour les deux : le serveur est la vérité, relecture après écriture.
- **« Re-read pattern » du journal** : réutiliser la relecture existante de `/control/status`
  (le poll) — le journal est un champ du payload status, **pas** un fetch séparé, pas un
  SSE. `loadSettings()` reste réservé à `/control/settings` (surtout ne pas l'appeler en
  boucle : il remet `stopped = false`).

### S5. Écriture conf avant état mémoire dans `settings_route` (correction racine partagée)

- Aujourd'hui le PUT mute `@busy_strict`/`@auto_switch` **puis** persiste (`router.rb:172-181`) :
  un `conf_write_failed` (500) laisse les flags runtime modifiés malgré l'échec. La Phase 7
  ajoute `default_engine` dans ce même handler : valider tout le body d'abord, puis
  persister (écriture conf atomique), puis mettre à jour l'état mémoire. Un 500 ne change
  alors rien, pour le nouveau champ comme pour les deux flags existants.
- `settings_persist` est étendu pour écrire `CITRI_AUTOUP_BACKENDS` (via `Config.set_key`,
  clé déjà dans `OPTIONAL`, `config.rb:31`) à côté de `CITRI_BUSY_STRICT`/`CITRI_AUTO_SWITCH`.
- `default_engine` GET : valeur lue au boot depuis la conf (`conf_with_overrides` inclus),
  tenue à jour en mémoire après PUT réussi ; **pas** de relecture live du fichier conf
  (cohérent boot-only et avec `--set` qui ne vaut que pour l'invocation).

### S6. Un vocabulaire d'état/phase unique, whitelisté côté frontend (`derive.js`)

- Le serveur expose **deux** champs par backend : `state` (compat daemon) et
  `phase` (état réel superviseur, ex. `stopped|stopping|starting|waiting_ready|restarting|ready|failed`
  + étapes de journal). Le frontend garde la règle existante : whitelists uniquement
  (`ENGINE_STATE_VARIANT`, labels de phase), jamais de chaîne serveur comme classe/texte libre.
- **Prédicat transitoire partagé** (`isTransient(backend)`) dans `derive.js` : utilisé à la
  fois par le badge/`engineState` (Phase 8) et par la cadence de poll (1 s ↔ 5 s) — une seule
  définition, sinon badge et polling divergeront.
- **Ne pas surcharger `started_at`** : il est estampillé seulement quand l'engine devient
  `ready` (`supervisor.rb:216`) et sert d'ancrage uptime (« depuis quand ready », HF15).
  La durée écoulée en phase transitoire a besoin d'un **champ dédié** (ex. `phase_since`,
  epoch du passage dans la phase courante, mis à jour à chaque transition) — c'est le
  point technique que R-36 « started_at-based duration » doit préciser.
- Pour que `stopping` et ses étapes existent, le superviseur doit **écrire l'état avant de
  bloquer** : `stop` marque `stopping` avant `terminate` (aujourd'hui l'entrée reste
  `ready` pendant tout le TERM/KILL), `start` marque `starting` puis `waiting_ready`, etc.
  Sans ça, le journal/phase ne reflète pas le délai réel.

### S7. Les mêmes contrats pinnés par les tests sont touchés deux fois

- Phase 7 et Phase 8 modifient les mêmes fichiers de test : `test/router_test.rb`
  (forme exacte de GET/PUT settings, `test:406,420,421`), `frontend/test/controls.test.js`
  (deepEqual `state.settings` `:275,295,356` ; whitelist exacte des 5 clés
  `ENGINE_STATE_VARIANT` `:46-56`), `frontend/test/page-controls.test.js` (regex statiques
  sur ControlsView `:103-119`). Décision : la Phase 7 livre le format additif ; la Phase 8
  étend sans casser (settings inchangé par la 8, status enrichi par la 7).

## 2. Points ouverts à trancher par la discuss

### Phase 7 (`/gsd-discuss-phase 7`)

1. **Forme wire de `default_engine`** : `null` vs `''` pour « aucun » (recommandation :
   `null` en GET JSON, accepté en PUT `null` ou `''`, conf écrite `''`), et nom du champ
   liste dans GET settings (ex. `catalog: ["mock","muse","qwen4"]`). Défaut omis du body
   PUT = inchangé (comme les flags) ; présent `null`/`''` = effacé.
2. **Conf existante multi-entrées** (`qwen4,muse` issue de `install --autoup`) : GET renvoie
   quoi ? Recommandation : première entrée non vide (ou `null`), pas de champ
   « legacy_list » (l'aide signale que sauvegarder écrase la liste).
3. **Atomicité du PUT** : un body mixte (flag valide + `default_engine` invalide) doit être
   refusé en entier (400 `invalid_settings`) sans rien persister ni muter.
4. **Libellés des options** : nom seul (`qwen4`) ou enrichi avec `engine` du catalogue
   (`Citri::Qwen4…` déjà parsé par `Catalog.engine_in`) ? Recommandation : nom seul + hint,
   plus petit diff ; enrichir seulement si le PO le demande.
5. **Cohabitation avec l'allowlist actions** : afficher dans l'aide que les engines hors
   `BACKENDS` (ex. `mock`) démarrent au boot mais ne se pilotent pas via Engine unit.
6. **Réordonnancement persist-before-mutate (S5)** : confirmer que le 500 laisse désormais
   les toggles runtime inchangés (changement de comportement mineur mais réel).
7. **Settings pendant un switch** : confirmer S3 (Settings restent actifs pendant `busy`).
8. **Message d'erreur UI** : afficher le `code` serveur (`invalid_settings`,
   `conf_write_failed`) via le helper S4, ou garder le texte générique actuel ?

### Phase 8 (`/gsd-discuss-phase 8`)

1. **Contrat état/phase** : confirmer S2 (daemon garde `active|activating|inactive|failed`,
   `enrich_status` ajoute `phase`/`phase_since`/`journal`/`log_tail` depuis le superviseur et
   **ajoute les backends du superviseur absents de `BACKENDS`**). Alternative : changer
   `SupervisorRunner#state_of` pour exposer `restarting` — rejeter (casse le protocole
   daemon, voir §3) sauf si la discuss juge le contrat daemon non sacré.
2. **Champ durée** : nom et sémantique de `phase_since` (epoch secondes, aligné sur le
   `@clock` injecté pour que les tests restent déterministes) ; `started_at` reste
   l'ancrage uptime-only. Qui tick la durée affichée : le poll 1 s suffit (pas de tick
   client séparé — plus simple).
3. **Forme du journal** : entrées `{ts, step, detail?}` ; vocabulaire `step` whitelisté
   (`stopping`, `terminating`, `waiting_vram`/`exited`, `spawning`, `waiting_ready`,
   `ready`, `failed`, `restarting`, `restarted`…) ; taille bornée (ex. 20 dernières par
   backend, en mémoire seulement, perdues au restart du serveur) ; reset au début de
   chaque action ou cumul ? Recommandation : reset par backend au démarrage d'une nouvelle
   transition, sinon le panneau mélange les actions.
4. **`engineState` + `restarting`** : ajouter `restarting` (variant `warning`) à
   `ENGINE_STATE_VARIANT` — les tests « exactly five states » deviennent six ; préciser la
   table de précédence avec `phase` (ex. `phase === 'restarting'` prime sur
   `activating` ; `failed` reste `unknown` ?) et le cas `stopping` (visible en continu, plus
   seulement via `busy+pendingKind`).
5. **Boucle busy/poll** : règle exacte de libération de `busy` — (a) le POST `/control/action`
   bloque déjà côté serveur jusqu'à la fin (start/switch/restart), (b) garder `busy` jusqu'à
   la réponse du POST **puis** un refresh qui confirme un état stable (ou l'échec) ; « server
   timeout » = réponse daemon `timeout` → HTTP 504 (garde `ACTION_TIMEOUT = 300 s` par
   `apply`, `server.rb:35` ; le `wait_ready` superviseur va jusqu'à 600 s — ne pas inventer
   un timeout client plus court qui couperait un switch encore en cours côté serveur ; borne
   client de secours seulement si le POST ne répond jamais). Poll 1 s déclenché dès qu'un
   backend est transitoire **ou** dès qu'une action est en vol ; retour 5 s dès que stable et
   POST terminé.
6. **Erreurs d'action** : exploiter `code`/`error` du JSON (ex. `engine_exited`, `timeout`,
   `port_exhausted`, `restart_limit`) dans `err-banner`, via le helper S4.
7. **Panneau progression/log** : emplacement dans la carte Engine control (pas de nouvelle
   vue) ; quel backend affiche-t-on (le backend sélectionné/actif de la table `backends` —
   pas un agrégat multi) ; contenu : phase courante + durée + liste horodatée des étapes ;
   `log_tail` seulement en `failed`, bloc `<pre>` scrollable tronqué à 2048 o. Panneau caché
   ou état vide explicite quand aucun journal.
8. **Durée de rétention du journal dans `/control/status`** : le poll 5 s en état stable
   renvoie encore le dernier journal (utile post-échec) — à confirmer pour ne pas vider le
   panneau dès le retour à 5 s.

## 3. Alternatives rejetées

- **Nouvel endpoint** (`/control/default-engine`, `/control/progress`, `/control/logs`) :
  auth/CSRF/limites/daemon à refaire, alors que settings et status existent — rejeté.
- **SSE pour le journal** : décision PO « pas de SSE » ; le poll adaptatif 1 s/5 s sur
  status couvre le besoin ; un second canal ajouterait auth, cycle de vie, tests.
- **Hot-apply du défaut dans le PUT** : transforme un PUT de setting en opération de
  plusieurs minutes, duplique Switch (confirmation, busy, audit, coupure des requêtes) —
  rejeté (PO).
- **Défaut liste ordonnée / multi-cochable / case « appliquer maintenant »** : surdimensionné
  pour « un moteur par défaut » ; le multi existant de l'installeur reste en CLI, écrasé au
  save avec aide explicite.
- **Indicateur « défaut ≠ moteur monté »** : pas de logique, un texte d'aide suffit (déjà
  écarté en explore).
- **Exposer `restarting` en changeant `SupervisorRunner#state_of`** : change le vocabulaire
  daemon (`active|activating|inactive|failed`), casse les fakes/tests du daemon et oblige à
  toucher `status_reply` ; le même signal est obtenu sans toucher ce contrat via `phase`
  dans `enrich_status`.
- **Rendre l'allowlist `/control/action` dynamique (catalogue)** : élargit une surface
  privilégiée (spawn de process arbitraire via nom de fichier) hors périmètre des deux
  phases.
- **Séparer journal et status (fetch dédié) ou persister le journal sur disque** : deux
  sources de vérité et I/O supplémentaires pour de la télémétrie éphémère.
- **Timeout client « dur » calé sur 90 s ou 600 s** : divergence garantie avec les gardes
  serveur (300 s par apply, 90 s terminate) ; c'est la réponse du POST qui porte le verdict.

## 4. Notes de périmètre Ponytail (ce qu'on saute volontairement)

- **Contrat** : 2 champs ajoutés à la fois, zéro endpoint neuf ; le détail Phase 8 est
  additif dans `enrich_status` (réutilise le tableau superviseur déjà fusionné).
- **UI Phase 7** : un `<select>` dans la section Settings existante (même bloc que les deux
  toggles, même pattern `setSetting`/re-read) + une ligne d'aide ; pas de nouvelle vue, pas
  d'indicateur de divergence, pas de confirm dialog pour un setting boot-only.
- **UI Phase 8** : un petit panneau (phase + durée + liste étapes + `log_tail` en échec)
  dans la carte existante ; pas de viewer de logs, pas de filtre, pas d'historique d'actions
  transverse, pas de nouvelles dépendances frontend.
- **Journal** : ring buffer en mémoire (~20 étapes/backend) alimenté aux seuls endroits de
  transition du superviseur ; pas de persistance, pas de relecture fichier, pas de
  correspondance avec l'audit log (l'audit reste par action; pas d'audit de setting).
- **Validation Phase 7** : membership catalogue + refus `,`/quote/newline + trim ; pas de
  migration des confs multi-entrées, pas de sanitizer générique, pas de rescannage
  catalogue à chaud.
- **Phase 8 états** : on expose les transitions utiles du superviseur (`stopping`,
  `waiting_ready`, `restarting`, `failed`, …) sans refondre sa politique de retry/backoff
  ni `wait_ready`/`TERM_GRACE`/`TERM_DEADLINE` ; pas de machine à états persistée.
- **Polling** : plancher 1 s, aucune cadence plus rapide, aucun poll supplémentaire quand
  tout est stable (retour 5 s existant).
- **Tests** : étendre les suites existantes (`router_test.rb`, `controls.test.js`,
  `page-controls.test.js`, `router_supervisor_test.rb`) ; pas de nouvelle suite dédiée.
