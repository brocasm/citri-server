---
title: B8 (ex HF30, Gitea #27) — Auto-update : logs, erreurs et résilience partielle
date: 2027-01-01
mode: diagnose-only
status: diagnosed
sources:
  - https://gitea.grevire.dev/Grevire/citri-server/issues/27
  - .planning/ROADMAP.md §B8 (l.478-485)
  - .planning/ROADMAP.md §Phase 11 (l.259-286), commit 8b16a50
  - .planning/notes/AUTOU-UPDATE-BRAINSTORM.md
---

# Diagnostic — B8 : bug du système d'auto-update

**Périmètre** : diagnostic uniquement (aucune modification de code de production).
**Constat global** : la Phase 11 (`8b16a50`, R-48) a bien rendu les étapes visibles et
durables, mais le journal affiché dans le dashboard **ne porte pas le nom du gem**,
ne compare jamais la version/SHA locale à la cible, **réinstalle à l'identique**,
**nomme le code d'échec sans nommer l'élément**, et **annule tout restart** dès qu'un
seul gem échoue — alors que 3 gems venaient d'être installés.

---

## 1. Symptômes exacts (Gitea #27, 2026-12-31)

Journal copié depuis le dashboard dans l'issue #27 :

```text
Phase: Failed · 1m 2s

16:42:55 Installing
16:42:55 Fetching
16:42:55 Verifying — 0.1.14 sha=59f762e66539
16:42:55 Installing — 0.1.14
16:42:56 Ready — 0.1.14
16:42:56 Fetching
16:42:57 Verifying — 0.2.6 sha=89b83e9799c1
16:42:57 Installing — 0.2.6
16:42:57 Ready — 0.2.6
16:42:57 Fetching
16:42:57 Verifying — 0.5.8 sha=a4537e7665e9
16:42:57 Installing — 0.5.8
16:46:19 Ready — 0.5.8
16:46:19 Fetching
16:46:19 Failed — metadata_failed
16:46:19 Failed — metadata_failed
```

Lecture précise de ce journal (16 entrées = 1 `installing` initial + 14 `on_step`
+ 1 `failed` ajouté à la fermeture) :

- 3 gems installés avec succès : `0.1.14` (≈ citri-server), `0.2.6` (≈ citri/core),
  `0.5.8` (≈ engine MuseGlimmer, ~3m22s d'installation de 16:42:57 à 16:46:19).
- Le 4ᵉ gem échoue immédiatement au `Fetching` (~16:46:19) avec `metadata_failed`,
  **deux fois de suite**, sans nom de gem, sans version, sans raison HTTP.
- `Phase: Failed · 1m 2s` : ce n'est **pas** la durée de l'update (≈3m24s), mais le
  temps écoulé **depuis** le passage en phase `failed`
  (`server.rb:395` `phase_elapsed = Time.now.to_i - state[:phase_since]`,
  `server.rb:369` `phase_since = now` dans `close_update_state(ok: false)`). La
  capture a été prise ~62 s après 16:46:19. Le libellé « Phase: Failed » induit
  donc l'OP en erreur sur la durée réelle.

Demandes du PO (issue #27) :
1. Afficher **ce qui est contrôlé** à chaque étape : version actuelle, version cible,
   et si le SHA est identique ou non ; ne pas réinstaller si identique.
2. Le message d'erreur doit **nommer l'élément en échec**.
3. Si d'autres éléments ont réussi, **restart quand même** pour activer ceux qui ont
   réussi (politique de restart partiel).
4. Observation « Phase: Failed · 1m 2s » avec log tronqué à 16:42:55 (voir §6 :
   non reproductible tel quel sans les journaux journald de prod).

---

## 2. Cartographie du flux

| Étape | Fichier / lignes | Comportement actuel |
|---|---|---|
| Entrée HTTP `POST /control` `action=update` | `lib/citri/dashboard/server.rb:291-330` (`run_update`) | `ActionGuard.call(UPDATE_TIMEOUT=3860, nil)`, `on_step -> note_update_step`, `(@updater \|\| Updater.new(logger: @logger)).update` |
| Journal mémoire + miroir journald | `server.rb:335-358` (`reset_update_state`, `note_update_step`) | `@update_state[:journal]` stocke `{ts, step, detail}` **sans `gem`**, `detail` tronqué à 64 car. ; `logger_puts("update gem=#{gem} step=#{step} detail=#{detail}")` |
| Fermeture d'état | `server.rb:360-383` (`close_update_state`) | `phase='failed'`, `phase_since=now`, **ajoute une 2ᵉ entrée `failed`** (`detail: code`) ; `log_tail` renseigné **uniquement si `log:` fourni** (cas `install_failed` seul) |
| Exposition status | `server.rb:387-404` (`update_state_payload`) | `phase`, `phase_since`, `phase_elapsed`, `journal`, `log_tail` (failed uniquement) |
| Boucle de mise à jour | `lib/citri/dashboard/updater.rb:57-113` (`update`) | Pour chaque gem de `default_gems` (`BASE_GEMS` + engine gems du catalog) : `fetching(nil)` → `fetch_gem` → `Digest::SHA256.hexdigest(bytes).casecmp?(sha)` → `verifying("#{version} sha=#{sha[0,12]}")` → `installing(version)` → `@install.call(path)` → `ready(version)` / `failed(code)` ; **retour anticipé au 1ᵉʳ échec** avec `{ok: false, installed:, failed: {gem:, code:}}` |
| Récupération metadata + octets | `updater.rb:208-228` (`fetch_gem`), `lib/citri/dashboard/rubygems.rb:31-52` (`RubyGems.get`) | `https://rubygems.org/api/v1/gems/<gem>.json` puis `.../<gem>-<version>.gem` ; `Net::HTTP` 5 s open/read, ≤3 redirections, `RuntimeError "rubygems responded <code>"` ; **toute exception est avalée** et mappe sur `'metadata_failed'` / `'download_failed'` |
| Installation | `updater.rb:136-176` (`gem_install`) | `[RbConfig.ruby, gem_cli, 'install', '--no-document', path]` (argv, pgroup, timeout 900 s, stderr tail ≤2048) ; **aucune vérification de version/sha locale préalable** |
| Décision de restart | `server.rb:303-311`, `server.rb:410-426` (`maybe_restart`), `server.rb:727-731` (`restart_after_update`) | `@restart_pending = true` **uniquement si `result[:ok]`**, puis `on_restart` → `TERM self` → systemd `Restart=always` |
| Rendu UI | `frontend/src/lib/InfoView.svelte:131-146`, `derive.js:76-91` | `Phase: {updatePhaseLabel(phase)} · {fmtUptime(phase_elapsed)}`, puis `{timeLabel(e.ts)} {updateStepLabel(e.step)}{e.detail ? ' — ' + e.detail : ''}`, puis `<pre class="log-tail">` si `phase==='failed' && log_tail` |

**Note de routage** : `lib/citri/router/supervisor.rb:226-238` (`autoup!`) est
l'**autostart des backends** (`CITRI_AUTOUP_BACKENDS`, `server.rb:798-811`), sans lien
avec l'auto-update des gems. Aucun autre chemin d'auto-update n'existe dans le dépôt.

---

## 3. Reproduction isolée (preuves)

Exécuté en lecture seule dans `docker run --rm -v "$PWD:/src:ro" ruby:3.3` :

1. **Reproduction exacte de la forme du journal #27** : `Updater.new` avec
   `http_get`/`install` injectés, 3 gems `0.1.14`/`0.2.6`/`0.5.8` puis 4ᵉ gem levant
   `Net::OpenTimeout` sur la metadata →
   `{ok: false, installed: [3 gems], failed: {gem: "qwen4", code: "metadata_failed"}}`.
   Les 14 `on_step` reproduisent exactement la séquence `Fetching / Verifying — <version> sha=<12> /
   Installing — <version> / Ready — <version>` ×3 + `Fetching / Failed — metadata_failed`,
   soit les 14 lignes de l'issue + `Installing` initial + `Failed` de fermeture = **16 lignes**.
   Le nom du gem (`qwen4`) n'apparaît **que** dans `result[:failed][:gem]` et dans
   `log_outcome` (`update gem=qwen4 version=- outcome=failed code=metadata_failed ...`),
   jamais dans les `detail` transmis au journal UI.
2. **Réinstallation à l'identique** : `gem install --no-document ./citri-tiny-probe-0.0.1.gem`
   exécuté deux fois de suite dans `ruby:3.3` → `Successfully installed` **à chaque fois**
   (exit 0). RubyGems ne fait pas de no-op : avec `Updater#update`, le téléchargement,
   la vérification SHA et le `gem install` (donc la compilation llama.cpp pour les
   engine gems) sont rejoués même quand version + SHA sont inchangés.
3. **Suite existante (baseline verte)** : `test/updater_test.rb` + `test/server_test.rb`
   sous `ruby:3.3` (gems `minitest:5.25.5 rake rack rackup webrick`) →
   **156 runs / 647 assertions / 0 failures / 0 errors**. Les tests verrouillent
   actuellement le comportement « all-or-nothing » (`test_update_failure_reports_update_failed_without_restart`,
   `server_test.rb:996-1016`) et les `detail` de step (`updater_test.rb:209-233`).

---

## 4. Cause racine par symptôme

### S1 — Logs trop maigres : « qu'est-ce qu'on vérifie ? » / version actuelle / SHA identique / réinstallation

**Cause racine : aucun état local (version ni SHA) n'est lu ni comparé ; le journal UI perd le `gem`.**

- `updater.rb:64` : `emit_step(on_step, gem, 'fetching', nil)` — aucune cible.
- `updater.rb:72` : `Digest::SHA256.hexdigest(bytes).casecmp?(sha)` vérifie
  **uniquement l'intégrité du téléchargement** face au SHA de la metadata RubyGems.
  Aucune lecture de `Gem::Specification` / `checksums.yaml.gz` local
  (`Gem.dir/specifications/checksums.yaml.gz`, présent sur une installation RubyGems
  réelle), donc aucune comparaison « SHA local == SHA cible » ni « version locale ==
  version cible ».
- `updater.rb:81` : `verifying` n'affiche que `"#{version} sha=#{sha[0,12]}"` (12 premiers
  hex de la cible) : version actuelle absente, verdict de comparaison absent.
- `updater.rb:85-86` : `installing` + `@install.call(path)` sont inconditionnels.
- `server.rb:345-352` : `note_update_step` ne stocke **pas `gem`** dans
  `@update_state[:journal]` (seul le miroir `stderr` de la ligne 354 l'inclut).
  `InfoView.svelte:138` ne peut donc afficher que `Verifying — 0.2.6 sha=89b83e9799c1`
  sans dire de quel gem il s'agit.
- `server.rb:44` : `UPDATE_JOURNAL_MAX = 20` — avec 5 `on_step` par gem + 1 entrée
  initiale + 1 entrée finale, dès 4 gems réussis les premières entrées sont évincées
  (ring buffer `.last(20)`), ce qui tronque aussi le journal UI.

### S2 — « Le message d'erreur ne définit pas quel élément est en échec »

**Cause racine : le nom du gem est bien présent côté HTTP/log de service, mais
totalement absent du journal UI et de la raison d'échec ; la cause exacte est avalée.**

- Ce qui **nomme déjà** l'élément (Phase 11) :
  - `server.rb:317` : `update failed gem=#{gem} code=#{code} duration_ms=#{duration}` ;
  - `server.rb:319-321` : `audit(..., error: "#{gem}: #{code}")` et
    `error_reply(..., error: "update failed: #{gem} (#{code})")` ;
  - `controls.js:203-205` : le toast affiche `Update failed: <gem> (<code>)` ;
  - `updater.rb:186-193` : `log_outcome("update gem=#{gem} ... outcome=failed code=...")`.
- Ce qui **ne le nomme pas** (ce que le PO voit dans le panneau « Update progress ») :
  - `updater.rb:111` : `emit_step(on_step, current_gem, 'failed', 'metadata_failed')` →
    `note_update_step` enregistre `{step: "failed", detail: "metadata_failed"}` ;
  - `server.rb:370-372` : `close_update_state` ajoute une **seconde** entrée identique
    `{step: "failed", detail: code}` → les deux lignes
    `16:46:19 Failed — metadata_failed` de l'issue, sans gem, sans version, sans URL ;
  - `server.rb:323` (`TimeoutError`) : `close_update_state(ok: false, code: 'timeout')`
    et `error_reply(req, 'timeout')` n'identifient aucun gem ni aucun `installed` ;
  - `server.rb:326-329` (`StandardError` dans `run_update`) : `e.message[0, 200]` sans
    gem contextuel.
- **Perte de la cause** : `rubygems.rb:49` lève `"rubygems responded #{response.code}"`,
  `rubygems.rb:34` peut lever `Net::OpenTimeout` / `OpenSSL` / etc., mais
  `updater.rb:209-213` et `updater.rb:226-227` (`rescue StandardError`) et
  `updater.rb:110-112` ramènent tout à `'metadata_failed'`. `fetch_gem` ne transmet
  ni l'exception ni le code HTTP. Et `close_update_state` ne remplit `log_tail` que
  pour `install_failed` (seul `failed[:log]` existe, `updater.rb:100`), donc pour
  `metadata_failed` le panneau n'affiche **aucun** détail sous les lignes `Failed`.

### S3 — Restart tout-ou-nien alors que des éléments ont réussi

**Cause racine : `run_update` conditionne le restart et la réponse de succès à `result[:ok]`, pas à `installed.any?`.**

- `updater.rb:70,76,91,99` : retour anticipé au premier échec, mais `installed`
  contient les gems déjà installés side by side (ici 3 gems, dont 3m22s de compilation).
- `server.rb:303-311` : `if result.is_a?(Hash) && result[:ok]` → seul cas où
  `@restart_pending = true` et `'restart' => true`. Sinon `server.rb:313-321`
  répond `update_failed` **sans restart**.
- `server.rb:322-325` : sur `ActionGuard::TimedOut`, pareil (aucun restart, aucun
  décompte de `installed`).
- Conséquence : les gems déjà installés restent sur disque mais la version chargée
  par le processus inchangé ne les active pas jusqu'à un redémarrage externe
  fortuit. Le contrat actuel est explicitement testé en `server_test.rb:996-1016`
  (`assert_empty restarts, 'no restart on failure'`).

### S4 — « Phase: Failed · 1m 2s », log tronqué à 16:42:55

**Cause racine multiple, partiellement vérifiable :**

- `1m 2s` est `phase_elapsed` depuis l'entrée en `failed` (`server.rb:395`, `369`),
  pas la durée de l'update — libellé ambigu dans `InfoView.svelte:134`
  (`Phase: Failed · 1m 2s`) ; ce n'est pas un crash à 1m 2s.
- Le panneau s'arrête aux 16 entrées du journal mémoire. Avec `metadata_failed`,
  il n'y a **pas de `log_tail`** (S2), donc aucune ligne d'explication après
  `Failed — metadata_failed`.
- Le miroir durable (`note_update_step`/`log_outcome` → `stderr` → journald,
  `server.rb:354`, `updater.rb:189`) contient `gem=` pour chaque étape et chaque
  outcome : il devrait aller jusqu'à 16:46:19. **Aucun accès aux journaux journald
  de prod depuis cet hôte** (`journalctl -u citri-server` → `-- No entries --`,
  `ssh cachyos` → DNS inconnu) : la troncature à « 16:42:55 » mentionnée par le PO
  n'a pas pu être reproduite ni attribuée (fenêtre `journalctl --since/--until`,
  redémarrage du service, ou autre). À confirmer avec `journalctl -u citri-server
  --since '2026-12-31 16:42:00' --until '2026-12-31 16:47:00'` sur cachyos.
  Le plafond structurel `UPDATE_JOURNAL_MAX = 20` reste un facteur aggravant
  plausible pour une liste de gems plus longue.

---

## 5. Couverture Phase 11 (8b16a50 / R-48) vs gaps restants

**Déjà livré par Phase 11 (vérifié dans le code actuel et l'issue #27) :**
- `note_update_step` → miroir `update gem=… step=… detail=…` (`server.rb:354`) ;
- `Updater` `on_step` avec `verifying "<version> sha=<12>"`, `installing <version>`,
  `ready <version>` (`updater.rb:81,85,104`) ;
- `log_outcome` par gem : `gem`, `version`, `outcome`, `code`, `duration_ms`, `tail`
  (`updater.rb:186-193`) ;
- `run_update` : `update ok … installed=…` / `update failed gem=… code=… duration_ms=…`
  (`server.rb:306,317`) ;
- `update restart requested` + `control restart requested: TERM self` (`server.rb:420,730`),
  version au boot (`server.rb:821,825`), OpenRC respawn, stderr install 200 → 2048 ;
- `controls.js:198-208` : toast surface `error` / `code` du serveur.

**Preuve que #27 est post-Phase 11** : le journal de l'issue contient
`Verifying — 0.1.14 sha=59f762e66539` et `Installing — 0.1.14`, format exact introduit
par `8b16a50`. R-48 ne couvre donc pas les 4 gaps ci-dessus.

**Gaps restants (B8)** :
1. `gem` absent du journal UI ; pas de version actuelle / cible, pas de verdict
   « SHA identique ou différent », pas de court-circuit si identique ;
2. `failed` dupliqué et sans nom de gem ni cause dans le journal UI ; exceptions
   RubyGems aplaties en `metadata_failed`, `log_tail` vide hors `install_failed` ;
3. restart conditionnel à `installed.any?` (politique de restart partiel) ;
4. libellé `Phase: Failed · <elapsed>` ambigu + plafond de journal 20 entrées.

---

## 6. Scope de fix recommandé

**Recommandation : une phase GSD dédiée (pas `gsd-quick`), avec TDD RED → GREEN.**

Justification : 4 comportements distincts et interactifs, dont un changement de
politique de restart (`@restart_pending` sur échec partiel), un changement de
contrat de réponse/audit HTTP, une nouvelle source de vérité locale (version + SHA
installés) et des invariants de sécurité/contrat à préserver (`AUDIT_KEYS`,
`CODES`, pas de token/URL/path dans l'audit ni la réponse, `UPDATE_TIMEOUT`,
`UPDATE_JOURNAL_MAX`, `never raises` de l'`Updater`). Les tests existants verrouillent
explicitement l'ancien contrat all-or-nothing et les `detail` de steps : les réécrire
sans phase risque une régression silencieuse.

Alternative bornée **uniquement si le PO demande un incrément court** : `gsd-quick
--validate` limité à « nommer le gem + cause dans le journal UI et dédupliquer
`failed` » (backend seul, `server.rb` + `updater.rb` + 2 fichiers de tests, aucun
changement de politique de restart ni de contrat HTTP), puis une phase pour
l'égalité SHA/version et le restart partiel.

### Fichiers à toucher (phase complète)

| Fichier | Changement attendu |
|---|---|
| `lib/citri/dashboard/updater.rb` | Lire version locale + SHA local (checksums.yaml.gz) ; comparer version/SHA cible ; loguer `version actuelle -> cible`, `sha=… match/identical/differs` ; court-circuiter `gem_install` si identique (nouveau step `skipped`/`unchanged` ou `ready` avec détail explicite) ; propager la raison RubyGems (`code` + message borné) au lieu de `metadata_failed` opaque ; inclure `gem` dans le `detail` du step `failed` ; retirer l'émission `failed` en doublon si `close_update_state` le garde ; conserver `{installed:, failed:}` |
| `lib/citri/dashboard/rubygems.rb` | Optionnel : exposer une exception typée/portant le code HTTP ( sans URL/chemin dans les messages remontés à l'UI ) pour que `fetch_gem` puisse journaliser la cause |
| `lib/citri/dashboard/server.rb` | `note_update_step` : inclure `gem` dans l'entrée du journal (ou dans `detail` formaté, pour éviter un changement de schéma `/control/status`) ; `close_update_state` : ne pas dupliquer l'entrée `failed`, renseigner un `log_tail`/détail pour les échecs non-install ; `run_update` : déclencher `@restart_pending` et un reply/audit explicite « restart partiel » quand `installed.any?` (y compris sur `timeout` si des gems ont été installés) ; garder `audit` code-only et sans secret |
| `frontend/src/lib/InfoView.svelte` (+ `derive.js` si nouveau step) | Rendre le `gem` / la comparaison de version-SHA et le libellé de phase clair (distinguer « temps depuis l'échec » de « durée de l'update ») ; `UPDATE_STEP_LABELS` si un step `unchanged`/`skipped` est introduit |
| `test/updater_test.rb`, `test/server_test.rb`, `frontend/test/{derive,info-view,controls}.test.js` | TDD RED : journal avec gem + version actuelle/cible + verdict SHA ; pas de `gem_install` quand identique ; échec nommant le gem + cause HTTP ; `installed.any?` → restart partiel ; audit/reply sans fuite ; CODES/UPDATE_PHASES inchangés ou mis à jour en cohérence |

### Invariants à préserver (do-not-break)
- `Updater#update` ne lève jamais ; `emit_step`/`log_outcome` ne lèvent jamais.
- `AUDIT_KEYS` inchangé ; aucun token, URL de téléchargement ou chemin local dans
  l'audit ni la réponse HTTP ; `log_tail` borné et `scrub`é.
- `ActionGuard.call(UPDATE_TIMEOUT, nil)` et `INSTALL_TIMEOUT_S = 900` inchangés.
- `maybe_restart` reste après écriture de la réponse et « fire once ».
- `supervisor.autoup!` (autostart backends) hors périmètre.

### Décision PO à confirmer avant implémentation
- **Politique de restart partiel** : le PO demande déjà le restart si ≥1 gem a réussi ;
  confirmer le statut de la réponse HTTP (ex. `ok: false` + `restart: true` +
  `installed:` + `failed:` vs `ok: true` avec `partial: true`), et le code d'audit
  (`update_failed` avec restart vs nouveau code dans `CODES`).
- **Source du SHA local** : `checksums.yaml.gz` de RubyGems (SHA256 du `.gem`), avec
  fallback « inconnu → installer » si absent ; valider que c'est la référence
  attendue pour « SHA identique ou pas ».

---

## 7. Limites de ce diagnostic

- Pas d'accès aux journaux journald de production (`cachyos`) : la troncature
  « 16:42:55 » et l'identité du 4ᵉ gem ne sont pas prouvées (le 4ᵉ gem est déduit
  de l'ordre `default_gems` et du journal reproduit, pas lu dans un log de prod).
- Le diagnostic est fondé sur le code de `dev` à `316c1fa` (VERSION `0.1.16` dans
  `version.rb`, tags jusqu'à `v0.1.18`) et sur le journal réel publié dans #27,
  qui correspond au format Post-Phase-11 (`8b16a50`).
- Aucun code de production modifié ; aucune suite complète exécutée au-delà de
  `updater_test.rb` + `server_test.rb` (156 runs / 647 assertions, 0 échec).
