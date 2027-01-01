# 17-REVIEW.md — Phase 17 (auto-update logs & resilience, B8 / Gitea #27)

- Revue du diff `43d0b33..fe460fd` sur `feat/phase17-autoupdate` (worktree `.worktrees/phase17-autoupdate`).
- Ordre doctrine respecté : **security → code review → gates**.
- Périmètre confirmé : 12 fichiers (6 production + 6 test), 5 commits atomiques
  (905c8d8 17-01 updater, bd4e05e 17-02 server, 296c3d4 17-03 router, 85088f7 17-04
  derive/InfoView, fe460fd 17-05 controls). Rien de rubygems.rb / proxy.rb /
  CHANGELOG / .planning committé — **scope fence tenu**.
- Rapport écrit non committé (revue seule, zéro modification de code de production).

## Verdict : APPROVE WITH NOTES

0 BLOCKER / 0 MAJOR / 1 MINOR / 4 NIT-INFO. Tous les contrats D-A à D-F sont
implémentés conformément au plan ; tous les gates sont verts ; aucun leak de
sécurité dans le nouveau code.

## 1. Security review — PASS

- **Fuites** : aucun token, URL rubygems.org, chemin local ou `e.message` dans
  audit, réponse HTTP, journal ou `log_tail`. Couvert par les tests eux-mêmes
  (`refute_includes … 'rubygems.org'`, `refute_includes … 'http'`,
  `refute_includes … 'SSLError'`, `refute_includes body 'token'`).
- **error_reason (whitelist)** : uniquement les tokens du plan D-B
  (`http_<ddd>`, `too_large`, `too_many_redirects`, `timeout`, `tls_error`,
  `network_error`, `invalid_json`, `invalid_metadata`, `invalid_download`,
  `error`) ; `reason` présent seulement pour `metadata_failed`/`download_failed`.
  Aucune interpolation de `e.message` (classe/message testés négativement).
- **Bornes** : `gem` borné 64, `detail` ≤ 64, `log_tail` synthétisé à partir de
  gem+detail bornés (cap 2048 + scrub UTF-8 existant). `UPDATE_JOURNAL_MAX` = 64
  (assert dans le test du ring buffer).
- **Invariants** : `Updater#update` ne lève jamais (rescue externe → `error`) ;
  `emit_step`/`log_outcome` swallow ; `AUDIT_KEYS`/`CODES`/`UPDATE_TIMEOUT`/
  `INSTALL_TIMEOUT_S` inchangés ; `maybe_restart` fire-once (asserts
  `restarts == [1]` en failure partielle ET en timeout) ; audit code-only.
- **router `server_reply`** : préserve la string d'erreur du daemon verbatim
  (test 502 avec error + failed/installed/restart), fallback code sinon (tests
  409 busy et 502 avec `error: 42` non-string). Les erreurs du daemon sont
  des strings générées par le serveur (« update failed: gem (code) »), pas de
  données utilisateur — pas de surface d'injection.
- **Exception héritée (INFO)** : le rescue `StandardError` de `run_update` audite
  et répond toujours `e.message` (trunc/200) — comportement **pré-existant**,
  plan-locked inchangé (D-D). `Updater#update` ne levant jamais, ce path n'est
  atteignable que par une erreur interne du serveur. À noter pour un futur
  durcissement (candidat backlog), pas un finding de la phase 17.

## 2. Code review — PASS

- **updater.rb (D-B/D-C)** : `compare_local` (same/diff/update/unknown) correct ;
  skip download+install quand `same` (test : exactement les 2 URLs metadata, 0
  install) ; `unchanged:[…]` ajouté seulement si non vide ; verdict `diff`/`unknown`
  réinstallent ; `local_state` raising → nil/unknown (testé) ; `verifying` detail
  `cur=… tgt=… sha=<12-hex>`.
- **server.rb (D-A/D-D)** : journal dédupliqué (pas d'append `failed` si le
  journal finit déjà sur `failed`) ; tail synthétisé `gem: code (reason)` quand
  pas de log ; restart = `installed.any?` (aucun restart sur unchanged-only) ;
  timeout dérivé des entrées `ready` du journal (gem=entry[:gem],
  version=entry[:detail]) ; `failed={gem:nil, code:'timeout'}` ; `duration`
  ajouté au bloc update et à `/control/status` (monotone, ≥ 0, asserts).
