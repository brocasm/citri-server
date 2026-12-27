---
title: "Exploration — Choisir le moteur démarré par défaut au boot du citri-server"
date: 2026-12-26
status: brainstorming (pré-discuss, aucun code)
context: "Demande PO : possibilité de choisir quel engine démarre par défaut au démarrage de citri-server depuis le dashboard. Changement dans le bon fichier de conf (server.conf) ?"
---

# Explorer — « défaut engine » au démarrage

## Demande et état des lieux (vérifié)

Demande PO : depuis le dashboard, choisir quel moteur (engine) démarre par défaut au boot
de `citri-server`, en persistant dans `~/.config/citri-server/server.conf`.

Ce qui existe déjà :

- `CITRI_AUTOUP_BACKENDS` est une clé **OPTIONAL** de `server.conf` (liste séparée par
  virgules), écrite par `citri-server install --autoup b1,b2` uniquement
  (`lib/citri/dashboard/config.rb:31`, `lib/citri/dashboard/server.rb:1212`).
- Au boot de `serve`, la clé est lue une fois, splittée/stripée, puis `autoup!` est lancé
  dans un thread après la mise en écoute HTTP (`server.rb:654-666`).
- `Supervisor#autoup!` démarre les backends **dans l'ordre**, séquentiellement (bloquant
  jusqu'à readiness, jusqu'à 600 s chacun) ; un nom inconnu ou un start en échec logue un
  warning et est sauté — jamais un échec de boot (`lib/citri/router/supervisor.rb:154-170`).
  La liste validée à l'exécution est le **catalogue** découvert depuis `config_*.ru` du
  config dir (`lib/citri/router/catalog.rb:44-62`), pas la liste fixe du daemon.
- Aucun chemin d'écriture dashboard : `PUT /control/settings` ne gère que les booléens
  `busy_strict` et `auto_switch` (flag runtime + persistance via `Config.set_key`) ;
  `GET` renvoie ces deux flags seulement (`lib/citri/router.rb:147-187`,
  `server.rb:858-881`).
- `Config.set_key` fait une réécriture atomique cible `KEY='value'` (tmp+rename), refuse
  les clés inconnues et lève `Config::Error` si le fichier n'est pas inscriptible
  (`config.rb:110-134`).
- Le dashboard expose déjà un sélecteur « Engine unit » (2 options fixes `qwen4`/`muse`)
  avec Start/Stop/Restart/Switch confirmé, qui pilote le supervisor **à chaud**
  (`frontend/src/lib/ControlsView.svelte:122-166`, `server.rb:27` `BACKENDS`).
  Les settings existants sont des toggles « hot toggles — persisted to the server conf »
  (`ControlsView.svelte:168-196`, `frontend/src/lib/controls.js:144-188`).

Point d'attention découvert : la liste d'options n'est pas unique dans le code —
`BACKENDS` du daemon = `qwen4, muse` (unités contrôlables via `/control/action`), tandis
que le **catalogue** (source du supervisor pour `start`/`autoup!`) inclut tout
`config_*.ru` du config dir, y compris `mock` (seedé par install, démarrable seulement via
autoup, cf. `examples/config_mock.ru:12-15`). Toute écriture de `CITRI_AUTOUP_BACKENDS`
doit être validée contre le catalogue (ce que `autoup!` accepte réellement), pas contre la
liste fixe du daemon.

## 1. « Par défaut » : choix unique ou liste ordonnée ?

Rappel de sémantique : `autoup!` démarre tous les noms listés, en ordre, et `mounted`
renvoie le premier engine `ready` (`supervisor.rb:150-152`). Avec deux entrées, deux
engines peuvent tourner ; l'ordre n'a d'effet que sur l'ordre de boot et le premier monté.

| Option | Ce que ça écrit | Pour | Contre |
|---|---|---|---|
| A. Défaut unique (select/radio) | `CITRI_AUTOUP_BACKENDS='<nom>'` (ou `''` = aucun) | Répond littéralement à « quel engine démarre par défaut » ; 1 valeur = pas d'UI d'ordre ; simple à valider/persister | Si la conf contient déjà `qwen4,muse` (install `--autoup`), un save écrase la liste et perd l'autre entrée |
| B. Liste complète cochable (+ ordre) | réécrit la liste `a,b,c` | Préserve la capacité multi déjà offerte par `install --autoup` ; aucune perte silencieuse | UI checkbox + réordonnancement (montée/descente), gestion vides/doublons ; surdimensionné si le PO ne veut qu'un « moteur par défaut » |
| C. Défaut = première entrée, reste préservé | `selected,reste...` | Évite la perte de `qwen4,muse`, pas d'UI d'ordre | Sémantique cachée : le dashboard ne montre qu'un moteur mais d'autres démarrent quand même — confusion garantie |
| D. Ne pas persister (réutiliser sélecteur + Switch) | rien | Zéro travail | Ne répond pas à la demande (survit pas au reboot) |

