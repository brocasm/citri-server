---
phase: 11-autoupdate-workflow
status: discussed
discussed: 2026-12-29
source: .planning/debug/autoupdate-workflow-eval.md + .planning/notes/AUTOU-UPDATE-BRAINSTORM.md + .planning/debug/update-fail-no-log-restart.md + PO green light 2026-12-29
---

# Phase 11 — Auto-update workflow : CONTEXT (décisions verrouillées)

## Objectif

Rendre le workflow Auto Update fiable et lisible sur `cachyos-ia` (et les
déploiements OpenRC supportés) : le processus doit réellement sortir pour que
systemd `Restart=always` (ou OpenRC `supervise-daemon`) recharge le gem installé,
et chaque étape/issue de l'update doit laisser une trace explicite dans le log
service (`stderr` → journald), sans changer `audit.jsonl` ni le contrat HTTP.

Références d'évaluation (ne pas re-débattre) :
- `.planning/debug/autoupdate-workflow-eval.md` §1 (chaîne restart, phantom service),
  §2.2-2.3 (pas de troisième service, liste minimale), §3.2-3.3 (logs manquants),
  §4.2 (ce qui échoue encore).
- `.planning/notes/AUTOU-UPDATE-BRAINSTORM.md` §4 (ce qu'on ne construit pas),
  §5 option (f), §6 (recommandations de logs).
- `.planning/debug/update-fail-no-log-restart.md` (root cause TERM avalé,
  preuves live cachyos).

## Décisions PO (green light 2026-12-29, ne pas rouvrir)

1. **Pas de troisième service / broker / `systemd-run`.** On garde
   l'auto-signal `TERM` + `Restart=always` (systemd) comme superviseur externe.
   Le phantom service venait du processus qui ne sortait pas après `TERM`
   (`serve_thread` sans trap, puis trap sans `exit!(0)`), corrigé par `147c820`
   sur `dev` mais pas encore déployé sur `main`/`0.1.12`.
   Le gate release/déploiement (deliver `147c820` + cette phase vers `main`,
   publier > `0.1.12`, déployer cachyos, vérifier un update réel) reste un gate
   PO hors code.
2. **Logs durables dans le service log (journald), pas dans l'audit.**
   - Chaque étape d'update est miroitée sur le logger/`stderr` avec la cible
     explicite : gem, step, détail (version/SHA/durée quand connu) — pas de
     message générique.
   - Chaque issue par gem (installé / échoué) et le tail `gem install` élargi
     (2048 octets au lieu de 200) sont écrits dans le service log.
   - `audit.jsonl` reste **code-only** : schéma et `AUDIT_KEYS` inchangés, pas de
     token/URL/chemin dans l'audit ni dans la réponse HTTP. Le tail stderr du
     service log est un diagnostic opérateur (journald), déjà borné + scrub UTF-8.
   - Le toast UI affiche la cause serveur (`code`/`error`) au lieu du message
     générique unique.
3. **Pas de shutdown gracieux des engines avant `exit!(0)`.** Le nettoyage
   cgroup systemd au restart est accepté (shortcut assumé, brainstorm §5 f) ;
   upgrade vers `supervisor.shutdown!` seulement si des engines orphelins ou une
   contention VRAM sont observés après restart.
4. **OpenRC reste supporté.** Le template gagne la supervision/respawn
   (`supervise-daemon`) pour que l'auto-sortie après update relance le service,
   à parité avec `Restart=always` (systemd).

## Hors scope (brainstorm §4, eval §2.1)

- Pas de rollback / health-check-on-port / restauration de gem.
- Pas de socket activation ni de zéro-downtime.
- Pas de helper permanent, broker privilégié, `systemd-run`, polkit/sudoers.
- Pas de refonte du logger (gem externe, rotation fichier) : `stderr` → journald.
- Pas de persistance disque du journal d'update (mémoire seulement, perdu au restart).
- Pas de changement du schéma d'audit (`audit.jsonl` code-only).
- Pas de changement du contrat HTTP update (POST synchrone, `/control/status`,
  `UPDATE_TIMEOUT`, `@restart_pending`, `on_restart`), pas d'async/SSE.
- Pas de changement de `UPDATE_TIMEOUT`, `INSTALL_TIMEOUT_S`, `BASE_GEMS`,
  `default_gems`, ni de la liste server-owned des gems.

## Zones grises résolues

- **Place du log restart** : émis par le chemin `on_restart` (server.rb:736)
  juste avant `Process.kill('TERM', Process.pid)`, dans le thread différé de 1 s
  (le délai garde la réponse sur le fil pour le Bridge). Le helper
  `Server.restart_after_update(stderr:, delay: 1)` rend l'ordre
  log→TERM testable sans tuer le process de test ; le log contient pid + cible.
- **Log de version au boot** : les deux lignes « listening on » (mode bloquant
  `server.rb:780` et mode `--port 0` `server.rb:776`) ajoutent
  `(citri-server <VERSION>)` pour prouver quel gem a réellement été chargé après
  restart.
- **Format des logs d'étape** : une ligne par événement, lisible et grepable :
  `update gem=<gem> step=<step> detail=<detail>` (`detail` absent → `-`).
  Le détail porte la version (et préfixe SHA pour `verifying`) quand elle est
  connue ; les codes d'échec restent des codes serveur (`install_failed`, etc.).
- **Format des issues Updater** : une ligne par gem :
  `update gem=<gem> version=<v|-> outcome=<installed|failed> code=<code|-> duration_ms=<n> tail=<tail|->`.
  Les logs ne doivent jamais casser le contrat never-raises de l'Updater ni
  contenir token/URL (le tail stderr est le seul contenu brut, borné 2048 + scrub).
- **Updater logger** : injectable (`logger: nil` par défaut → no-op) ; le Daemon
  passe `logger: @logger`. Les tests unitaires injectent un `StringIO`.
- **Tail stderr élargi** : `gem_install` conserve jusqu'à 2048 octets (borne
  alignée sur `UPDATE_LOG_TAIL_MAX` côté Daemon), au lieu de `[0, 200]`, et
  inclut le message d'exception dans le rescue (`"#{e.class}: #{e.message}"`).
