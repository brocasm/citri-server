# REQUIREMENTS — citri-dashboard

## Milestone v1.0 — Live dashboard

- R-01..R-06 : Phases 1-2 (metrics, controls, deploy) — completed 2026-12-23.
- R-07..R-11 : Phase 3 CI Release Automation — planned.
- R-12..R-16 : Phase 4 Configuration sans variables d'environnement — planned.

### Phase 5 — Routeur unifié & management de modèles (captured 2026-12-23, explore)

- [ ] R-17: Reverse proxy unifié sur 8080 — entrée unique (API OpenAI + dashboard) ;
  moteurs sur 127.0.0.1 port aléatoire ; `/dashboard*` orienté vers le dashboard,
  tout le reste routé vers le bon moteur.
- [ ] R-18: Routage par champ `model` du body JSON (contrat OpenAI : chat/completions,
  completions, responses, embeddings, models) ; mapping modèle→backend lu dans les `.ru`
  et maintenu en mémoire par le routeur (démon monolithique).
- [ ] R-19: Spawn des engines par le routeur en enfants Ruby directs
  (`Process.spawn`, ports aléatoires bind `:0`) — **pas de systemd, pas de sudo**
  (portabilité Alpine/sans-systemd, minimalisme) ; aucun modèle démarré au boot.
- [ ] R-20: Fallback = backend actuellement monté pour modèle inconnu ; switch strict
  par défaut ; auto-switch configurable (défaut false) = unload/load automatique.
- [ ] R-21: Bearer token sur toutes les requêtes (API + `/dashboard*`), token dans la
  conf d'install partagée (pas de variable d'environnement — cohérent Phase 4).
- [ ] R-22: Un seul service monolithique (contrôleur + routeur + dashboard) sur un
  socket/port unique 8080 ; auto-up configurable au lancement (démarre un ou
  plusieurs backends) ; helper CLI optionnel d'install de service (systemd OU
  openrc) pour lancer le contrôleur au boot ; cascade kill des enfants si le
  contrôleur down (pas de doublons fantômes).

### Phase 9 — Update : journal de progression + log_tail (captured 2026-12-28, explore)

- [ ] R-40: Journal d'étapes par gem — `Updater` émet des événements
  (fetch/install/ready/failed) ; `Daemon` tient `@update_state` horodaté
  (shape `{ts, step, detail}`) ; le tail stderr de `gem_install` est conservé
  dans le hash de failure (`failed: {gem, code, log}`).
- [ ] R-41: Bloc `update` dans `/control/status` — `status_reply` ajoute
  `update: {phase, journal, log_tail}` (échec seulement, borné 2048 o,
  UTF-8 safe, `nil`/absent hors échec) ; audit inchangé (codes uniquement).
- [ ] R-42: Panneau de progression dans la `.update-card` de `InfoView` —
  phase courante, durée écoulée, dernières étapes horodatées, `log_tail`
  à l'échec ; `derive.js` whitelist de labels d'étapes ; verification
  light/dark + busy/generating.
- [ ] R-43: `controls.js` — `busy` maintenu jusqu'à l'état terminal du
  bloc `update` (si besoin) ; tests `server_test` / `updater_test` / frontend ;
  rebuild du bundle statique committé.