Recommandation : **A**, avec `''` / « Aucun » accepté (déjà géré par le boot : liste vide
= rien ne démarre). C'est le plus petit changement qui honore la demande. Douleur connue :
écrase une liste multi issue de `install --autoup`. On la signale dans l'aide du select et
on pose la question au PO (garder/perdre les entrées multiples). Si le PO dit vouloir
gérer plusieurs moteurs, basculer sur B (le code de persistance reste le même, seul le
contrat de body/UI change).

Note VRAM : d'après les commentaires du superviseur, `switch` stoppe tout autre engine
avant de démarrer le suivant pour libérer la VRAM (`supervisor.rb:24-27`, `93-101`) ;
lancer plusieurs engines au boot est possible mais c'est le mode « avancé » de
l'installeur, pas le cas d'usage « moteur par défaut ».

## 2. Effet immédiat (hot-apply) ou au prochain démarrage ?

- **A. Persistance seule, effet au prochain `serve`** (recommandé). `CITRI_AUTOUP_BACKENDS`
  n'est lu qu'au boot (`server.rb:654`) ; rien ne le réinjecte à chaud. Le PUT répond et
  l'UI affiche « prend effet au prochain démarrage de citri-server ; utiliser Switch pour
  appliquer maintenant ». Le besoin « tout de suite » est déjà couvert par le sélecteur
  Engine unit + Switch confirmé existant (qui, lui, coupe les requêtes en cours).