- **OpenRC** : `supervisor=supervise-daemon`, `respawn_delay=3`, `respawn_max=0`
  (respawn illimité = parité `Restart=always`), suppression de
  `command_background=false` (redondant avec le superviseur). Syntaxe à vérifier
  au test d'install (rendu du template), pas de changement systemd.
- **Message UI d'échec** : parser le corps JSON de la réponse non-2xx une seule
  fois ; si `error` est une string, retirer le préfixe redondant
  `update failed:` et afficher `Update failed: <reste>` ; sinon si `code` est une
  string, `Update failed (<code>)` ; sinon garder le message générique actuel.
  Corps absent/illisible → message générique (comportement actuel préservé).
- **Changelog** : une entrée `Unreleased` (Fixed/Changed) couvrant le restart
  durci, les logs spécifiques et l'OpenRC ; pas de bump de version (release
  workflow).

## Contrat / flux de données

- `Daemon#note_update_step` (server.rb:341-352) : met à jour le journal en
  mémoire (forme `{ts, step, detail}` inchangée) puis, **après le mutex**, écrit
  une ligne de log via `@logger` (si présent) ; toute erreur de log avalée.
  Le détail est tronqué à 64 chars dans le journal (existant) ; le log garde la
  cible gem/step/détail.
- `Updater#update(on_step:)` (updater.rb:54-98) : émet les mêmes steps (ordre
  inchangé) avec détail enrichi : `verifying` → `"<version> sha=<12 premiers>"`,
  `installing` → `<version>`, `ready` → `<version>` ; `fetching` reste `nil`,
  `failed` garde le code. Écrit une ligne d'issue par gem via le logger injecté.
