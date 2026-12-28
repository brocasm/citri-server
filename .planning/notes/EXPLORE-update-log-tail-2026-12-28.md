---
title: Log-tail / journal de progression pour le processus d'update
date: 2026-12-28
context: /gsd-explore — miroir de la Phase 8 (switch) pour l'update. PO : « log tail pour le switch, faire la même chose pour le processus d'update ». Capture backlog, pas d'implémentation.
---

# Explore — log-tail pour le processus d'update (2026-12-28)

## Constat (vérifié, research pm-researcher 2026-12-28)

- **Switch (Phase 8)** : `Supervisor` tient un journal horodaté + `log_tail`
  (2048 o, échec uniquement) ; `router.rb` expose `phase` / `phase_since` /
  `phase_elapsed` / `journal` / `log_tail` via `/control/status` ;
  `ControlsView` affiche un panneau de progression ; `controls.js` poll à
  1 s tant que transitoire, `busy` maintenu.
- **Update (actuel)** : `run_update` bloque la requête HTTP sous
  `ActionGuard(UPDATE_TIMEOUT=3860 s)` ; `Updater#update` ne retourne que
  `{ok, installed}` ou `{failed: {gem, code}}` ; le stderr de `gem_install`
  (tronqué à 200 o) est **jeté** (`ok, _err = @install.call`, updater.rb:73) ;
  aucun journal, aucun `log_tail`, aucun état de progression — seule
  visibilité = audit final. Gems moteurs compilent llama.cpp depuis les
  sources (>180 s, plafond 900 s/gem) : c'est le cas d'usage le plus long
  du dashboard.
- **Frontend** : `controls.update()` maintient déjà `busy` pendant tout le
  round-trip HTTP et poll `/control/status` à 1 s tant que `busy` (pas de
  timer dédié) ; `updateMessage` seul, le corps de la réponse n'est jamais
  lu. `/control/status` est répondable pendant que `run_update` tient
  `@mutex` (`status_reply` avant le `try_lock`).
- **Aucun état d'update en vol côté serveur** (au-delà de `busy`) :
  `Updater` n'a que les injectables ; il est reconstruit à chaque appel
  (`(@updater || Updater.new).update`).
- **Tension documentée** : la règle « pas de token/URL/chemin dans
  audit/réponse » (PLAN info-update-release) s'oppose à un `log_tail` brut
  (stderr `gem install` contient chemins/URLs). Même tension que le
  `log_tail` du switch, déjà exposé tel quel.

## Décisions PO / PM (2026-12-28)

- **Ampleur : async + polling** (PO, via ask_user_question). Traduction
  technique retenue par la recherche : pas d'async-isation du POST
  (risque élevé — `UPDATE_TIMEOUT`, `@restart_pending`, restart ordering).
  Le POST reste synchrone ; le journal devient visible **pendant** le
  round-trip via `/control/status` (déjà pollé à 1 s) : c'est l'effet
  « async + polling » sans changer le contrat HTTP.
- **`log_tail` : stderr brut borné 2048 o, échec seulement** (PO délégué,
  choix PM) — même régime que le switch. Tension audit à trancher en
  revue sécurité de la phase, pas à l'explore.

## Delta visé (backlog, Phase 9)

- `Updater` : callback de progression par gem (fetch / install /
  ready / failed) + conservation du tail stderr dans le hash de failure
  (`failed: {gem, code, log}`) ; contrat never-raises et codes inchangés.
- `Daemon` (`server.rb`) : `@update_state` + journal horodaté
  (`{ts, step, detail}`), reset au démarrage de `run_update`, fermé sur
  terminal ; `status_reply` ajoute un bloc `update` (phase, journal,
  `log_tail` échec seulement, borné 2048 o, UTF-8 safe).
- Frontend : panneau de progression dans la `update-card` de `InfoView`
  (miroir ControlsView) ; `derive.js` : whitelist de labels d'étapes ;
  `controls.js` : maintenir `busy` jusqu'à état terminal du bloc `update`
  (si besoin).
- Audit inchangé (codes uniquement) ; tests `server_test` / `updater_test`
  / frontend ; rebuild du bundle statique committé.

## Non fait / reporté

- Pas de persistance disque du journal (perdu au restart, comme le switch).
- Pas d'async-isation du POST update (contrat, timeout, restart inchangés).
- Pas de scrub paths/URLs du `log_tail` (décision ci-dessus ; sécurité
  de phase à confirmer).
