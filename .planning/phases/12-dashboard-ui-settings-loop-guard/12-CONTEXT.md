---
phase: 12-dashboard-ui-settings-loop-guard
status: discussed
discussed: 2026-12-31
source: PO explore + brainstorming 2026-12-31, ROADMAP.md Phase 12
---

# Phase 12 — Dashboard UI polish + Settings + Hybrid loop guard : CONTEXT (décisions verrouillées)

## Objectif

Trois chantiers groupés sur le dashboard citri-server :
- **A — UI cleanup** : supprimer les cartes KPI redondantes (Queued, tok/s, Model) et déplacer le nom du model dans le header.
- **B — Cold cache indicators** : visuel de cold cache (flocon, effet glacé) dans LiveView et RequestsView.
- **C+D — Settings + Loop guard hybride** : page `/settings` pour configurer un loop guard au niveau du routeur, détectant les boucles à la fois en ingress (requêtes entrantes similaires) et en egress (sortie du modèle, inspiré de `mw00/project-maya`).

## Décisions PO (2026-12-31, ne pas rouvrir)

### Chantier A — UI cleanup

1. **Carte `Queued` supprimée** de LiveView — doublon avec les gouttes de la carte WIP.
2. **Carte `tok/s (live)` supprimée** de LiveView.
3. **Carte `Model` supprimée** de LiveView — nom du model affiché dans le header (`+page.svelte`), dans les badges à droite. Format : badge `Model: <nom>` (variant secondary).
4. **WIP drops** : première goutte garde la couleur de phase, les suivantes en gris `var(--muted)` avec opacity réduite.

### Chantier B — Cold cache indicators

5. **Compteur de cold cache** ajouté dans la carte `Cumulative tokens`.
6. **Vue Requests** : si `cached = 0`, remplacer le `0` par ❄ et passer la row en effet visuel cold cache.
7. **Carte WIP** : overlay CSS (`backdrop-filter: blur` + teinte bleutée) quand requête cold cache en prefill. Transition 300ms. Fond à la fin du prefill ou nouvelle requête.

### Chantier C — Page Settings

8. **Route `/settings` dédiée** (page SvelteKit séparée), accessible via lien dans header/footer. Servie sous le préfixe `/monitor` → URL `/monitor/settings`, fichier `frontend/src/routes/settings/+page.svelte`.
9. **Persistance serveur** : config dans `server.conf`, édité via `GET/PUT /control/settings` (pattern `setSetting` existant, comme `busy_strict`/`auto_switch` HF14). Pas de localStorage.

### Chantier D — Loop guard hybride

10. **Loop guard egress** (inspiré `mw00/project-maya` `serve/loop_guard.py`) : middleware Ruby dans le routeur (`router.rb`). Détecte répétitions tokens/tool calls dans la sortie. Action : force fermeture tag / termine turn.
11. **Loop guard ingress** : similarité Jaccard sur tokens du prompt. Seuil 90% (0.9). Fenêtre glissante N=15 requêtes. Si ≥ N requêtes similaires → loop détecté.
12. **Message append** : `"[loop-guard] Détection de requêtes similaires répétées. Pensez à varier votre approche."` — injecté en fin de messages système.
13. **Propagation du tag** : via `/metrics` SSE — champ `loop_guarded: true` sur la requête dans le snapshot. Badge dans RequestsView + carte WIP.

## Clés de configuration (server.conf)

| Clé | Défaut | Description |
|-----|--------|-------------|
| `CITRI_LOOP_GUARD_ENABLED` | `true` | Active/désactive le loop guard |
| `CITRI_LOOP_GUARD_THRESHOLD` | `15` | Nombre de requêtes similaires pour déclencher |
| `CITRI_LOOP_GUARD_SIMILARITY` | `0.9` | Seuil de similarité Jaccard (0-1) |

## Fichiers touchés

### Frontend (SvelteKit)
- `frontend/src/lib/LiveView.svelte` — suppression cartes, WIP drops, cold cache overlay, badge loop_guarded
- `frontend/src/lib/RequestsView.svelte` — flocon ❄ si cached=0, row styling, badge loop_guarded
- `frontend/src/routes/+page.svelte` — model dans header badges, lien vers /settings
- `frontend/src/routes/settings/+page.svelte` — NOUVEAU : page settings
- `frontend/src/lib/derive.js` — helpers cold cache, loop_guarded badge

### Backend (Ruby)
- `lib/citri/router.rb` — câblage du loop guard (ingress + egress), settings, projection `loop_guarded` du snapshot
- `lib/citri/router/loop_guard.rb` — NOUVEAU : détecteurs purs `Citri::Router::LoopGuard` (Ingress/Egress)
- `lib/citri/dashboard/server.rb` — writer `settings_persist` persisté les clés loop guard ; `build_router` lit les 3 clés conf
- `lib/citri/dashboard/config.rb` — lecture/écriture nouvelles clés
- `lib/citri/dashboard/rack_support.rb` — `StaticBuild#monitor` : repli `<chemin>.html` pour servir `/monitor/settings`
  (décision 7 : la carte WIP a besoin de savoir si la requête active est froide → `live.cached_tokens` additif dans
  `lib/citri/dashboard/recorder.rb#build_live` = base de prefill, soit les tokens cachés)

## Références canoniques

- `.planning/ROADMAP.md` — Phase 12 (R-51 à R-57)
- `.planning/PROJECT.md` — constraints projet
- `mw00/project-maya` `serve/loop_guard.py` — inspiration loop guard egress
- Phases 4 et HF14 — pattern config serveur + settings API

## Notes Ponytail (skips délibérés)

- Pas de loop guard côté engine — tout au niveau routeur.
- Pas de localStorage pour la config loop guard — serveur only.
- Pas de nouvel endpoint pour loop_guarded — via `/metrics` SSE.
- Pas d'async/SSE pour les settings — pattern synchrone existant.
- Pas de rollback/health-check pour le loop guard — upgrade ultérieur si besoin.
