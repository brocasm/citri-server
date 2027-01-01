# Backlog hotfixes Phase 5 — exécution SÉRIELLE (mono-slot combo-coding-local)

Règle PO (2026-12-24) : **un seul enfant coding-local à la fois** ; toute demande = tâche dans ce backlog (ou micro-phase), jamais de dispatch parallèle. Ordre ci-dessous à suivre strictement, un enfant terminé → dispatch du suivant.

## File d'attente (ordre d'exécution)

### HF8 — DaemonBridge timeout 30s → 300s (PRIORITÉ)
- `action_timeout: 30` (control.rb ~809) < boot moteur 40-60s → start après stop répond `start_failed` à 30s alors que le daemon continue et réussit. Masque aussi `engine_exited` (gguf manquant).
- Fix: timeout 30→300s. Symptôme observé PO: page controls, backend `starting` + `start_failed` historique.

### HF10 — CITRI_PORT conf + `--set KEY=VALUE` CLI override
- **Worktree `.agents/worktrees/wt-p5-hotfix10` déjà en cours** (branche `feat/p5-hotfix10`, modifications `test/config_test.rb` en cours au moment du freeze). L'enfant p5-hotfix10-exec a été autorisé à terminer seul (il était seul sur le slot au lancement).
- `CITRI_PORT` clé OPTIONAL (précédence CLI `--port` > conf > défaut 8080) + `--set KEY=VALUE` répétable by-passant toute clé de conf + README.
- Attendu: commit `feat(conf): CITRI_PORT conf key + generic --set KEY=VALUE CLI override`.

### HF11 — Rename `CITRI_BEARER_TOKEN` → `CITRI_API_KEY` + `install.conf` → `server.conf`
- **TRUVE HF11 (abort propre)**: bug latent `parse_options` stocke les flags avec dash (`opts["api-key"]`) mais `install_cmd` lit `opts["api_key"]` → `--api-key TOK` CLI silencieusement ignoré (install générait toujours une clé fraîche). Corriger le lookup (ou normaliser les dashes) + test CLI niveau, sinon le rename embarque un flag mort. Worktree `wt-p5-hotfix11` propre réutilisable (baseline re-confirmée 278/1798).
- Terminologie IA standard. Header `Authorization: Bearer …` inchangé. `CITRI_CONTROL_TOKEN_FILE` reste « token » (socket interne).
- Migration prod au déploiement: `mv install.conf server.conf` + clé renommée dedans (valeur bonsai reportée).

### HF12 — Header badges: alignement droite + parité avec badge carte
- **TRUVE HF12 (abort propre)**: approche RED→GREEN fonctionnelle avant annulation: `phaseBadge()`/`phaseVariant()` ajoutés à derive.js comme source unique, header = copie du badge carte, CSS `.head > .ui-btn { margin-left: auto }`, 85/85 tests JS verts, build OK, Ruby 278/1798. Ne restait que la validation visuelle. Worktree supprimé, branche deleted — rejouer depuis zéro avec cette approche.
- Badge header (stateValue/STATE_VARIANT) ≠ badge carte (phaseBadge, `live.busy ? warning : success`). Doivent être copies (même variante + même texte).
- Badges header non poussés à droite: `.head` flex sans justify-content, Theme button sans `margin-left: auto`.

### HF13 — Page login SvelteKit au design system
- **TRUVE HF13 (abort propre)**: exploration faite avant annulation — cartographie session.rb login_form L126-138, tests router_session L144+, pattern tests node --test frontend, app.css palette Blueprint Signal. Rien appliqué. Worktree supprimé.
- Remplacer le HTML brut de `session.rb#login_form` par une page Svelte: `frontend/src/routes/login/+page.svelte`, form POST `/dashboard/login`, dark theme par défaut, layout minimal, accessible.
- DaisyUI 5 ou Tailwind natif cohérent (arbitrage enfant, documenter). POST backend inchangé (pas de breaking change).