- **B. Hot-apply** : PUT déclenche `supervisor.switch(nom)`. À éviter : opération longue
  (stop + TERM/KILL grace + boot readiness jusqu'à 600 s) dans un PUT, il faudrait un
  traitement asynchrone/confirmé, et ça dupliquerait le bouton Switch qui gère déjà
  confirmation, busy et audit. Risque de couper des requêtes en cours sur un simple
  changement de toggle.
- **C. Hybride « appliquer aussi maintenant » (case à cocher)** : couvre les deux mais
  ajoute une interaction et un état de course avec `busy`. À ne faire que si le PO le
  demande explicitement.

Recommandation : **A**. Cohérent avec la nature boot-only de la clé (à la différence de
`busy_strict`/`auto_switch` qui sont lus et stockés en mémoire runtime, donc hot-flippables).

## 3. Validation

- **Source de vérité** : clés du catalogue (`@catalog` déjà présent dans
  `Router::Server`, `router.rb:45`) au moment du PUT/GET. Rejeter un nom inconnu en
  `400 invalid_settings` donne un retour immédiat au dashboard ; le warn-skip de `autoup!`
  au boot reste la défense pour les confs éditées à la main (comportement inchangé).
- **Valeurs acceptées** : `<nom>` du catalogue, ou `''`/`null` pour « aucun » (écrit `''`).
  Trim des espaces. Rejeter virgule / quote / newline (même si la membership catalogue
  suffit en pratique, garder le contrôle avant `Config.set_key` qui n'échappe pas les `'`).
- **Doublons** : impossibles avec un select unique ; si option B retenue, normaliser
  (trim, drop empty, uniq en préservant l'ordre) ou refuser proprement.
- **Alternative « accepter tout, warn-skip au boot »** : zéro validation côté PUT, mais le
  dashboard ne peut pas montrer que la valeur est inutile et on persiste une conf
  silencieusement fausse. Rejet au PUT recommandé, warn-skip au boot conservé.
- **Écriture impossible (conf root-owned, process non-root)** : `Config.set_key` lève et
  le pattern existant renvoie `500 conf_write_failed` avec message dans `settingsError`
  (`router.rb:175-181`). Même limite que les flags existants ; ne pas tenter de la
  contourner dans cette phase. Attention : ne pas laisser le flag runtime modifié si la
  persistance a échoué (pour un défaut boot-only c'est sans effet immédiat, mais garder
  l'ordre write-puis-state évite un état incohérent).

## 4. Chemin d'écriture

| Option | Surface | Verdict |
|---|---|---|
| A. Étendre `PUT /control/settings` | ajouter `default_engine` (string ou null) dans le body/GET ; `settings_persist` étendu pour écrire `CITRI_AUTOUP_BACKENDS` | **Recommandé** : réutilise auth session, règle CSRF JSON-only, limite de taille, handler d'erreur conf, et le couple `setSetting`/`loadSettings` du frontend |
| B. Nouvel endpoint dédié (`/control/default-engine`, `/control/conf`) | nouvelle route + auth + validation + tests | Surface inutile pour une valeur de plus ; YAGNI |
| C. Réutiliser `/control/action` (action `set-default`) | passe par le handler/daemon/audit actions | Mélange « action moteur » et « préférence persistée » ; l'audit d'actions n'a pas à logguer un setting ; rejet |
| D. CLI seulement (`citri-server config set`) | pas de dashboard | Ne répond pas à la demande PO |

Détails si A :
- `build_router` doit aussi lire la valeur boot (`conf.fetch('CITRI_AUTOUP_BACKENDS','')`)
  pour l'exposer en GET, et le writer écrit la clé via `Config.set_key(conf_path,
  'CITRI_AUTOUP_BACKENDS', nom)`.
- GET `/control/settings` renvoie en plus `default_engine` (première entrée non vide ou
  `null`) — à documenter si la conf contient plusieurs noms (voir question PO).
- Frontend : un `<select>` dans la section Settings (même bloc que les deux toggles),
  options = noms du catalogue (à exposer via la réponse settings ou réutiliser les
  backends de status si on se limite à qwen4/muse), option « Aucun ». Réutiliser
  `controls.setSetting('default_engine', valeur)` (PUT puis re-read, jamais optimiste) et
  afficher l'aide « effet au prochain démarrage ».
- Attention aux tests existants qui pinent la forme exacte de GET/PUT settings
  (`test/router_test.rb:400-445`) : ils seront à étendre.

## 5. Ce qu'il ne faut PAS construire

- Pas de nouvelle clé de conf (pas de `CITRI_DEFAULT_ENGINE`) : une seule source de
  vérité, `CITRI_AUTOUP_BACKENDS`.
- Pas de hot-apply dans le PUT, pas de switch automatique implicite.
- Pas de modification de la politique de restart/backoff du superviseur ni du warn-skip au
  boot.
- Pas d'ordonnancement, de priorité, de fallback chain, de per-engine scheduling.
- Pas de relecture live de la conf (SIGHUP, watcher) : le boot lit la conf, point.
- Pas d'unités systemd/activation : les engines sont des processus spawnés (pas de
  `systemctl`/`sudo`), la demande porte sur l'autostart logiciel.
- Pas de gestion des `--set KEY=VALUE` de la CLI dans l'UI : un `--set
  CITRI_AUTOUP_BACKENDS=` en ligne de commande reste prioritaire pour cette invocation
  (précédence documentée CLI > conf) ; le dashboard écrit la conf, pas la ligne de commande.
- Pas de refonte du sélecteur « Engine unit » ni du bouton Switch (le flux immédiat existe).

## 6. Notes de périmètre Ponytail (à sauter volontairement)

- UI : un seul `<select>` dans la section Settings existante, pas de nouvelle page/vue.
- Contrat : un seul champ ajouté à `/control/settings` ; pas de nouvel endpoint.
- Multi-sélection ordonnée : sautée (réponse unique) ; à ajouter seulement si le PO veut
  gérer plusieurs engines autostart depuis le dashboard.
- Indicateur « défaut vs moteur actuellement monté » : sauté ; un simple texte d'aide
  suffit (« effet au prochain démarrage »).
- Validation : membership catalogue + refus virgule/quote/newline au PUT ; pas de
  sanitizer générique ni de migration des confs existantes.
- Audit : pas de nouvelle entrée d'audit pour un setting (comme les toggles existants).
- Tests : couvrir PUT persistant `CITRI_AUTOUP_BACKENDS` + GET le relit + validation
  refus ; pas de suite dédiée supplémentaire.

## Recommandation

1. Étendre `GET/PUT /control/settings` avec `default_engine` (nom d'un backend du
   catalogue, ou `null`/`''` = aucun), persisté dans `CITRI_AUTOUP_BACKENDS` via
   `Config.set_key`.
2. UI : un `<select>` dans Settings (même section, même pattern `setSetting`/re-read),
   avec mention « appliqué au prochain démarrage de citri-server » ; le switch immédiat
   reste le flux Engine unit + Switch existant.
3. Validation au PUT (400 `invalid_settings` sur nom hors catalogue ou caractères
   interdits) ; warn-skip au boot conservé ; erreur d'écriture → `500 conf_write_failed`
   comme les toggles.
4. Rien d'autre (pas de hot-apply, pas de nouvelle clé, pas d'ordonnancement).

Raison : plus petit diff qui honore la demande, réutilise tout le chemin
settings/auth/CSRF/conf/UI existant, et laisse intacte la sémantique boot-only de
`CITRI_AUTOUP_BACKENDS`.

## Questions ouvertes pour le PO

1. **Défaut unique vs liste** : si la conf contient `qwen4,muse` (issue de `install
   --autoup`), choisir un défaut unique dans le dashboard écrase la liste et ne garde que
   le moteur choisi. OK, ou faut-il préserver les autres entrées / gérer la liste
   complète ?
2. **Effet** : au prochain démarrage de citri-server (recommandé, avec le bouton Switch
   existant pour l'immédiat), ou voulez-vous que choisir le défaut déclenche aussi un
   switch immédiat ?
3. **Option « Aucun »** : faut-il pouvoir choisir « aucun moteur au démarrage » (écrit
   `CITRI_AUTOUP_BACKENDS=''`) ou seulement l'un des moteurs ?
4. **Source des choix** : les seuls moteurs affichés dans le sélecteur doivent-ils être
   ceux du catalogue runtime (`config_*.ru`, inclut p.ex. `mock`), ou rester limités aux
   deux unités contrôlables `qwen4`/`muse` ?
