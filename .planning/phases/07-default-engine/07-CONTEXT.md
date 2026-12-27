---
phase: 07-default-engine
status: discussed
discussed: 2026-12-26
source: explore 2026-12-26 + brainstorm phases 7-8 + discuss 7 autonome (aucune question PO bloquante)
---

# Phase 7 — Engine par défaut au boot : CONTEXT (décisions verrouillées)

## Objectif

Depuis le dashboard, choisir quel engine démarre par défaut au démarrage de
`citri-server` (exactement un nom du catalogue runtime, ou aucun), persister ce
choix dans `~/.config/citri-server/server.conf` via la clé existante
`CITRI_AUTOUP_BACKENDS`, et le relire au boot suivant. Aucun hot-apply : le flux
immédiat reste le sélecteur « Engine unit » + bouton Switch.

Critères de succès :

- `GET /control/settings` expose `default_engine` + la liste `catalog`.
- `PUT /control/settings` accepte `default_engine` (nom du catalogue, `null`/`''`
  pour aucun), valide tout le body d'abord, persiste dans
  `CITRI_AUTOUP_BACKENDS`, et ne mute l'état mémoire qu'après persistance réussie.
- Un PUT invalide → `400 invalid_settings`, rien d'écrit, rien de muté.
- Un PUT dont la persistance échoue → `500 conf_write_failed`, état runtime
  inchangé (y compris `busy_strict`/`auto_switch`).
- L'UI Settings gagne un `<select>` « Default engine » (catalogue + « None »),
  une aide « prochain démarrage », et affiche le code d'erreur serveur.
- `CITRI_AUTOUP_BACKENDS` reste la seule source de vérité au boot (parsing
  `autoup!` inchangé).

## Décisions PO verrouillées (ne pas rouvrir)