- `Updater#gem_install` (updater.rb:121-159) : retourne `[ok, tail]` avec tail
  borné à 2048 + scrub ; le hash d'échec `failed: {gem, code, log}` reste le
  contrat vers le Daemon (le Daemon re-borne déjà à 2048 pour `/control/status`).
- `Server#install_signal_traps` (server.rb:639-646) : le trap exécute
  `begin; stop; ensure; exit!(0); end` dans le thread ; `stop` raising ne peut
  plus laisser le process vivant.
- `Server.serve` (server.rb:736, 776-780) : log restart avant TERM, ligne de
  boot avec `Citri::Dashboard::VERSION`.
- `frontend/src/lib/controls.js` `update()` (191-210) : lit `response.json()`
  sur non-2xx et compose `updateMessage` avec `error`/`code` ; `busy`/`hold`
  et les messages succès/rejet inchangés.
- `lib/citri/dashboard/templates/citri-server.openrc` : respawn OpenRC.

## Cas limites et modes d'échec

- Double TERM / `stop` qui lève (socket déjà fermé) → `ensure exit!(0)` sort
  quand même (statut 0, systemd/OpenRC relance).
- Réponse d'update lente : le délai de 1 s et l'ordre reply→log→TERM restent
  inchangés.
- `stderr` de `gem install` > 2048 octets → tail tronqué (fin du flux) et scrub
  UTF-8 ; le journal `/control/status` reste borné à 2048.
- `gem install` lève → `install_failed` + log d'issue avec message d'exception
  (borné) ; pas de `:log` si aucun process lancé.
- Update en échec → pas de restart ; audit `update_failed` code-only ; logs
  étape/issue avec code + tail dans le service log.
- Logs absents (`logger` nil) → no-op ; jamais d'exception propagée.
- Réponse non-2xx sans JSON / JSON invalide → message générique actuel.
- OpenRC sans superviseur (ancien template) → documenté ; le nouveau template
  exige `supervise-daemon` (OpenRC standard).
- Host systemd non modifié (`citri-server.service` inchangé).

## Notes Ponytail (skips délibérés + chemin d'upgrade)

- Pas de troisième service/broker/socket activation/rollback : systemd/OpenRC
  fournit déjà le superviseur externe ; l'upgrade rollback est un chantier séparé.
- Pas de shutdown gracieux des engines avant `exit!(0)` : `shortcut:` documenté
  dans le code ; passer à `supervisor.shutdown!` si engines orphelins/VRAM.
- Pas de persistance disque du journal d'update : le service log est la trace
  durable ; un journal disque est une feature séparée.
- Pas de refonte logger/rotation : `stderr` → journald collecte et rotate déjà.
- Pas de scrub du tail stderr dans le service log (opérateur seulement) ; le
  `/control/status` garde le scrub existant ; audit reste code-only.
- Pas de nouveau code d'erreur `install_timeout` dans cette phase (l'évaluation
  le proposait ; le brief d'exécution ne le liste pas) — follow-up si le besoin
  de distinguer timeout/compile émerge.
- Pas de changement du template systemd (`TimeoutStopSec` proposé en option
  dans l'évaluation) — follow-up séparé si un `systemctl restart` lent survient.

## Points de test

- `test/shutdown_test.rb` : TERM/INT réels (existants) + `stop` raising → sortie
  dans les 5 s ; trap `ensure`.
- `test/server_test.rb` : ligne boot avec VERSION ; log restart (helper
  `restart_after_update`) ; `note_update_step` miroir logger (gem/step/détail) ;
  journal/audit inchangés ; OpenRC template contient superviseur + respawn.
- `test/updater_test.rb` : détails d'étapes enrichis (version/SHA préfixe) ;
  lignes d'issue par gem (succès/échec, tail borné 2048, jamais de raise si
  logger/step lève) ; tail stderr élargi.
- `frontend/test/controls.test.js` : messages `Update failed (busy)`,
  `Update failed (timeout)`, `Update failed: citri (install_failed)`, fallback
  générique (corps absent/invalide), pas de changement `busy`/`error`.
- `CHANGELOG.md` : entrée `Unreleased`.