- **router.rb (D-E)** : mapping status inchangé (400/409/504/502) ; fields
  `failed`/`installed`/`restart` passés tels quels.
- **Frontend (D-F)** : `UPDATE_STEP_LABELS` 6 clés avec `unchanged:'Unchanged'` ;
  `updatePhaseSummary` exact (« Phase: Failed · ran 3m 24s · failed 1m 2s ago »
  etc.) ; `InfoView` rend `e.gem` dans le journal ; `controls.js` : 2xx
  `restart:false` → « Already up to date » (busy/pendingKind libérés via le
  `finally` existant — vérifié : `holding` reste false), échec → « — <reason> »
  puis «; restarting to activate installed gems» si `restart===true` ; parse
  défensif du body (body absent/invalide → comportement antérieur conservé).
- **Tests** : réécritures RED→GREEN honnêtes (NO_LOCAL lambda pour déterminisme,
  expected_reasons exacts, hashes `failed` exacts avec/sans `reason`, dedupe,
  tail synthétisé, cap 64, duration, timeout-ready, unchanged-only no-restart,
  preservation router + fallback, default `local_state` testé sur minitest dans
  le conteneur). Couverture complète de la liste RED/GREEN du plan — rien de
  manquant, pas de régression silencieuse (comptes base↔HEAD comparés, § 3).
- **Ponytail** : rien de supprimable. Le volume de tests updater (+269 lignes)
  est proportionnel à la surface contractuelle (tokens de whitelist exigent des
  assertions exactes). Aucun dead code, aucune abstraction inutile.

## 3. Gates observés (tous verts)

Exécutés dans Docker `ruby:3.3` (gems installés, rien simulé) :

| Gate | Base 43d0b33 | HEAD fe460fd |
|---|---|---|
| test/updater_test.rb | 29 runs / 98 assert | **36 runs / 129 assert / 0 fail** |
| test/server_test.rb | 127 runs / 549 assert | **133 runs / 621 assert / 0 fail** |
| test/router_test.rb | 94 runs / 542 assert | **96 runs / 556 assert / 0 fail** |
| Ruby total | 250 / 1189 | **265 runs / 1306 assert / 0 failures** |
| node --test (derive, info-view, controls) | — | **149 pass / 0 fail** |
| npm test (full frontend) | — | **264 pass / 0 fail** |

Note sur la baseline : la « 156/647 » du plan correspond à updater_test +
server_test à la base (29+127 runs, 98+549 assertions) — pas les trois fichiers.
À HEAD : 169 runs / 750 assertions sur ces deux fichiers. Cohérent, pas de
régression.

## 4. Findings

| # | Sévérité | Fichier | Finding |
|---|---|---|---|
| 1 | **MINOR** | `lib/citri/dashboard/updater.rb`, `test/updater_test.rb` | EOF newline perdue dans ce diff (`\ No newline at end of file` ; la base en avait une). Même classe que l'INFO de la revue Phase 16. À corriger avant merge (trivial). |
| 2 | NIT | `lib/citri/dashboard/updater.rb` (`compare_local`) | Le commentaire parle de « local sha » alors que toutes les branches comparent/affichent le sha **cible** (l'implémentation est conforme au plan D-C — commentaire seul). |
| 3 | INFO | `lib/citri/dashboard/server.rb` (`run_update` rescue `StandardError`) | Audite et répond toujours `e.message` — pré-existant, plan-locked inchangé. Non atteignable depuis l'updater (ne lève jamais) ; candidat durcissement backlog (sort du scope B8). |
| 4 | NIT | `lib/citri/dashboard/server.rb` | Dans le path `result` non-Hash, `gem=nil` rend « update failed:  (code) » avec double espace. Cosmétique, shape pré-existant. |
| 5 | INFO | — | Dédup `close_update_state` : la comparaison `journal.last[:step] == 'failed'` s'appuie sur la clé symbole en mémoire (payload `/control/status` expose des strings) — correct mais verbeux à re-vérifier ; l'assert serveur couvre le comportement. |

## 5. Gates PO restants (inchangés, hors scope revue)

- Merge vers `dev` via PR après correction du finding #1 (newline EOF).
- D5 : vérification navigateur visuelle (thèmes light/dark, état busy,
  journal/tail rendus, message « Already up to date »).
- Entrée CHANGELOG `## Unreleased` au moment de la PR (dev→main).
