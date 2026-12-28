---
phase: 09-update-log-tail
date: 2026-12-28
source: gsd-explore + pm-researcher (omnisleev/combo-reasoning, 2026-12-28)
---

# Phase 9 — Research (condensé)

## Constats vérifiés (research pm-researcher 2026-12-28, branch base origin/dev)

1. **Frontend update** : `controls.update()` (controls.js:155-193) — `busy` tenu
   pendant tout le round-trip POST (deadline serveur ~3920 s), cadence 1 s
   héritée (`nextPollMs`, l.42-44), corps de réponse jamais lu, `updateMessage`
   seul visible (InfoView.svelte:82-96). Pas de timer dédié, pas de champ de
   progression. Tests busy-in-flight pinés (controls.test.js:622-644).
2. **Serveur** : `run_update` (server.rb:279-306) synchrone sous `@mutex` busy
   lock ; `ActionGuard.call(UPDATE_TIMEOUT=3860)` ; `status_reply` (l.249-258)
   répond AVANT le `try_lock` (l.182/194) → status lisible pendant l'update ;
   `@restart_pending` + `on_restart` (l.641-645, TERM self 1 s après reply)
   inchangés. Aucun état d'update en vol au-delà de `busy`.
3. **Updater** : aucun état persistant ; reconstruit par appel
   (`(@updater || Updater.new).update`, l.282). `gem_install` calcule
   `[ok, stderr[0,200]]` (updater.rb:112-150) mais `update` jette l'erreur
   (`ok, _err = @install.call(path)`, l.73). Codes : `metadata_failed`,
   `download_failed`, `checksum_mismatch`, `install_failed`. Gems moteurs :
   compilation llama.cpp >180 s, plafond 900 s/gem (l.29-33).
4. **Audit/réponse** : règle « pas de token/URL/chemin dans audit/error/reply »
   (PLAN info-update-release §93-96, rappelée server.rb:274-278). Audit update :
   `ok` (duration), `update_failed` (`<gem>: <code>` court), `timeout`. Le
   stderr n'est JAMAIS enregistré aujourd'hui.
5. **Pattern switch réutilisable** : journal `{ts, step, detail}` ring 20,
   `log_tail` borné 2048 scrub UTF-8 failed-only (router.rb:238, 288-302 ;
   server.rb enrich), classes `.progress-panel`/`.log-tail` livrées en phase 8,
   `whitelistLabel` + `ENGINE_STEP_LABELS` (derive.js:46-62), `fmtUptime`/
   `timeLabel`/`EM_DASH` existants.

## Conclusion

Le delta minimal = journal côté Daemon + callback Updater + conservation du
stderr + panneau InfoView (miroir phase 8). Pas d'async-isation du POST (diff
beaucoup plus large : `@mutex`, `@restart_pending`, ActionGuard, ordering
reply-then-restart). Touchpoints : `updater.rb`, `server.rb`, `derive.js`,
`controls.js`, `InfoView.svelte`, `controls.svelte.js` (forward), tests,
rebuild bundle. Détail complet : `09-CONTEXT.md`.

## Non-recherché (volontairement)

- Pas de recherche web : le besoin est interne (patterns déjà livrés en phase 8
  + contraintes audit du PLAN info-update-release, déjà lus).
- Pas de benchmark : pas de changement de constantes timeout/install.