### HF14 — Settings: busy_strict + auto_switch (mémoire + persistance)
- **TRUVE HF14 (abort propre)**: worktree vierge supprimé, rien appliqué.
- Page Controls: toggles `CITRI_BUSY_STRICT` + `CITRI_AUTO_SWITCH`. Changement à chaud (endpoint `/control/settings` GET/PUT, état mutable runtime) + sauvegarde dans le fichier conf.

### HF21 — Cookbook installation multi-distro (fedora/ubuntu/alpine) + mock engine
- **Demande PO**: cookbook testant le flux d'installation citri-server sur d'autres containers Linux (fedora, ubuntu, alpine) + adapter scripts selon distribution. Avec mock engine/serveur d'inférence pour simuler le passage.
- **Base**: cookbook actuel `.planning/phases/05-routeur-unifie/05-CONTAINER-COOKBOOK.md` (ruby:3.4 + archlinux:base, séquence prouvée).
- **Points à creuser**:
  - Fedora/Ubuntu: images avec ruby préinstallé (`ruby:3.3`/`ruby:3.4` sont debian-based = proche ubuntu; fedora = `fedora` + `dnf install ruby`). Différences gem native extensions (gcc/make presence).
  - Alpine: `apk add ruby` — musl vs glibc, extensions natives (nokogiri etc. si dépendances), user-local gem path.
  - Mock engine: faux backend OpenAI (rack simple ou script ruby) qui répond /v1/models + /v1/chat/completions + /metrics — pour valider le flux complet sans GPU ni vrai moteur.
  - systemd: pas de systemd dans containers — garder test render par grep + test serve manuel.
- **Attendu**: cookbook étendu avec matrice d'images (ruby:3.3, ruby:3.4, fedora, ubuntu, alpine), script mock engine, adaptation scripts selon distro, validation par run réel de chaque image.

### HF19 — Stats: abréviations Mio/Kio/Bio/Tio partout
- **Demande PO** (screenshot Cumulative Tokens): les chiffres des statistiques doivent être en Mio/Kio/Bio/Tio, pas en pleins chiffres.
- **État actuel**: `fmtCount` existe (M/K) mais `prefilled`/`cached`/`decoded` utilisent `fmtInt` (pleins chiffres). `total` utilise déjà `fmtCount`.
- **Fix**: utiliser `fmtCount` partout (ou nouveau formateur avec Mio/Kio/Bio/Tio) pour prefilled, cached, decoded, et autres stats.
- **Attendu**: commit atomique `fix(ui): stats abbreviations Mio/Kio/Bio/Tio`.

