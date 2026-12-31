# Phase 12 — Dashboard UI polish + Settings page + Hybrid loop guard : PLAN

Base: branche `dev`. Aucun worktree imposé par ce plan : les 4 vagues
touchent des fichiers **disjoints à l'intérieur de chaque vague** et
s'exécutent dans l'ordre (vague 2 après vague 1, etc.), ce qui autorise un
executor sériel mono-slot comme des enfants parallèles par vague.

Références : `12-CONTEXT.md` (décisions PO verrouillées 2026-12-31),
`.planning/ROADMAP.md` Phase 12 (R-51 → R-57), `mw00/project-maya`
`serve/loop_guard.py` (inspiration egress), `11-PLAN.md` (format).
Aucune modification de production par le planner ; aucun commit/push/PR/merge.

## Goal

Trois chantiers sur le dashboard citri-server :

- **A — UI cleanup** : les KPI redondants de la carte Live disparaissent
  (`Queued`, `tok/s (live)`, `Model`) ; le nom du model remonte dans le header
  de page en badge ; les gouttes de la carte WIP distinguent la requête en
  cours (couleur de phase) des requêtes en attente (grises).
- **B — Cold cache** : un compteur de cold cache apparaît dans `Cumulative
  tokens`, la table Requests affiche ❄ à la place de `0` cached avec une row
  visuellement « froide », et la carte WIP se couvre d'un givre CSS pendant le
  prefill d'une requête cold cache qui fond à la fin du prefill.
- **C+D — Settings + loop guard hybride** : la route `/monitor/settings`
  configure un loop guard au niveau du routeur (persisté dans `server.conf`,
  pas de localStorage) ; le guard détecte les boucles en **ingress**
  (similarité Jaccard des prompts, seuil 90 %, fenêtre glissante) et en
  **egress** (répétitions tokens/tool calls dans la sortie), tague la requête
  `loop_guarded` et la projette dans le snapshot `/metrics` pour les badges
  Requests + carte WIP.

## Success criteria (acceptation)

1. `LiveView.svelte` n'a plus de carte `Model`, plus de carte `tok/s (live)`,
   plus de carte `Queued` ; `liveTokS` et le prop `queued` restent utilisés
   (gouttes WIP), et `test/queued-hf17.test.js` est réécrit pour asserter
   l'absence de la carte (les gouttes restent couvertes par
   `test/wip-queue-drops.test.js`).
2. `+page.svelte` affiche dans `.head-badges` un badge `Model: <engine.model>`
   (variante `secondary`, `—` quand le snapshot n'a pas de model) et un lien
   vers `/monitor/settings` (header ou footer, accessible clavier, `aria-label`).
3. Gouttes WIP : la première goutte garde `fill: var(--juice)` + `stroke`
   couleur de phase ; les suivantes utilisent `fill: var(--muted)` avec opacité
   réduite (règle CSS dédiée dans `app.css`).
4. Carte `Cumulative tokens` : une ligne comptant les requêtes cold cache
   (`cached_tokens === 0`) est présente et dérivée d'un helper testé de
   `derive.js` ; elle affiche `—` quand `totals` est absent.
5. Requests : quand `cached_tokens === 0`, la cellule cached rend `❄` (glyphe,
   pas le `0`) et la row porte une classe « cold » (teinte bleutée) ; le
   nombre de cold caches n'est pas inventé côté frontend (dérivé de
   `cached_tokens`).
6. Carte WIP : quand `live.busy && live.state === 'prefill'` et que la requête
   active est cold cache, la carte porte la classe de givre
   (`backdrop-filter: blur` + teinte bleutée, transition 300 ms) ; la classe
   disparaît dès que le prefill se termine (`state !== 'prefill'`) ou qu'une
   requête non froide démarre.
7. `Config::OPTIONAL` accepte `CITRI_LOOP_GUARD_ENABLED`,
   `CITRI_LOOP_GUARD_THRESHOLD`, `CITRI_LOOP_GUARD_SIMILARITY` ; `load` et
   `set_key` les traitent comme les autres clés optionnelles ; `config_test.rb`
   couvre parse + write + absence (défauts appliqués par le consommateur).