- **Défaut unique** : exactement un engine ou aucun ; un save écrase une liste
  `install --autoup` multi-entrées (signalé dans l'aide du select).
- **Effet au prochain restart** : persistance seule, aucun `switch`/`start`
  implicite ; un switch réussi ne modifie jamais `CITRI_AUTOUP_BACKENDS`.
- **Validation au PUT** contre le catalogue runtime (`config_*.ru` / `@catalog`) :
  nom hors catalogue → `400 invalid_settings` ; sélection vide autorisée ;
  warn-skip au boot conservé.
- **Source des choix** : catalogue runtime, pas la liste fixe `qwen4`/`muse`.
- **Persistance** : `CITRI_AUTOUP_BACKENDS` via `Config.set_key`, aucune nouvelle
  clé de conf, aucun nouvel endpoint.

## Résolutions des points ouverts (brainstorm §2, phase 7, points 1–8)

### Q7.1 — Forme wire de `default_engine` et nom du champ catalogue

**GET `/control/settings` 200 (forme complète, ordre indifférent) :**

```json
{
  "busy_strict": false,
  "auto_switch": false,
  "default_engine": "qwen4",
  "catalog": ["mock", "muse", "qwen4"]
}
```

- `default_engine` : nom string du catalogue, ou `null` = aucun. **Jamais `''` en
  GET.** En mémoire, « aucun » est `nil`.
- Champ liste : **`catalog`**, tableau de noms seuls (strings), trié
  (`@catalog.keys.map(&:to_s).sort`). Pas d'objets `{name, engine, models}` — un
  nom suffit pour le select et la validation. `mock` y figure s'il a un
  `config_mock.ru`.
- **PUT body** : clé absente = inchangé ; `null` ou `''` (ou chaîne d'espaces
  seulement) = effacé (écrit `CITRI_AUTOUP_BACKENDS=''`) ; string `nom` (trim) =
  doit être une clé du catalogue.
- **PUT 200** renvoie exactement la même forme complète que GET (4 clés).
- Pas de champ `legacy_list`.

### Q7.2 — Conf existante multi-entrées (`qwen4,muse`)

- Au boot, `default_engine` = **première entrée non vide** de
  `CITRI_AUTOUP_BACKENDS` après `split(',').map(&:strip).reject(&:empty?)` —
  exactement le parsing de `serve` (`server.rb:654`). Liste vide/absente → `null`.
- Aucun champ supplémentaire, aucune migration de la conf.
- La valeur stockée est renvoyée telle quelle en GET **même si absente du
  catalogue courant** (ex. `.ru` supprimé ou fautif). L'UI affiche alors une
  option supplémentaire désactivée `<nom> (not installed)` pour ne pas montrer
  une autre valeur à la place ; l'utilisateur peut choisir « None » ou une
  entrée du catalogue.
- **Un PUT sans `default_engine` n'écrit jamais `CITRI_AUTOUP_BACKENDS`** : une
  liste multi-entrées existante survit aux changements de toggles. Seules les
  clés présentes dans le body sont persistées (voir Q7.3).

### Q7.3 — Atomicité du PUT mixte et validation

- Ordre imposé : parse JSON → **validation complète de tous les champs** →
  persistance → mutation de l'état mémoire.
- Toute erreur de validation (n'importe quel champ) →
  `400 { "error": "invalid settings", "code": "invalid_settings" }`, rien de
  persisté, rien de muté.
- Types :
  - `busy_strict` / `auto_switch` : absent ou `null` = inchangé ; booléen
    `true`/`false` = changement ; autre type → 400 (comportement actuel conservé).
  - `default_engine` : absent = inchangé ; `null` = effacé ; string = trim, vide
    → effacé, sinon **membership catalogue** (`@catalog.key?(name)`) **et** refus
    des caractères `,` `'` `"` `\r` `\n` (garde-fou avant `Config.set_key`, qui
    n'échappe pas les quotes) → sinon 400. Tout autre type (booléen, nombre,
    tableau, objet) → 400.
- Clés inconnues du body : ignorées (comportement actuel, aucun rejet nouveau).
- **Payload `settings_persist`** : hash contenant uniquement les clés présentes
  dans le body, normalisées : `:busy_strict` (bool), `:auto_switch` (bool),
  `:default_engine` (string, `''` pour « aucun »). Body sans aucun changement
  (`{}` ou `null` partout) : `settings_persist` n'est pas appelé, réponse 200
  avec l'état courant.
- `server.rb` écrit chaque clé présente uniquement :
  `CITRI_BUSY_STRICT` (`'true'`/`'false'`), `CITRI_AUTO_SWITCH`
  (`'true'`/`'false'`), `CITRI_AUTOUP_BACKENDS` (nom ou `''`).
- Erreur de persistance → `500 { "error": "conf write failed", "code":
  "conf_write_failed" }`, état runtime inchangé.
- Limite assumée : `Config.set_key` est atomique par clé, pas par lot. Un échec
  au 2e `set_key` après un 1er réussi laisse la conf partiellement écrite alors
  que la mémoire n'a pas bougé. Pas de transaction multi-clés dans cette phase
  (commentaire `ponytail:` à laisser dans `server.rb`).

### Q7.4 — Libellés des options

- Options = **nom seul** (`qwen4`, `muse`, `mock`…), aucun enrichissement avec
  `engine`/`models` du catalogue.
- Première option : valeur `""`, libellé exact **`None`** (défaut « aucun moteur
  au démarrage »).
- Option fantôme si `default_engine` stocké hors catalogue : libellé
  `<nom> (not installed)`, attribut `disabled`, sélectionnée tant que c'est la
  valeur courante.
- Ordre : `None`, puis `catalog` tel que renvoyé par le serveur (trié).

### Q7.5 — Aide du select (cohabitation allowlist actions + liste multi)

Le select porte `id="settings-default-engine"`, un `<label for=...>` texte
**`Default engine`**, et `aria-describedby="settings-default-engine-hint"`. Le
texte d'aide exact (anglais, cohérent avec le reste de ControlsView) :

> Default engine — starts when citri-server next boots; not applied now. Saving
> replaces any multi-entry autostart list (e.g. from install --autoup). Use
> Engine unit + Switch to change the running engine immediately. Engines outside
> the two Engine unit controls (e.g. mock) start at boot but cannot be started
> or stopped from here.

La ligne de bas de section Settings existante (« Hot toggles — applied
immediately and persisted to the server conf. ») devient :

> Toggles apply immediately; the default engine applies at the next citri-server
> start. All are persisted to the server conf.

Aucun dialog de confirmation, aucun bouton « apply now », aucun indicateur
« défaut ≠ moteur monté ».

### Q7.6 — Persist-before-mutate (S5) : comportement confirmé

- Confirmé : `settings_route` persiste **avant** de muter `@busy_strict`,
  `@auto_switch`, `@default_engine`. Un 500 laisse désormais les flags runtime
  inchangés — changement de comportement mineur mais réel, testé.
- `Config::OPTIONAL` contient déjà `CITRI_AUTOUP_BACKENDS` (`config.rb:31`) :
  **aucune modification de `config.rb`**.
- `build_router` lit `default_engine` depuis la conf (`conf_with_overrides`
  inclus, donc `--set` de l'invocation gagne au boot) via le même parsing que
  Q7.2, et le passe à `Router::Server.new`. Après un PUT réussi, la valeur GET
  vient de l'état mémoire ; **pas de relecture live du fichier conf**.

### Q7.7 — Settings pendant un switch (`busy`)

- Confirmé S3 : `settingsEnabled = !daemonDown` reste inchangé. Les Settings
  (toggles + select) restent actifs pendant qu'une action moteur est en vol ;
  aucun couplage `busy → Settings`, aucun verrou UI ajouté, aucun passage par
  la machine `busy/pendingKind`.
- `setSetting` garde le pattern non optimiste : PUT puis `loadSettings()`. Pas
  de nouveau flag « saving » ni de désactivation pendant le PUT (parité avec les
  toggles). Si l'utilisateur change deux fois vite, le dernier PUT gagne côté
  serveur.
- Comportement UI verrouillé : le select affiche la valeur de
  `controls.settings.default_engine` (source serveur). Après un PUT refusé ou
  échoué, l'affichage revient à la valeur serveur précédente (pas d'état local
  optimiste qui reste sur l'option choisie). L'implémentation exacte (relire /
  restaurer via l'événement ou une liaison contrôlée) est au plan.

### Q7.8 — Message d'erreur UI : afficher le code serveur

- Ajouter dans `controls.js` un helper interne `requestJson(url, init)` (S4) :
  fetch, si `!response.ok` tente `response.json()` et extrait `json.code`,
  lève une `Error` portant `.code` (null si absent) ; retourne le JSON parsé.
- En phase 7, **`setSetting`** consomme ce helper. Format de `settingsError` :
  `settings ${name} failed: ${code}` quand un code existe (ex.
  `settings default_engine failed: invalid_settings`), sinon fallback actuel
  `settings ${name} failed`.
- `loadSettings()` garde son comportement et son message `settings unavailable`
  (un échec de lecture ne bascule pas `daemonDown`).
- `action()` n'est **pas** modifié en phase 7 (le helper S4 y sera branché en
  phase 8, R-38). `update()` inchangé.

## Contrat / flux de données

- `Router::Server#initialize` gagne un keyword `default_engine: nil` stocké
  `@default_engine` ; `build_router` le calcule depuis
  `CITRI_AUTOUP_BACKENDS` (Q7.2).
- `GET /control/settings` → `{busy_strict, auto_switch, default_engine, catalog}`.
- `PUT /control/settings` body JSON `{busy_strict?, auto_switch?, default_engine?}`
  → valide (Q7.3) → `settings_persist.call(changes)` (Q7.6/Q7.3) → mute mémoire
  → 200 forme GET complète.
- Frontend : `loadSettings()` mappe la réponse vers
  `state.settings = { busy_strict, auto_switch, default_engine, catalog }`
  (normalisation : `default_engine` string non vide sinon `null`, `catalog`
  tableau de strings sinon `[]`).
  `setSetting('default_engine', value)` envoie `{"default_engine": value}`
  (`value` = nom ou `null`), puis relit via `loadSettings()`.
- `controls.svelte.js` n'a pas besoin de nouvelle API : `loadSettings` et
  `setSetting` sont déjà forwardés ; `settings` est déjà exposé. Aucun
  changement attendu de ce fichier.
- Auth session, CSRF JSON-only, `MAX_SETTINGS_BODY` (1024), 413/415/400
  « body must be a JSON object » : inchangés.

## Fichiers et surfaces touchés

| Fichier | Changement |
|---|---|
| `lib/citri/router.rb` | `initialize(default_engine:)`, GET/PUT `settings_route` (champs, validation, ordre persistance→mutation, payload changes) |
| `lib/citri/dashboard/server.rb` | `build_router` : lecture `default_engine` (première entrée non vide), passage à `Server.new`, lambda `persist` écrit les clés présentes dont `CITRI_AUTOUP_BACKENDS` |
| `frontend/src/lib/controls.js` | helper `requestJson`, `loadSettings` (mapping `default_engine`/`catalog`), `setSetting` (codes d'erreur) |
| `frontend/src/lib/ControlsView.svelte` | select « Default engine » dans Settings, option None, option fantôme, aide + ligne de bas mise à jour, handler `onDefaultEngineChange` |
| `test/router_test.rb` | tests settings étendus (voir ci-dessous) |
| `frontend/test/controls.test.js` | deepEqual settings + nouveaux tests default_engine/catalog/erreurs |
| `frontend/test/page-controls.test.js` | assertion options statiques ajustée + assertions select/hint/Settings |
| `test/server_test.rb` | test d'intégration `build_router` (lecture multi-entrées + écriture conf) |

Non touchés : `lib/citri/dashboard/config.rb`, `lib/citri/router/supervisor.rb`,
`lib/citri/router/catalog.rb`, daemon / `/control/action`, `frontend/src/lib/controls.svelte.js`,
`frontend/src/lib/derive.js`.

## Cas limites et modes d'échec

- Conf root-owned / non inscriptible : `Config.set_key` lève `Config::Error` →
  500 `conf_write_failed`, mémoire inchangée (toggles inclus).
- Conf multi-entrées `qwen4,muse` : GET → `qwen4` ; sauver `muse` écrit
  `CITRI_AUTOUP_BACKENDS='muse'` (la liste est écrasée, signalé par l'aide) ;
  PUT d'un toggle seul ne touche pas la clé AUTOUP.
- Valeur stockée hors catalogue : GET la renvoie brute ; UI option désactivée
  `(not installed)` ; PUT d'un nom inconnu refusé.
- Catalogue vide (aucun `config_*.ru`) : seules « None » et l'option fantôme
  éventuelle sont affichées ; tout nom est refusé en PUT.
- `--set CITRI_AUTOUP_BACKENDS=...` : gagne au boot pour l'invocation (précédence
  CLI > conf via `conf_with_overrides`) ; un PUT écrit la conf (`conf_path`) et
  met à jour la mémoire.
- Choix du défaut égal à l'engine actuellement monté (ou différent) : aucun
  comportement spécial, persistance seule.
- Body mixte valide+invalide : refusé en entier.
- `default_engine` tableau/objet/nombre/booléen : 400.
- Chaîne avec quotes/virgule/newline : 400 même si le catalogue était
  permissif.

## Non-goals (Ponytail scope notes)

- Pas de nouvel endpoint, pas de nouvelle clé de conf, pas de hot-apply, pas de
  case « appliquer maintenant », pas de dialog de confirmation.
- Pas de liste ordonnée / multi-cochable / migration des confs multi-entrées.
- Pas d'indicateur « défaut ≠ moteur monté », pas de bandeau de désaccord.
- Pas de relecture live de la conf (SIGHUP/watcher), pas de rescannage du
  catalogue à chaud.
- Pas d'élargissement de l'allowlist `/control/action` ; `mock` reste
  démarrable au boot mais non pilotable via Engine unit (dit dans l'aide).
- Pas d'entrée d'audit pour un setting (comme les toggles).
- Pas de rejet des clés inconnues du body, pas de sanitizer générique.
- Pas de verrouillage des Settings pendant `busy`.
- Pas de changement de `action()`, `update()`, ni du vocabulaire d'état
  superviseur/daemon (phase 8).

## Points de test

### `test/router_test.rb`

- Mettre à jour `test_control_settings_get_returns_flags` (:406) : hash exact
  avec `default_engine` + `catalog` (`['muse', 'qwen4']` pour `CATALOG`).
- Mettre à jour le GET de contrôle dans
  `test_control_settings_put_changes_flags_hot_and_persists` (:420).
- Nouveaux :
  - GET avec `default_engine:` passé à `build_server` → renvoie le nom ; avec
    `nil` → `null`.
  - PUT `{default_engine: 'qwen4'}` → 200, payload persisté
    `[{default_engine: 'qwen4'}]`, GET suivant → `'qwen4'`.
  - PUT `{default_engine: null}` et `{default_engine: ''}` → 200, GET `null`,
    payload persisté `''`.
  - PUT `{default_engine: 'ghost'}` → 400 `invalid_settings`, `persisted` vide,
    GET inchangé.
  - PUT `{default_engine: 'qwen4,muse'}` / `"q'wen4"` / `"qwen4\n"` → 400.
  - PUT mixte `{busy_strict: true, default_engine: 'ghost'}` → 400, aucun
    persist, `busy_strict` runtime inchangé (GET).
  - PUT `{default_engine: 123}` / `true` → 400.
  - PUT `{busy_strict: true}` → payload persisté sans `:default_engine`.
  - 500 sur persistance : `busy_strict` runtime reste `false` et
    `default_engine` inchangé.
- Les assertions existantes `persisted == [{busy_strict: true, auto_switch:
  true}]` (:421) restent valides (body contient les deux flags seulement).

### `test/server_test.rb` (intégration `build_router`)

- Conf avec `CITRI_AUTOUP_BACKENDS='qwen4,muse'` → GET
  `/control/settings` renvoie `default_engine: 'qwen4'`.
- PUT `default_engine: 'muse'` → `Config.load(conf)['CITRI_AUTOUP_BACKENDS'] ==
  'muse'`, autres clés de conf intactes (busy/auto non réécrites si absentes du
  body).
- PUT `default_engine: null` → clé conf `''`.

### `frontend/test/controls.test.js`

- Mettre à jour les `deepEqual(core.state.settings, ...)` (:275, :295, :328,
  :356) vers `{busy_strict, auto_switch, default_engine, catalog}`.
- Nouveaux :
  - `loadSettings` mappe `default_engine` (string/absent → null) et `catalog`
    (absent → `[]`).
  - `setSetting('default_engine', null)` envoie
    `{"default_engine": null}` puis relit.
  - Échec PUT avec `{error:'invalid settings', code:'invalid_settings'}` →
    `settingsError` contient `invalid_settings`, settings précédents conservés.

### `frontend/test/page-controls.test.js`

- Ajuster le test « exactly two options qwen4 and muse » (:27) : l'assertion
  liste statique ne doit plus inclure l'option `None` du select Settings —
  scoper à `#controls-backend-select` ou vérifier les options Engine unit
  séparément.
- Ajouter : `id="settings-default-engine"`, option `value=""` libellé `None`,
  `{#each catalog}`/options dynamiques, aide contenant « next boots »,
  « multi-entry », « mock », `settingsEnabled` non gaté par `busy`
  (`!daemonDown` seulement), pas de bouton « apply now ».

## Déféré au plan (choix d'implémentation, aucune décision produit)

- Noms/emplacement des helpers Ruby privés (`normalize_default_engine`,
  `catalog_names`, etc.) et factorisation exacte de la validation.
- Forme exacte du hash `changes` (construction, ordre des clés) et
  `respond_to?`/signature du lambda `persist` dans `server.rb`.
- Implémentation exacte du helper `requestJson` (parsing d'erreur, propriété
  `code`, fallback).
- Mécanique Svelte exacte pour que le select revienne à la valeur serveur après
  échec (liaison contrôlée / restauration dans le handler) et pour l'option
  fantôme.
- Placement HTML/CSS du bloc « Default engine » dans la section Settings
  (réutiliser `drops-control` / `side-line` / `select` stylés existants, aucun
  nouveau token de palette).
- Méthode de test d'intégration `build_router` (appel direct vs via `serve`),
  noms des tests et ordre des vagues.
- Mise à jour éventuelle de la doc utilisateur (README) : non requise par la
  phase, à décider au plan.

## Hypothèses vérifiées

- `@catalog` existe déjà dans `Router::Server` et est construit par
  `Catalog.discover(Config.config_dir(conf))` dans `build_router`
  (`router.rb:45`, `server.rb:868`) ; clés = noms de backends, ordre trié.
- `CITRI_AUTOUP_BACKENDS` est déjà dans `Config::OPTIONAL` (`config.rb:31`) et
  `Config.set_key` accepte les clés optionnelles (`config.rb:111`).
- `serve` parse `CITRI_AUTOUP_BACKENDS` au boot (`server.rb:654`) et
  `Supervisor#autoup!` garde son warn-skip par nom inconnu.
- `/control/settings` n'est consommé que par `controls.js` ; les champs ajoutés
  sont additifs pour d'éventuels clients externes.
- `controls.svelte.js` expose déjà `settings`, `loadSettings`, `setSetting`.
- La section Settings a déjà `aria-busy={busy}` mais aucun disable lié à `busy`.
- L'UI de ControlsView est en anglais → libellés et aide en anglais.

## Questions ouvertes bloquantes

Aucune.