### HF18 — WIP panel: rename pieces→tokens + phase color citron
- **Demande PO** (screenshot): (1) label decode dit "pieces" au lieu de "tokens" (LiveView L160); (2) couleur citron n'a pas de différence visible entre thinking et writing.
- **Cause**:
  1. `suffix={` pieces / ${EM_DASH}`}` → devrait être "tokens".
  2. `phaseColor` mappe thinking→warning, writing→success, mais Citron utilise `--citron-juice: var(--juice)` (jaune #FFD447) et `--citron-juice-dark: var(--warning)` hardcodé — la phaseColor n'est pas appliquée visuellement.
- **Fix**:
  1. Renommer "pieces" en "tokens" dans le suffix decode.
  2. Appliquer phaseColor au Citron (juice/peel) ou ajouter des couleurs distinctes par phase.
- **Attendu**: commit atomique `fix(ui): WIP panel pieces→tokens and phase color distinction`.

### HF17 — Queue/pending requests tracking (routeur ou upstream)
- **Demande PO** (screenshot live): afficher le nombre de requêtes en attente dans la queue sur la page Live.
- **État actuel**: citri ne tracke qu'un' requête active (`@active`, state idle/decode). Pas de queue/pending exposé.
- **Options**:
  1. **Côté routeur**: compter les requêtes reçues mais non commencées (file d'attente avant le premier observe). Ajouter `pending` au snapshot.
  2. **Upstream citri-core**: demander une issue pour exposer `queue_length` ou `pending_requests`.
- **Attendu**: investigation + proposition (routeur ou issue), puis implémentation si validée PO.

### HF16 — Refacto dashboard Live (impeccable + ui-ux-pro-max)
- **Demande PO** (screenshot): cartes multi-valeurs chargées (mean/last/p95), ajouter RAM dashboard (2e process).
- **Skill**: impeccable v4.10.0 + ui-ux-pro-max (chargés, lecture seule faite).
- **Attendu**: rapport critique + propositions layout/code/screenshots (pas de commit, validation PO).

### HF15 — Page controls: IP/port + requêtes totales + uptime par engine
- Pour chaque backend afficher: adresse IP locale (127.0.0.1), port utilisé (le port réservé du child), requêtes totales traitées, uptime.
- Backend: `supervisor.status` expose déjà pid/port/state; ajouter uptime (start time) + compteur requêtes par backend (recorder ou supervisor). Extension du payload `/control/status` backends[].

### HF-LOGIN-FIX — Router L56 intercepte /dashboard/login (bug bloquant PO, URGENT)
- **Bug confirmé container e2e** : `lib/citri/router.rb` L56 `return not_implemented if path == '/dashboard/login' || path == '/dashboard/logout'` tue la Session.
- Avec token : Session renvoie Array → L54 catch → L56 mort. **Token vide** (dev/test) : Session nil → L56 → **501 Unsupported method ('POST')** = erreur vue par PO.
- HF13 a ajouté `login_response` Session sans voir que L56 bloquait la route.
- **Fix** : supprimer L56, la Session owns la route. Tests GET/POST container.
- **Dispatché** : `hf-login-fix-exec` (arrêt pour mono-slot, à rejouer après T4). Cartographie conservée.

### HF22 — PWA + service worker (SvelteKit statique)
- **Demande PO** (2026-12-25) : PWA avec service worker pour l'app SvelteKit build statique — possible ?
- **Réponse PM** : oui — SvelteKit adapter-static + option `serviceWorker` (ou `vite-plugin-pwa`). Shell applicatif cacheable (offline/réseau lent), données live restent serveur (SSE/metrics).
- **Points à creuser** :
  - Scope du cache : shell statique (JS/CSS/HTML) seulement, PAS les données live (SSE + /metrics doivent rester fraîche).
  - Manifest PWA (nom, icônes, theme-color dark par défaut) + installabilité.
  - Stratégie cache : cache-first pour les assets hashés, network-first pour /monitor HTML.
  - Monorepo : le build est copié dans `lib/citri/dashboard/build/` — le SW doit être émis par le build SvelteKit et copié avec.
- **Attendu** : investigation (options SvelteKit vs vite-plugin-pwa) + implémentation si validée PO. Tâche non planifiée (backlog, à dispatcher en série après T10).

### HF23 — Rotation des logs engine (`engine-*.log`)
- **Constat** (2026-12-26, incident muse switch) : le supervisor ouvre `CITRI_DIR/logs/engine-<backend>.log` en append sans limite — `engine-muse.log` 31 Mo / 381 k lignes, `engine-qwen4.log` 22 Mo. Chaque boot moteur redump le loader GGUF complet (~10 k lignes de tokens). Disque cachyos-ia à 98 % (55 Go libres sur 1,9 To) — pas urgent, mais croissance non bornée.
- **Pistes** :
  - Rotation au spawn : `log_io` lambda renomme l'ancien `.log` en `.log.1` (ou `.log.<ts>`) avant d'ouvrir le nouveau, garde N=2 rotations, supprime au-delà.
  - Ou copytruncate périodique côté systemd-tmpfiles/logrotate (mais logrotate enverrait SIGHUP au ruby : à éviter).
  - Alternative gem: `logger-rotate` — non, stdlib `Logger` avec `shift_age`/`shift_size` suffit (rung 3-4 : `Logger.new(path, 5, 10*1024**2)`).
- **Attendu** : rotation native dans `production_supervisor#log_io` (rung stdlib, zéro dépendance) + test (fakes : fichier ouvert, renommé, purgé). À dispatcher en série après HF22.

### HF24 — Tab controls: CTA switch par backend manquant + backends découverts dynamiquement (2 au lieu de 3)
- **Demande PO** (2026-12-28, après la maj): (1) le bouton CTA de switch dans les tab controls qui remplace la selectbox a disparu — on avait défini un CTA par backend; (2) depuis la maj, le switch n'affiche que 2 backends au lieu des 3 découverts dynamiquement.
- **Symptôme observé**: page controls/tab controls, selectbox de switch sans CTA par backend, liste de backends tronquée (2/3).
- **À investiguer**: la découverte dynamique des backends (config/supervisor) ne remonte plus le 3e backend (filtre ready? détection cassée par la maj ?) ; le CTA par backend défini précédemment a été remplacé/perdu dans le composant tab controls.
- **Attendu**: investigation (quelle maj a touché le composant + la découverte), puis restauration du CTA par backend et des 3 backends découverts. Tâche backlog, à dispatcher en série après HF23.

### HF25 — Restants phantom-requests : engine_lost Recorder + log rejets 400 + corrélation relay_metrics/completions
- **Demande PO** (2026-12-28): traiter les 3 points restants du debug `phantom-requests-count-mismatch` (rapport `.planning/debug/phantom-requests-count-mismatch.md`, `Recommended fix scope` #2-4), puis ship.
- **(2) Persistance/centralisation du Recorder** : ne plus effacer silencieusement l'état en cours ; émettre une entrée `finish: 'engine_lost'` visible au redémarrage (reprise session `ora-prefill-stuck` #1). Côté dashboard (`lib/citri/dashboard/recorder.rb`, middleware/publisher, server.rb) ; pas de persistance disque (état en mémoire du Recorder enfant, mort avec le processus).
- **(3) Log des rejets** : logger les 400 `ArgumentError` (prompt trop long / validation) dans `citri-core` `lib/citri/open_ai.rb:174-177` (aujourd'hui invisible des deux côtés ; `raise ArgumentError` `:226-227` se lève AVANT `generate`/`SLOT`).
- **(4) Corrélation requêtes/backend** : signaler explicitement quand le moteur qui sert `/metrics` (`relay_metrics`, router.rb:595) n'est pas celui qui sert `/v1/chat/completions` (`completions`, router.rb:376). Côté dashboard `lib/citri/router.rb`.
- **Point (1) `queued` par backend** : déjà partiellement en place (HF17, carte Queued, issue upstream `queued` sur `/slots` rédigée `.planning/upstream-queue-issue.md`, non publiée — gate PO). Ne pas dupliquer.
- **Statut (2026-12-28)** : LIVRÉ. (2) + (4) mergés dans `dev` (merge `48d9f5e`), puis livrés sur `main` via PR Gitea #21 (merge `64de9e9`, CI run 1707 verte). (3) livré en citri-core `1b5562f` + PR upstream kazuho/citri#16 ouverte. Branche `delivery/pr-hf25` supprimée.

### HF27 — Impeccable re-critique post-merge (P1/P2 restants, score 30/40)
- **Source** : re-critique impeccable 2027-01-01 sur `dev` `67dc6f4` (A design + B détecteur). Score 29→30/40, spécificité 8→9/10. Les 4 constats P1/P2 initiaux sont résolus (Memory fusionnée, confirm partagé, WIP idle, bannière stale). Restants ci-dessous, à dispatcher en série (mono-slot).
- **P1-1 — Bannière stale/offline rendue sous le voile `dimmed` qu'elle annonce** (`frontend/src/routes/+page.svelte`) : `<div class={dimmed ? 'dimmed' : ''}>` enveloppe les Tabs, donc `LiveView` et sa `.status-banner` → l'alerte la plus urgente est à 0.7 d'opacité. *Fix* : sortir la bannière transport du périmètre dimmé (au-dessus des Tabs), ou exclure `.status-banner` du dimming. *Commande* : `/impeccable:fix hierarchy`.
- **P2-1 — `.kpi-primary` rail left 4px non documenté, tension doctrine rails** (`frontend/src/app.css` vs `DESIGN.md` §Elevation/§189) : les cards doivent avoir un top rail 2px `--info` ; un left rail 4px sur une KPI est un 4e usage du rail gauche non sanctionné (« info = cette carte est importante » = idiome sans définition). *Fix* : documenter « rail 4px info = KPI premier rang (santé moteur) » dans DESIGN.md, OU retirer le rail et marquer la hiérarchie via `.value.main`. Recommandation PM : documenter (code déjà là, rendu cohérent). *Commande* : `/impeccable:polish` (DESIGN.md + app.css).
- **P2-2 — Âge de la bannière stale figé** (`frontend/src/lib/LiveView.svelte`) : `ageSec` dérive de `Date.now()` sans horloge active ; sous stale aucun snapshot n'arrive et le ticker ne tourne que quand `live.busy` → « last reading 12s ago » éternellement faux (mensonge d'instrument). *Fix* : réutiliser le pattern du ticker existant (ancre `updatedAt` + horloge locale active quand `status !== 'live'`), ou âge vivant 1 Hz. *Commande* : `/impeccable:fix feedback`.
- **P2-3 — « Dismiss » ne dismiss pas** (`frontend/src/lib/ControlsView.svelte`) : `dismissError()` appelle `controls.refresh()` (retry) ; le libellé promet une suppression → en échec persistant, impasse sans issue. *Fix* : renommer « Retry », ou Retry + vrai Dismiss local (efface l'affichage jusqu'au prochain changement). *Commande* : `/impeccable:copy`.
- **P3 (regroupé, polish léger)** : % carte Memory ambigu (`ram.percent` nu → « 63.5% free ») ; focus confirm atterrit sur le bouton destructeur (Enter coupe les requêtes) ; pas de restauration du focus à l'annulation (Esc/Cancel → body) ; tabs-picker Backends sans `tabpanel` (radiogroup plus honnête) ; `idleLine` param `ageSec` jamais passé (code mort) + StatsView omet `engine_lost` là où LiveView le compte ; cibles tactiles `.ui-btn` min 24px (< 44pt).
- **Attendu** : un enfant par constat (ou un enfant « polish re-critique » couvrant P1-1 + P2-1 + P2-2 + P2-3), TDD RED→GREEN, commits atomiques, respect DESIGN.md ; merge `dev` par le PM à chaque livraison ; push/PR/merge = gates PO.

### HF26 — 6 failures préexistantes sur dev : 4 SseTest + 2 ServerInstallerTest
- **Constat** (2026-12-30, gate du hotfix WIP queue) : la suite Ruby sur `dev` intacte échoue sur 6 tests — 4 `SseTest` (keepalive/body-exit, timing) + 2 `ServerInstallerTest` (regex chemins systemd/OpenRC). Baseline mesurée : 516 runs / 2972 assertions / 6 failures. Non causés par le hotfix WIP (identiques avant/après). **Statut (2026-12-30)** : toujours ouvertes — les 6 failures persistent sur `main` après la livraison PR #25 (gate CI vert = les 6 sont considérées préexistantes/acceptées par la CI ; à trier quand même).
- **À investiguer** : SseTest — le keepalive 15 s et la sortie du body en test sont-ils instables (timing) ou un vrai régression du publisher ? ServerInstallerTest — les regex de chemins systemd/OpenRC ne matchent plus la layout actuelle ?
- **Attendu** : diagnostic (gsd-debug) puis fix ou exclusion documentée ; à dispatcher en série (mono-slot).

### HF28 — Gitea #19 : Dashboard KPI VRAM (réouvert 2027-01-01)
- **Source** : item ouvert `Grevire/citri-server` #19 (PO, 2026-12-28) — « Ajouter l'utilisation de la VRAM ». Clôturé puis réouvert sur demande PO (2027-01-01) : la feature n'est pas faite.
- **Constat (vérifié 2027-01-01)** : le probe VRAM de production existe (`c3cd632`, gate VRAM supervisor `server.rb:975-993`, sysfs `mem_info_vram_used`) mais n'est PAS exposé dans le snapshot `/monitor` ni affiché en KPI frontend (zéro référence `vram` côté `frontend/` et `recorder.rb`).
- **Demande** : KPI VRAM sur le dashboard (utilisation VRAM).
- **À faire** : exposer la donnée VRAM dans le snapshot `/monitor` (recorder/server) puis carte KPI frontend.
- **Attendu** : gsd-quick (exposition snapshot + carte KPI) ; TDD RED→GREEN ; à dispatcher en série (mono-slot).

### HF29 — Gitea #20 : modal/popover répartition RAM/VRAM au clic des KPI
- **Source** : item ouvert `Grevire/citri-server` #20 (PO, 2026-12-28) — au clic des KPI RAM engine et VRAM, afficher en modal ou popover la répartition respectée : Moteur / model / KV Cache / Cache conversation / etc. « Si possible sinon abandonner l'issue » ; mode ponytail, purement cosmétique, pas de sur-ingénierie.
- **À investiguer** : la granularité Moteur/model/KV Cache/Cache conversation existe-t-elle dans les données engine actuelles ? Si oui → popover frontend uniquement ; si non → évaluer citri-core/backend en mode ponytail, sinon abandonner (décision PO).
- **Attendu** : investigation donnée d'abord, puis gsd-quick frontend (popover) ou abandon documenté ; à dispatcher en série après HF28.

### HF30 — Gitea #27 : bug auto-update — logs et résilience
- **Source** : item ouvert `Grevire/citri-server` #27 (PO, 2026-12-31) — logs auto-update trop maigres : on voit `installing/fetching/verifying` mais pas QUOI on vérifie (SHA vérifié mais pas la version actuelle, ni si le SHA diffère ; réinstalle même si identique). Le message d'erreur ne dit pas quel élément est en échec. Si les autres éléments ont réussi, le restart peut quand même se faire pour les éléments à jour.
- **À investiguer** : flux auto-update (`lib/citri` update/autoup logger) — logging par étape avec cible (version actuelle vs cible, SHA attendu vs obtenu), message d'erreur nommant l'élément en échec, politique de restart partiel.
- **Attendu** : gsd-debug d'abord (comportement observé en prod : « Phase: Failed · 1m 2s »), puis fix gsd-quick ; à dispatcher en série.

## Arbitrages PO 2026-12-24 (voir 06-PLAN.md pour le détail)

- HF14: implémenter auto-switch (~20 lignes) — pas de toggle fantôme.
- HF15: compteur = requêtes routées vers ce backend (~5 lignes).
- HF16: carte RAM Dashboard+Router combined (VmRSS process serveur — donnée existe).
- HF19: abréviations partout sauf contexte.
- HF17: compteur routeur + issue upstream.

## Procédure de dispatch (rappel)
1. Vérifier qu'aucun enfant `combo-coding-local` n'est `running` (`list_agents`).
2. Dispatcher UN enfant avec le prompt du backlog.
3. À la livraison: vérifier RED, gate Docker (baseline 278/1798 + nouveaux tests), merge dev, push, nettoyer le worktree.
4. Dispatcher le suivant.

## Règles permanentes (doctrine PO)
- Monotâche: jamais 2 enfants coding-local en parallèle.
- Toute nouvelle demande PO → ajouter au backlog ici (pas de dispatch immédiat).