8. `GET /control/settings` renvoie les clés existantes **plus**
   `loop_guard_enabled` (bool, défaut `true`), `loop_guard_threshold` (int,
   défaut `15`), `loop_guard_similarity` (float, défaut `0.9`) ; `PUT` accepte
   ces trois clés, valide (`enabled` booléen, `threshold` entier 1..1000,
   `similarity` nombre `0 < x <= 1`), refuse en `400 invalid_settings` sinon,
   persiste via `settings_persist` (`500 conf_write_failed` à l'échec) et
   laisse les champs runtime inchangés en cas d'échec d'écriture.
9. Ingress guard : une fenêtre glissante de `threshold` empreintes de prompts
   est tenue dans le routeur ; une requête dont la similarité Jaccard avec
   ≥ `threshold - 1` entrées de la fenêtre est ≥ `similarity` est déclarée en
   boucle → le message
   `[loop-guard] Détection de requêtes similaires répétées. Pensez à varier votre approche.`
   est ajouté en fin de tableau `messages` (rôle `system`) avant le forward, et
   la requête est taguée `loop_guarded`. Guard désactivé (`enabled: false`) :
   aucun message, aucun tag, fenêtre non alimentée.
10. Egress guard : la sortie relayée est scannée ; au-delà des constantes
    documentées (`TOOL_WINDOW`, `TOOL_REPS`, `TEXT_WINDOW`, `TEXT_REPS`), le
    flux est fermé proprement (chunk de clôture `finish_reason` + `[DONE]` pour
    le streaming, réponse close pour le non-streaming), sans jamais lever dans
    le relais.
11. Snapshot `/metrics` : le routeur projette `loop_guarded: true` (clé absente
    sinon) sur la row de la requête concernée et sur `live` quand la requête
    active est taguée ; aucun nouvel endpoint, aucun changement du contrat
    recorder.
12. Frontend : badge `loop guarded` (variante `warning`) dans la colonne
    finish de RequestsView et dans la carte WIP ; `mapRequestRow` expose
    `loopGuarded` ; `derive.test.js` couvre le mapping `true|false|absent`.
13. Gates : suite Ruby complète verte (Docker `ruby:3.3`), `npm test` vert,
    `npm run build` OK + bundle recopié dans `lib/citri/dashboard/build/`
    (gitignored), CHANGELOG `Unreleased` mis à jour, aucun token/URL/chemin
    dans l'audit ni dans les logs du guard.

## Évidence vérifiée (ne pas re-rechercher)

- `frontend/src/lib/LiveView.svelte` (244 l.) : carte `Model` l. 78-81, carte
  `tok/s (live)` l. 82-85, carte `Queued` conditionnelle l. 117-124
  (`{#if queuedValue !== null}`) ; `liveTokS` utilisé aussi dans `.wip-body`
  l. 165 et 169 ; `queuedExtra` dérivé l. 25-29 ; gouttes l. 143-150 ;
  carte WIP l. 136s (`<section class="grid pair">`, `.wip-body`) ; carte
  `Cumulative tokens` l. 196-206 (`cum-grid`, `tv.cached`, `tv.cacheUsage`).
- `frontend/src/routes/+page.svelte` (128 l.) : `.head-badges` l. 85-89
  (transport + engine), `engineState = engineStatus(live.snapshot)` l. 56,
  footer l. 122-126 ; le snapshot porte `engine.model` via
  `live.snapshot.engine`.
- `frontend/src/lib/RequestsView.svelte` (88 l.) : row `<tr class={r.errorClass
  !== EM_DASH ? 'row-error' : ''}>` l. 63 ; cellule cached l. 69 ; badge finish
  l. 66 ; `mapRequestRow` importé l. 3.
- `frontend/src/lib/derive.js` (504 l.) : `mapRequestRow` l. 428-451
  (`cached: fmtCount(request.cached_tokens)`), `totalsView` l. 363-376
  (`cached`, `cacheUsage`), helpers `finished*`/`finishCounts` l. 389.
- `frontend/src/lib/prefs.js` (57 l.) : localStorage theme + drops uniquement
  (aucune persistance de settings serveur → décision 9 = serveur only).
- `frontend/src/app.css` (314 l.) : `.queue-drop` l. 188-190
  (`fill: var(--juice); stroke: ...`), `.row-error` l. 236, `.badge.secondary`
  l. 115, `.side-line` l. 219, `.settings-section h2` l. 282 ;
  `--muted`/`--juice` l. 6-19 (thèmes dark/light).
- Frontend tests = assertions regex sur le **source** des `.svelte`
  (`engine-lost-view.test.js`, `queued-hf17.test.js`,
  `wip-queue-drops.test.js` importent `node:fs` + `svelte/compiler`), plus
  tests de modules purs pour `derive.js`/`controls.js`.
- `lib/citri/dashboard/config.rb` (137 l.) : `KEYS` (7 requis), `OPTIONAL`
  (l. 24-26, `CITRI_AUTOUP_BACKENDS … CITRI_VRAM_WAIT`), `load` valide
  `(KEYS + OPTIONAL).include?`, `truthy?`, `set_key` (tmp+rename atomique,
  `Error` propre, insertion après la dernière ligne clé).
- `lib/citri/dashboard/server.rb` : `build_router` l. 1027-1061 — `persist`
  lambda l. 1039-1049 (`Config.set_key` pour `busy_strict`, `auto_switch`,
  `default_engine`), `Router::Server.new(... busy_strict:, auto_switch:,
  default_engine:, settings_persist:)` l. 1052-1060 ; `AUDIT_KEYS` l. 52.
- `lib/citri/router.rb` (715 l.) : `call` l. 68-88 (routes ; `/control/settings`
  → `server_route`), `settings_route` l. 157-231 (GET → `settings_payload`,
  PUT avec CSRF `JSON_CONTENT_TYPE`, `MAX_SETTINGS_BODY`, validation par clé,
  `invalid_settings` 400, `settings_persist` → `conf_write_failed` 500,
  `@busy_strict/@auto_switch/@default_engine`), `settings_payload` l. 232-236,
  `completions(env)` l. 379-422 (lecture body, `routed_forward`),
  `routed_forward` l. 424-435, `forward_to` l. 613-619,
  `metrics_overlay` l. 512-527 + `apply_overlay` l. 552-556 (projection
  additive du snapshot relayé ; `StreamOverlaySink` l. 664-715 pour SSE).
- `lib/citri/router/` contient `catalog.rb`, `forwarder.rb`, `ports.rb`,
  `session.rb`, `supervisor.rb` → un module `loop_guard.rb` y est idiomatique.
- `lib/citri/dashboard/recorder.rb` : entry de requête construite l. 331-341
  (`id, time, duration_s, finish, prompt_tokens, cached_tokens, …`) — le
  recorder vit dans le process engine : **ne pas le modifier** (Ponytail).
- Route login existante : `frontend/src/routes/login/+page.svelte`
  (`ssr = true`, `prerender = true` via `+layout.js`), servie sous `/monitor`.
- `CHANGELOG.md` : section `## Unreleased` existante.

## Décisions d'implémentation (contrats exacts, rien à re-décider)

### Settings API (`/control/settings`)

GET (200) — payload étendu, plat comme l'existant :

```json
{ "busy_strict": false, "auto_switch": false, "default_engine": null,
  "catalog": ["muse", "ora"],
  "loop_guard_enabled": true, "loop_guard_threshold": 15, "loop_guard_similarity": 0.9 }
```

PUT — clés acceptées : les 4 existantes + `loop_guard_enabled` (booléen),
`loop_guard_threshold` (entier 1..1000), `loop_guard_similarity` (Numeric,
`0 < x <= 1`). Absent = inchangé ; valeur invalide = `400
{ error: 'invalid settings', code: 'invalid_settings' }` ; échec d'écriture =
`500 { error: 'conf write failed', code: 'conf_write_failed' }` (mêmes règles
de précédence que les clés existantes : valider tout, persister, puis muter).

| Clé JSON | Clé conf | Type | Défaut (clé absente/vide) |
|---|---|---|---|
| `loop_guard_enabled` | `CITRI_LOOP_GUARD_ENABLED` | `'true'`/`'false'` | `true` |
| `loop_guard_threshold` | `CITRI_LOOP_GUARD_THRESHOLD` | entier | `15` |
| `loop_guard_similarity` | `CITRI_LOOP_GUARD_SIMILARITY` | float `0..1` | `0.9` |

Lecture conf : `enabled` = `conf.fetch('CITRI_LOOP_GUARD_ENABLED','true')` →
`Config.truthy?` sauf valeur vide (défaut `true`) ; `threshold` =
`conf[...].to_i` borné 1..1000 avec repli 15 ; `similarity` =
`Float(conf[...]) rescue nil` borné `(0,1]` avec repli 0.9.

### Ingress guard (routeur, avant le forward)

- Empreinte : `messages` du body → concaténation des `content` texte
  (strings ; `content` tableau → concat des `text`), tokenisée en mots
  (`/\w+/`, minuscules) → `Set` de tokens. Prompt sans texte → pas de guard.
- Fenêtre : anneau borné à `threshold` empreintes des requêtes précédentes.
- Détection : `similars = fenetre.count { |s| jaccard(s, nouvelle) >= similarity }`
  → boucle si `similars + 1 >= threshold`.
- Action : `messages << { 'role' => 'system', 'content' => LOOP_MESSAGE }`
  (body re-sérialisé, `content-length` recalculé par le forwarder), puis
  `loop_guarded` appliqué à la requête. `LOOP_MESSAGE =
  '[loop-guard] Détection de requêtes similaires répétées. Pensez à varier votre approche.'`
  (constante, pas de re-tapage dans les tests).
- Fenêtre alimentée même quand la requête n'est pas gardée ; vidée quand
  `enabled` est false.

### Egress guard (routeur, sur la sortie relayée)

Constantes dans `Citri::Router::LoopGuard` (pas de nouvelle clé conf) :

| Constante | Valeur | Sens |
|---|---|---|
| `TOOL_WINDOW` | `10` | nombre de tool calls observés retenus |
| `TOOL_REPS` | `3` | tool calls identiques (nom + arguments normalisés) consécutifs → boucle |
| `TEXT_WINDOW` | `24` | taille de la fenêtre de tokens de texte retenue |
| `TEXT_REPS` | `4` | répétitions d'une même séquence de `TEXT_WINDOW` tokens → boucle |

Arbitrage PM (maya ne fixe pas ces valeurs dans le CONTEXT) : ces quatre
constantes sont des valeurs de départ, ajustables sans changement d'API.
Action : cesser de relayer le flux, émettre un chunk de clôture
(`finish_reason: 'stop'`) et `data: [DONE]` en streaming ; en non-streaming,
retourner la réponse tronquée à l'état courant. Ne jamais lever dans le relais
(`rescue StandardError` → passage transparent du chunk).

### Propagation `loop_guarded` (snapshot `/metrics`)

Le recorder (process engine) ne connaît pas le guard → le routeur projette :

- `@loop_guarded_ids` : anneau borné (50) des `id` de requêtes gardées ;
  `@loop_guard_pending` : compteur de détections en attente d'appariement.
- Dans `apply_overlay` : si `live['id']` est non nil et pas déjà apparié et
  qu'une détection est pendante → l'id est ajouté à `@loop_guarded_ids` et le
  pendent décrémenté. `shortcut:` commenté : l'appariement se fait sur le
  premier `live.id` observé après la détection (le routeur ne relit pas le flux
  upstream pour extraire le `chatcmpl-…`) ; upgrade = extraction de l'id depuis
  le premier chunk SSE.
- Projection : `snap['live']['loop_guarded'] = true` quand l'id live est dans
  l'anneau ; pour chaque row de `snap['requests']`, `loop_guarded: true`
  ajouté **seulement** si l'id est dans l'anneau (clé absente sinon).

### Frontend

- `derive.js` : `coldCacheView(totals)` → `{ cold, total, coldPct }` (compte
  des requêtes avec `cached_tokens === 0`… **non disponible** dans `totals` :
  le compteur est dérivé de `snapshot.requests`, voir ci-dessous) ;
  `isColdRow(request)` → `request.cached_tokens === 0` ;
  `mapRequestRow` gagne `cold: boolean` et `loopGuarded: boolean`.

  Décision (débloque l'ambiguïté du CONTEXT) : `totals` n'expose ni le nombre
  de requêtes froides ni leur part → le « compteur de cold cache » de la carte
  `Cumulative tokens` compte les rows de `snapshot.requests` dont
  `cached_tokens === 0` (helper `coldCount(requests)`), affiché
  `N cold of M shown`. Pas de nouveau champ engine.
- Classes CSS (créées **uniquement** par 12-03 dans `app.css`) :
  `.queue-drop.queued` (gris/opacité), `.wip-frost` (overlay givre + 300 ms),
  `.row-cold` (teinte froide de row), `.badge.cold` (optionnel).
- Badge loop guard : `<span class="badge warning">loop guarded</span>`,
  libellé via `LOOP_GUARD_LABEL = 'loop guarded'` exporté par `derive.js`
  (source unique, parité badge carte ↔ row comme HF12).

## Waves

Chaque vague est exécutable en parallèle interne (fichiers disjoints) ; les
vagues s'enchaînent dans l'ordre. Un task par fichier (ou groupe de fichiers
disjoints des autres tasks de sa vague).

### Wave 1 — Chantier A : UI cleanup

Fichiers : `LiveView.svelte` (12-01), `+page.svelte` (12-02) — disjoints.

#### Task 12-01 — LiveView : suppression des 3 cartes KPI + gouttes WIP

- **Files** : `frontend/src/lib/LiveView.svelte`, `frontend/src/app.css`
  (règle `.queue-drop.queued`), `frontend/test/queued-hf17.test.js`
  (réécrit), `frontend/test/ui-cleanup.test.js` (nouveau).
- **read_first** : `LiveView.svelte` l. 20-30 (`queuedValue`, `queuedExtra`),
  l. 78-124 (les 3 cartes), l. 136-175 (carte WIP + gouttes), `app.css`
  l. 187-190.
- **Actions** :
  1. Supprimer le bloc carte `Model` (l. 78-81) — `engine?.model` n'est plus
     rendu ici (il passe dans le header, task 12-02).
  2. Supprimer le bloc carte `tok/s (live)` (l. 82-85). **Garder** la dérivée
     `liveTokS` : elle est encore rendue dans `.wip-body` (deux emplacements).
  3. Supprimer le bloc `{#if queuedValue !== null} … {/if}` (carte `Queued`).
     **Garder** `queuedValue`, `queuedExtra` et le prop `queued` : les gouttes
     du header WIP en dépendent.
  4. Gouttes WIP : ajouter la classe `queued` sur toutes les gouttes sauf la
     première (`class={i === 0 ? 'queue-drop' : 'queue-drop queued'}`),
     `aria-label` inchangé.
  5. `app.css` : ajouter `.queue-drop.queued { fill: var(--muted); stroke:
     var(--muted); opacity: 0.55; }` (la goutte 0 garde `fill: var(--juice)`
     et le stroke courant).
  6. `test/queued-hf17.test.js` : inverser l'assertion de la carte (`refute`
     sur `{#if queuedValue !== null}` et sur le libellé `>Queued<`), garder
     l'assertion `+page.svelte` sur `queued={controls.data ? …}`.
  7. `test/ui-cleanup.test.js` : asserter l'absence des trois cartes
     (`/label">Model</`, `/tok\/s \(live\)/`, `/Queued/`), la présence de
     `liveTokS` dans `.wip-body`, la classe `queued` sur `i === 0 ? …` et la
     règle `.queue-drop.queued` dans `app.css`.
- **acceptance_criteria** : les 3 KPI ne sont plus rendus ; la carte WIP
  affiche toujours tok/s, les gouttes et le switch ; `npm test` vert ;
  `npm run build` OK.
- **verify** : `cd frontend && npm test` (ciblé :
  `node --test test/ui-cleanup.test.js test/queued-hf17.test.js
  test/wip-queue-drops.test.js`), puis `npm run build`.

#### Task 12-02 — Header : badge `Model` + lien Settings

- **Files** : `frontend/src/routes/+page.svelte`,
  `frontend/test/page-ui-cleanup.test.js` (nouveau).
- **read_first** : `+page.svelte` l. 50-90 (dérivées + header), `app.css`
  l. 106-120 (`.badge.*`), `frontend/src/routes/login/+page.svelte`
  (pattern de route enfant).
- **Actions** :
  1. Dériver `modelLabel` depuis `live.snapshot?.engine?.model` (repli
     `EM_DASH`).
  2. Ajouter dans `.head-badges` : `<span class="badge secondary">Model:
     {modelLabel}</span>` (troncature CSS/`title` si long, pas de JS).
  3. Ajouter un lien vers `/monitor/settings` (`<a class="ui-btn"
     href="/monitor/settings">Settings</a>`) à côté du bouton Theme ;
     `aria-label="Open settings"`.
  4. Test : asserter `Model: `, `badge secondary`, `href="/monitor/settings"`,
     `EM_DASH` de repli, et que `.head-badges` contient les 3 badges.
- **acceptance_criteria** : model visible dans le header (même valeur que
  l'ancienne carte) ; lien settings présent et focusable ; aucun `role=status`
  ajouté (règle PLAN §4 du dashboard).
- **verify** : `cd frontend && node --test test/page-ui-cleanup.test.js
  test/page-v1.test.js test/page-controls.test.js` puis `npm test`.

### Wave 2 — Chantier B : cold cache

Fichiers : `LiveView.svelte` + `app.css` (12-03), `RequestsView.svelte`
(12-04), `derive.js` (12-05) — disjoints. **Ordre interne non bloquant** : les
noms d'exports `coldCount`, `isColdRow`, `mapRequestRow().cold` sont fixés par
le contrat ci-dessus ; 12-03 et 12-04 peuvent être écrits contre ce contrat
avant que 12-05 ne les fournisse (tests ciblés de 12-03/12-04 exécutés après
12-05).

#### Task 12-03 — LiveView : compteur cold cache + givre de la carte WIP

- **Files** : `frontend/src/lib/LiveView.svelte`, `frontend/src/app.css`,
  `frontend/test/cold-cache.test.js` (nouveau).
- **read_first** : `LiveView.svelte` l. 196-206 (carte `Cumulative tokens`),
  l. 136-175 (carte WIP, `.wip-body`), `derive.js` l. 363-376 (`totalsView`),
  `app.css` l. 187-219 (rappels CSS card/tok/side-line).
- **Actions** :
  1. Importer `coldCount`, `isColdRow` de `#lib/derive.js` ; dériver
     `const cold = $derived(coldCount(snapshot ? snapshot.requests : null));`
     et `const activeCold = $derived(!!(live && live.busy && live.state ===
     'prefill' && isColdRow(live)));` (`live` porte `prompt_total`/
     `prompt_processed` ; si `live.cached_tokens` n'existe pas, dériver
     `activeCold` de `live.state === 'prefill' && live.prompt_processed === 0`
     — lire `derive.js`/`recorder.rb#build_live` avant de trancher, et
     documenter le champ retenu dans le test).
  2. Carte `Cumulative tokens` : ajouter
     `<p class="side-line num">Cold: {cold.cold} of {cold.total} kept</p>`
     (repli `—` quand `requests` est null/vide).
  3. Carte WIP : `<div class={activeCold ? 'card wip-frost' : 'card'}>`
     (ou classe sur `.wip-body` — choisir une seule surface, sur la carte).
  4. `app.css` : `.wip-frost { position: relative; }` +
     `.wip-frost::after { content: ''; position: absolute; inset: 0;
     backdrop-filter: blur(2px); background: rgba(120,180,255,0.12);
     opacity: 0; transition: opacity 300ms ease; pointer-events: none; }`
     + `.wip-frost::after { opacity: 1; }` (variante light ajustée avec les
     tokens `--muted`/`--border`).
  5. Test : présence de `coldCount(`, du label `Cold:`, de `wip-frost`,
     de la règle `.wip-frost::after` avec `backdrop-filter: blur` et
     `300ms`.
- **acceptance_criteria** : compteur visible et cohérent avec la table
  Requests ; le givre apparaît pendant un prefill froid et disparaît à la fin
  du prefill (classe pilotée par l'état `live`, aucune animation JS, aucun
  `setTimeout`).
- **verify** : `cd frontend && node --test test/cold-cache.test.js
  test/engine-lost-view.test.js` puis `npm test`.

#### Task 12-04 — RequestsView : ❄ si cached = 0 + row froide

- **Files** : `frontend/src/lib/RequestsView.svelte`,
  `frontend/test/requests-cold.test.js` (nouveau).
- **read_first** : `RequestsView.svelte` l. 60-84 (rows, colonne cached),
  `derive.js` l. 428-451 (`mapRequestRow`).
- **Actions** :
  1. `<tr class={[r.errorClass !== EM_DASH ? 'row-error' : '', r.cold ?
     'row-cold' : ''].filter(Boolean).join(' ')}>` (préserver `row-error`).
  2. Cellule cached : `{r.cold ? '❄' : r.cached}` avec
     `aria-label={r.cold ? 'no cached prompt tokens' : undefined}` +
     `title="cold cache"` (glyphe accessible, pas d'emoji décoratif ailleurs).
  3. Aucun changement de `derive.js` (contrat `r.cold` fourni par 12-05).
  4. Test : présence de `r.cold ? '❄' : r.cached`, de `row-cold`, du
     `aria-label` cold, et absence de `0` codé en dur pour cached.
- **acceptance_criteria** : une row `cached=0` affiche ❄ et la classe de row
  froide ; une row avec cache garde le nombre ; tri/filtre/recherche inchangés.
- **verify** : `cd frontend && node --test test/requests-cold.test.js
  test/derive.test.js` puis `npm test`.

#### Task 12-05 — derive.js : helpers cold cache (+ `loopGuarded` prêt)

- **Files** : `frontend/src/lib/derive.js`, `frontend/test/derive.test.js`,
  `frontend/test/derive-cold.test.js` (nouveau).
- **read_first** : `derive.js` l. 356-376 (`pct`, `totalsView`),
  l. 425-451 (`mapRequestRow`).
- **Actions** :
  1. `export function isColdRow(request) { return !!request && isNum(request.cached_tokens) && request.cached_tokens === 0; }`.
  2. `export function coldCount(requests) { … }` → `{ cold, total }`
     (0/0 quand `requests` n'est pas un tableau).
  3. `mapRequestRow` : ajouter `cold: isColdRow(request)` (conserver toutes
     les clés existantes) ; ajouter `loopGuarded: request.loop_guarded === true`
     (utilisé en vague 4, aucune UI ici).
  4. Tests : `cached_tokens` 0/positif/absent, `coldCount` sur tableau vide,
     sur 3 rows mixtes, sur `null` ; `mapRequestRow` expose `cold` et
     `loopGuarded` sans casser les tests existants.
- **acceptance_criteria** : `npm test` vert (aucune régression des tests
  `derive*.test.js`/`badge-parity.test.js`).
- **verify** : `cd frontend && npm test`.

### Wave 3 — Chantier C : page Settings (persistance serveur)

Fichiers : `config.rb` (12-06), `server.rb` (12-07), frontend settings
(12-08) — disjoints. Aucun changement runtime du guard dans cette vague.

#### Task 12-06 — config.rb : trois clés optionnelles loop guard

- **Files** : `lib/citri/dashboard/config.rb`, `test/config_test.rb`.
- **read_first** : `config.rb` l. 22-27 (`OPTIONAL`), l. 68-92 (`load`),
  l. 108-136 (`set_key`), `test/config_test.rb`.
- **Actions** :
  1. Ajouter `CITRI_LOOP_GUARD_ENABLED`, `CITRI_LOOP_GUARD_THRESHOLD`,
     `CITRI_LOOP_GUARD_SIMILARITY` **en fin** de `OPTIONAL` (l'ordre du fichier
     généré ne doit pas bouger pour les clés existantes).
  2. Mettre à jour le commentaire d'en-tête (liste des clés optionnelles).
  3. Tests : `load` accepte les 3 clés (valeurs conservées), clé inconnue
     toujours refusée, `set_key` écrit/remplace les 3 clés, conf sans ces clés
     se charge toujours (défauts côté consommateur).
- **acceptance_criteria** : `config_test.rb` vert ; aucune clé requise ajoutée ;
  `NoEnvTest` inchangé (pas d'ENV).
- **verify** : Docker `ruby:3.3` → `ruby -Ilib -Itest test/config_test.rb`
  puis `rake test`.

#### Task 12-07 — server.rb : le writer de settings persiste les clés loop guard

- **Files** : `lib/citri/dashboard/server.rb`, `test/server_test.rb`.
- **read_first** : `server.rb` l. 1027-1061 (`build_router`, `persist`
  lambda), tests `build_router` existants dans `test/server_test.rb`.
- **Actions** :
  1. Dans le lambda `persist`, ajouter :
     ```ruby
     Config.set_key(conf_path, 'CITRI_LOOP_GUARD_ENABLED',
                    changes[:loop_guard_enabled] ? 'true' : 'false') if changes.key?(:loop_guard_enabled)
     Config.set_key(conf_path, 'CITRI_LOOP_GUARD_THRESHOLD', changes[:loop_guard_threshold].to_s) if changes.key?(:loop_guard_threshold)
     Config.set_key(conf_path, 'CITRI_LOOP_GUARD_SIMILARITY', changes[:loop_guard_similarity].to_s) if changes.key?(:loop_guard_similarity)
     ```
     (lambda inerte tant que le routeur n'émet pas ces clés → changement non
     cassant, prérequis de 12-10).
  2. Tests : invoquer le writer (via `build_router` + `settings_persist` ou un
     test unitaire du lambda) et vérifier les 3 lignes écrites dans un conf
     temporaire ; échec d'écriture (conf en lecture seule) → `Config::Error`
     remontée, aucun état partiel attendu (comportement batching inchangé).
- **acceptance_criteria** : `server_test.rb` vert ; les 3 écritures sont
  couvertes ; aucune autre clé du conf réordonnée.
- **verify** : `ruby -Ilib -Itest test/server_test.rb` (Docker `ruby:3.3`)
  puis `rake test`.

#### Task 12-08 — Page `/monitor/settings`

- **Files** : `frontend/src/routes/settings/+page.svelte` (nouveau),
  `frontend/src/lib/settings.js` (nouveau client), `frontend/test/settings.test.js`
  (nouveau).
- **read_first** : `frontend/src/routes/login/+page.svelte` (pattern de route
  statique), `frontend/src/lib/controls.js` l. 7-30 + `setSetting`/`loadSettings`
  (pattern fetch `/control/settings`, `JSON_CONTENT_TYPE`), `+layout.js`
  (`prerender = true`), `app.css` `.settings-section`.
- **Actions** :
  1. `settings.js` : module pur testable (`createSettings({ settingsUrl =
     '/control/settings', fetchImpl = fetch } = {})`) exposant
     `load()` (GET → `{ loop_guard_enabled, loop_guard_threshold,
     loop_guard_similarity }` + `busy_strict`/`auto_switch` en lecture) et
     `save({ loop_guard_enabled, loop_guard_threshold, loop_guard_similarity })`
     (PUT `content-type: application/json`, `credentials: 'same-origin'`),
     erreurs → message lisible (`invalid_settings`, `conf_write_failed`,
     `unauthorized`), jamais de `localStorage`.
  2. `+page.svelte` : `<svelte:head><title>Citri — Settings</title></svelte:head>`,
     lien retour `/monitor`, section Loop guard : switch activé/désactivé,
     champ numérique seuil (1..1000, défaut 15), champ similarité (0.9, pas
     0.01), bouton Save, message de retour (succès/erreur), états `disabled`
     pendant l'envoi, `aria-label` sur chaque champ, valeurs chargées via
     `onMount(() => load())`.
  3. Tests (`settings.test.js`) : `load`/`save` sur `fetchImpl` factice
     (succès, 400 `invalid_settings`, 500 `conf_write_failed`, réseau KO) ;
     lecture du source de la page : présence des 3 champs, `min`/`max`/`step`,
     `href="/monitor"`, absence de `localStorage`.
- **acceptance_criteria** : la page charge les 3 valeurs depuis le serveur,
  enregistre et relit ; aucune persistance navigateur ; page accessible
  (labels, focus, contrastes light/dark).
- **verify** : `cd frontend && node --test test/settings.test.js` puis
  `npm test` ; `npm run build` et vérifier l'émission de
  `build/settings/index.html`.

### Wave 4 — Chantier D : loop guard hybride + badges

Fichiers : `lib/citri/router/loop_guard.rb` (12-09), `lib/citri/router.rb`
+ `lib/citri/dashboard/server.rb` (12-10), frontend badges (12-11) — disjoints
entre tasks.

#### Task 12-09 — Module `Citri::Router::LoopGuard` (détecteurs purs)

- **Files** : `lib/citri/router/loop_guard.rb` (nouveau),
  `test/router_loop_guard_test.rb` (nouveau).
- **read_first** : `lib/citri/router/session.rb` (style de module du dossier),
  `lib/citri/router.rb` l. 10-40 (namespace `Citri::Router`), `12-CONTEXT.md`
  décisions 10-12.
- **Actions** :
  1. Constantes `LOOP_MESSAGE`, `TOOL_WINDOW = 10`, `TOOL_REPS = 3`,
     `TEXT_WINDOW = 24`, `TEXT_REPS = 4`.
  2. `Ingress` : `initialize(threshold:, similarity:)`, `#fingerprint(body)
     -> Set|nil` (extraction `messages[].content` texte), `#check(body) ->
     true|false` (jaccard sur la fenêtre, alimente la fenêtre bornée à
     `threshold`), `#annotate(body) -> String` (ajoute la message système
     `LOOP_MESSAGE` en fin de `messages`, JSON re-sérialisé ; body non JSON →
     inchangé), `#reset`.
  3. `Egress` : `#feed(text_chunk) -> :continue | :stop` (accumule tokens de
     texte : répétition de `TEXT_WINDOW` tokens `TEXT_REPS` fois ; tool calls :
     `TOOL_REPS` identiques dans `TOOL_WINDOW`), `#reset`. Détecteurs purs,
     aucune I/O, jamais d'exception.
  4. Tests : jaccard (0/0.5/1), seuil 0.9 → pas de détection à 4 requêtes
     similaires avec `threshold: 5`, détection à la 5ᵉ ; fenêtre bornée
     (mémoire constante) ; `annotate` ajoute bien un message `system` en
     dernier et laisse les autres messages intacts ; egress : 3 tool calls
     identiques → `:stop`, 3 tool calls différents → `:continue` ; texte répété
     `TEXT_REPS` fois → `:stop`.
- **acceptance_criteria** : tests verts, module sans dépendance hors stdlib,
  déterminisme (aucune horloge, aucun aléatoire).
- **verify** : `ruby -Ilib -Itest test/router_loop_guard_test.rb` (Docker
  `ruby:3.3`) puis `rake test`.

#### Task 12-10 — Câblage routeur : settings, ingress/egress, projection `/metrics`

- **Files** : `lib/citri/router.rb`, `lib/citri/dashboard/server.rb`,
  `test/router_test.rb`, `test/server_test.rb`.
- **read_first** : `router.rb` l. 40-67 (`initialize`), l. 157-236
  (`settings_route`/`settings_payload`), l. 379-435 (`completions`,
  `routed_forward`), l. 512-560 (`metrics_overlay`/`apply_overlay`),
  l. 664-715 (`StreamOverlaySink`), `server.rb` `build_router` l. 1027-1061.
- **Actions** :
  1. `initialize` : kwargs `loop_guard_enabled: true, loop_guard_threshold: 15,
     loop_guard_similarity: 0.9` (défauts = conf par défaut) ; construire
     `@loop_guard_ingress` / `@loop_guard_egress` (`LoopGuard::Ingress`,
     `LoopGuard::Egress`) seulement si `enabled`.
  2. `settings_payload` : ajouter les 3 clés (contrat ci-dessus) ;
     `settings_route` PUT : valider les 3 clés (bornes/typage), alimenter
     `changes`, appliquer après persistance. `@loop_guard_*` mis à jour à chaud
     (le guard s'active/se désactive sans restart).
  3. `completions` : après `read_body` et avant `routed_forward`, si le guard
     est actif → `guarded = @loop_guard_ingress.check(body)` ; si `guarded`,
     `body = @loop_guard_ingress.annotate(body)`, marquer la requête
     (`@loop_guard_pending += 1`).
  4. Egress : envelopper la réponse de `forward_to` quand le guard est actif
     (`LoopGuard::Egress` par réponse) : streaming → sink qui `feed` chaque
     chunk et, sur `:stop`, émet le chunk de clôture + `data: [DONE]` et cesse
     de lire ; non-streaming → `feed` le corps complet, si `:stop` renvoyer le
     corps tel quel (pas de troncature hasardeuse) et logger un `warn` — lire
     d'abord le format réellement relayé (SSE vs JSON) et documenter le choix
     dans le test. Toujours `rescue StandardError` → relais inchangé.
  5. `apply_overlay` : appariement `@loop_guard_pending` → `live['id']` →
     `@loop_guarded_ids` (anneau 50), puis projection `loop_guarded: true`
     (clé absente sinon) sur `live` et sur les rows de `snap['requests']`.
  6. `server.rb` `build_router` : lire les 3 clés conf (défauts `true`, `15`,
     `0.9`) et les passer à `Router::Server.new`.
  7. Tests : `router_test.rb` — GET settings expose les 3 clés et les défauts ;
     PUT valide/refuse (booléen non bool, seuil 0/texte, similarité 0/1.5) ;
     PUT persiste via un writer factice ; guard off → aucun message injecté ;
     guard on → 5 prompts identiques ⇒ le 5ᵉ body contient `LOOP_MESSAGE` dans
     `messages[-1]` (`role: 'system'`) ; snapshot `/metrics` : row de la
     requête gardée avec `loop_guarded: true`, autres rows sans la clé ;
     egress sur flux synthétique → clôture propre, pas d'exception.
- **acceptance_criteria** : `router_test.rb` + `server_test.rb` verts ;
  contrat `/control/settings` rétro-compatible (clés existantes inchangées) ;
  aucun nouvel endpoint ; audit inchangé.
- **verify** : `ruby -Ilib -Itest test/router_test.rb test/server_test.rb`
  (Docker `ruby:3.3`) puis `rake test`.

#### Task 12-11 — Badges `loop guarded` (Requests + carte WIP)

- **Files** : `frontend/src/lib/derive.js`, `frontend/src/lib/LiveView.svelte`,
  `frontend/src/lib/RequestsView.svelte`, `frontend/test/loop-guard-badges.test.js`
  (nouveau).
- **read_first** : `derive.js` l. 425-451 (`mapRequestRow`, où `loopGuarded`
  est déjà mappé par 12-05), `RequestsView.svelte` l. 63-80,
  `LiveView.svelte` l. 136-175 (carte WIP), `app.css` l. 106-116.
- **Actions** :
  1. `derive.js` : `export const LOOP_GUARD_LABEL = 'loop guarded';` (source
     unique du libellé).
  2. `RequestsView` : quand `r.loopGuarded`, afficher
     `<span class="badge warning">{LOOP_GUARD_LABEL}</span>` à côté du badge
     finish (même cellule, pas de nouvelle colonne) + `sr-only` descriptif.
  3. `LiveView` : dans l'en-tête de la carte WIP (`wip-head`), badge
     `loop guarded` quand `snapshot.live?.loop_guarded === true`.
  4. Test : `mapRequestRow({ loop_guarded: true })` → `loopGuarded === true`,
     absent → `false` ; sources : présence de `LOOP_GUARD_LABEL`, du badge
     `warning` dans les deux vues, absence de nouvelle colonne dans `<thead>`.
- **acceptance_criteria** : badge visible dans Requests et dans la carte WIP
  quand le snapshot porte le tag ; aucun badge quand la clé est absente ;
  `npm test` vert ; `npm run build` OK.
- **verify** : `cd frontend && node --test test/loop-guard-badges.test.js
  test/badge-parity.test.js test/derive.test.js` puis `npm test`.

### Wave 5 (sérielle) — Gates

#### Task 12-12 — CHANGELOG + verification loop

- **Files** : `CHANGELOG.md` (+ artefacts `.planning/phases/12-…/`).
- **Actions** :
  1. `CHANGELOG.md` sous `## Unreleased` : `### Changed` (KPI Live réduits,
     model dans le header, gouttes WIP, ❄ cold cache, givre WIP), `### Added`
     (page `/monitor/settings`, loop guard ingress/egress, badge
     `loop guarded`, 3 clés `CITRI_LOOP_GUARD_*`). Pas de bump de version.
  2. Rebuild frontend : `cd frontend && npm run build && rm -rf
     ../lib/citri/dashboard/build && mkdir -p ../lib/citri/dashboard/build &&
     cp -R build/. ../lib/citri/dashboard/build/` (gitignored, requis par
     `dashboard_build_test`).
  3. Ruby full gate (Docker `ruby:3.3`) :
     `docker run --rm -v "$PWD":/src -w /src ruby:3.3 bash -lc "gem install
     'minitest:5.25.5' rake rack rackup webrick --no-document -q && rake test"`.
  4. Frontend : `npm test` complet vert.
  5. `git diff` : aucun fichier hors périmètre (pas de recorder.rb, pas de
     nouvel endpoint, pas de template systemd/openrc) ; audit code-only ;
     aucun token/URL/chemin dans les nouveaux logs `warn`.
  6. Gate PO (hors executor) : validation visuelle light/dark + busy/generating
     (cartes Live, givre WIP, rows cold, badge loop guarded, page Settings) et
     un round-trip réel `PUT /control/settings` sur cachyos.
- **verify** : les 4 commandes ci-dessus ; attendu 0 failure/error.
- **commit** : `docs(12): changelog for dashboard UI polish, settings and loop guard`.

## Notes Ponytail (skips délibérés)

- Pas de loop guard côté engine : tout au routeur ; le `Recorder` (process
  engine) n'est pas modifié — `loop_guarded` est une projection additive du
  snapshot relayé.
- Pas de nouvel endpoint ni de nouveau flux SSE pour `loop_guarded` : la clé
  voyage dans le snapshot `/metrics` existant, projetée par `apply_overlay`.
- Pas de `localStorage` pour la config du loop guard (`prefs.js` reste
  thème + gouttes) : `server.conf` + `/control/settings`, pattern HF14/Phase 7.
- Pas d'async/SSE pour les settings : `GET`/`PUT` synchrones existants.
- Pas de rollback/health-check/auto-désactivation du loop guard après
  déclenchement (upgrade ultérieur si faux positifs en prod).
- Pas de nouvelles clés conf pour les constantes egress (`TOOL_WINDOW`,
  `TOOL_REPS`, `TEXT_WINDOW`, `TEXT_REPS`) : constantes Ruby.
- Pas d'appariement du tag via décodage du flux SSE upstream
  (`shortcut:` commenté dans `apply_overlay`) → appariement sur le premier
  `live.id` observé.
- Pas de compteur de cold cache dans le recorder : compté côté frontend sur
  `snapshot.requests` (0 champ engine ajouté).
- Pas de refonte du design system, pas de nouveau composant partagé pour les
  badges : réutilisation de `.badge.warning` / `.badge.secondary`.
- Pas de changement d'installateur pour écrire les 3 clés dans `server.conf`
  (absent = défaut).
- Pas de nouveau framework de test : extension des suites `node --test` et
  minitest existantes.
- `ROADMAP.md` R-54 mentionne `prefs.js` comme persistance : **écart assumé** —
  `12-CONTEXT.md` décision 9 (postérieure, verrouillée) impose la persistance
  serveur `server.conf` ; c'est elle qui s'applique.

## Artifacts this phase produces

Fichiers nouveaux :

| Fichier | Contenu |
|---|---|
| `lib/citri/router/loop_guard.rb` | `Citri::Router::LoopGuard` (`LOOP_MESSAGE`, `Ingress`, `Egress`, constantes egress) |
| `frontend/src/routes/settings/+page.svelte` | page `/monitor/settings` |
| `frontend/src/lib/settings.js` | `createSettings` (GET/PUT `/control/settings`) |
| `test/router_loop_guard_test.rb` | tests détecteurs |
| `frontend/test/{ui-cleanup,page-ui-cleanup,cold-cache,requests-cold,derive-cold,settings,loop-guard-badges}.test.js` | tests frontend par chantier |

Symboles/slots nouveaux (fichiers existants) :

| Symbole / clé | Fichier |
|---|---|
| `isColdRow(request)`, `coldCount(requests)`, `LOOP_GUARD_LABEL` | `frontend/src/lib/derive.js` |
| `mapRequestRow().cold`, `mapRequestRow().loopGuarded` | `frontend/src/lib/derive.js` |
| classes `.queue-drop.queued`, `.wip-frost`, `.row-cold` | `frontend/src/app.css` |
| badge `Model: <nom>` + lien `/monitor/settings` | `frontend/src/routes/+page.svelte` |
| `Router::Server` kwargs `loop_guard_enabled:`/`loop_guard_threshold:`/`loop_guard_similarity:` | `lib/citri/router.rb` |
| clés settings `loop_guard_enabled`/`loop_guard_threshold`/`loop_guard_similarity` (GET+PUT) | `lib/citri/router.rb` |
| clés conf `CITRI_LOOP_GUARD_ENABLED`, `CITRI_LOOP_GUARD_THRESHOLD`, `CITRI_LOOP_GUARD_SIMILARITY` | `lib/citri/dashboard/config.rb`, `server.rb` |
| snapshot `requests[].loop_guarded`, `live.loop_guarded` | projection `lib/citri/router.rb` |

## Requirement coverage

| Requirement | Tasks |
|---|---|
| R-51 UI cleanup (cartes KPI + model header) | 12-01, 12-02 |
| R-52 WIP drops 1 colorée / autres grises | 12-01 |
| R-53 cold cache (compteur, ❄, givre WIP) | 12-03, 12-04, 12-05 |
| R-54 page `/settings` + persistance serveur | 12-06, 12-07, 12-08 |
| R-55 loop guard egress | 12-09, 12-10 |
| R-56 loop guard ingress (similarité, message, tag) | 12-09, 12-10 |
| R-57 badge `loop_guarded` (Requests + WIP) | 12-05, 12-11 |
| Gates / CHANGELOG | 12-12 |

## Edge cases / failure modes

| Cas | Comportement attendu |
|---|---|
| `queued` null (aucun `/control/status`) | carte `Queued` déjà absente ; gouttes absentes ; pas de crash |
| `snapshot.requests` vide | `coldCount` → `{cold: 0, total: 0}` ; compteur `—` |
| `cached_tokens` absent d'une row | `cold` = `false` (pas de ❄, pas de faux positif) |
| prefill terminé / requête non froide | classe `wip-frost` retirée (dérivée, aucun timer) |
| body de completion non JSON / `messages` absent | aucune injection, requête non gardée, forward inchangé |
| prompt vide | pas d'empreinte, fenêtre non alimentée |
| guard désactivé à chaud | fenêtre vidée, plus d'injection, plus de tag, snapshot propre |
| `/control/settings` PUT invalide | `400 invalid_settings`, runtime et conf inchangés |
| conf non inscriptible | `500 conf_write_failed`, champs runtime inchangés |
| egress : flux non-SSE (JSON) | détection sans troncature hasardeuse ; `warn` loggué, réponse relaidée |
| exception dans un détecteur | jamais propagée au relais (`rescue` → comportement d'origine) |
| `/metrics` dégradé (aucun engine prêt) | `degraded_metrics` inchangé ; `loop_guarded` simplement absent |
| route `/monitor/settings` prerendue | page statique servie comme `/monitor/login` ; API `PUT` reste sur `/control/settings` |

## Assumptions

- La page Settings vit sous `/monitor/settings` (le dashboard est servi en
  préfixe `/monitor`) ; le client appelle `/control/settings` en chemin absolu
  (même origine, routeur). À confirmer au premier build (`build/settings/`).
- `live` (snapshot) porte de quoi savoir si la requête active est froide
  (`cached_tokens` ou `prompt_processed` en prefill) — à vérifier dans
  `recorder.rb#build_live` avant d'écrire 12-03 ; à défaut, se rabattre sur
  `snapshot.requests[0]` / `live.state === 'prefill'`.
- Le format relayé par `/v1/chat/completions` est SSE pour les requêtes
  stream et JSON pour les non-stream : 12-10 lit le code du forwarder avant de
  choisir la surface d'enveloppe egress.
- `settings_persist` est injecté par `server.rb` (tests) et réel en prod : le
  guard ne lit jamais la conf directement.
- L'executor est sériel mono-slot : l'ordre 12-01 → 12-12 est respecté ; en cas
  d'exécution par vagues parallèles, seuls les fichiers listés par task sont
  touchés.
- Le bundle frontend local est gitignored (R-07) ; la CI le rebuild au release.
