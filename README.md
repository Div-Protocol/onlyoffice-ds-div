# onlyoffice-ds-div

Image ONLYOFFICE Document Server 10.0.0.1 de DIV Protocol pour l'**édition chiffrée de bout en bout dans le navigateur**.

Le serveur de documents ne fait que relayer des modifications `ENCRYPTED;…` et recevoir un fichier scellé `DIVENC01`.
Les clés et la cryptographie sont dans la page qui intègre l'éditeur (l'hôte crypto du Drive, hors de ce dépôt).
Le pont sdkjs ajouté ici ne contient ni clé ni code cryptographique : il transmet les demandes de sdkjs à la page par `postMessage`.

Ce dépôt ne contient que du code sous AGPL-3.0 (patchs de sdkjs, build, config). L'hôte crypto du Drive n'en fait pas partie.

## Contenu

| Chemin | Rôle |
|---|---|
| `patches/sdkjs/0001-crypto-bridge.patch` | `common/cryptoBridge.js` : implémente `AscCommon.createCryptoProvider` / `CryptoProvider` par `postMessage` vers `hostOrigin` |
| `patches/sdkjs/0002-encryption-worker-batch.patch` | déchiffrements groupés dans l'`EncryptionWorker` (tient 50 rédacteurs) |
| `patches/sdkjs/0003-encrypt-own-changes-first.patch` | nos chiffrements passent avant les déchiffrements en attente |
| `patches/server/0001-encrypted-save-refreshes-co-editors.patch` | après une sauvegarde chiffrée, le DS déconnecte les éditeurs chiffrés avec le code « update version » : ils rouvrent sur la nouvelle clé au lieu d'écrire dans la session close |
| `Dockerfile` | sdkjs v10.0.0.1 (commit vérifié) + patchs, build, minification terser, image officielle épinglée par digest |
| `rootfs/` | entrypoint (purge du cache, `JWT_SECRET` obligatoire), `local-production-linux.json` |
| `test/smoke.sh` | test de fumée de l'image |
| `.github/workflows/build.yml` | build, test et publication sur `ghcr.io/div-protocol/onlyoffice-ds-div` |

## Ce que l'image change par rapport à l'officielle

- `sdkjs/word/sdk-all-min.js` et `sdk-all.js` (+ `.gz`) remplacés par notre build. Seul Word est patché ; cell, slide et visio sont ceux de l'image.
- `server/DocService/docservice` recompilé (pkg, Node 20) depuis server `v10.0.0.169` : l'image officielle 10.0.0.1 est le
  build 10.0.0-169, pas le tag git `v10.0.0.1`, plus ancien, dont la config ne correspond pas. Version et build annoncés
  (10.0.0, 169) sont réécrits comme le fait build_tools, sinon web-apps demande de recharger la page.
- Sauvegarde chiffrée en co-édition : sans le patch server, le DS clôt la session (changements effacés, nouvelle clé côté
  intégrateur) sans prévenir les autres éditeurs, qui continuent sur l'ancienne clé ; leur sauvegarde suivante écrase le
  fichier plus récent. Avec le patch, ils sont déconnectés avec le code 4008 et sdkjs déclenche `onRequestRefreshFile`.
  Ce qu'un éditeur tape entre la sauvegarde d'un autre et sa propre réouverture est perdu.
- Polices, thèmes et caches JS (`x2t -create-js-cache`) générés au build : pas de redémarrage de docservice après le démarrage.
- `GENERATE_FONTS=false`, `JWT_ENABLED=true`, `WOPI_ENABLED=false`, `DS_LOG_LEVEL=WARN` par défaut.
- `autoAssembly` désactivé. Le DS ne saute la sauvegarde automatique que si un participant chiffré est **connecté** ; un minuteur
  qui expire après le départ de tous tenterait d'assembler des changements chiffrés. En mode chiffré, la sauvegarde vient de la page.
- Cache de fichiers expiré en 5 min et purgé à chaque démarrage.
- L'entrypoint refuse de démarrer sans `JWT_SECRET`.

## Construire et tester

```sh
docker build --build-arg DIV_REVISION=$(git rev-parse --short HEAD) -t onlyoffice-ds-div:10.0.0.1-div.2 .
test/smoke.sh onlyoffice-ds-div:10.0.0.1-div.2
```

Le build demande environ 3 Go de RAM (terser sur `sdk-all.js`).

Tailles servies au navigateur (Word) :

| | Officielle 10.0.0.1 | Concaténation seule | Cette image (terser) |
|---|---|---|---|
| `sdk-all-min.js` | 1,31 Mo | 3,53 Mo (651 Ko gz) | 1,96 Mo (421 Ko gz) |
| `sdk-all.js` | 9,35 Mo | 29,6 Mo (4,9 Mo gz) | 14,0 Mo (2,9 Mo gz) |

## Activer le mode chiffré

Côté intégrateur, dans la config de l'éditeur :

```js
editorConfig.encryptionKeys = { cryptoMode: 1, hostOrigin: "https://drive.example.com" };
```

Sans `hostOrigin`, ou si l'éditeur n'est pas dans une iframe, le pont n'est pas créé et l'éditeur reste en clair.
Le protocole `postMessage` est décrit en tête de `common/cryptoBridge.js` (patch 0001).

**Le DS n'impose pas le mode chiffré** : un document ouvert sans `encryptionKeys` est édité en clair. C'est le backend
qui garantit que seuls les fichiers E2EE sont routés vers cette instance, et l'instance n'est pas utilisée pour le mode managé.

## Publication et déploiement

Un tag `v10.0.0.1-div.N` déclenche la CI, qui publie `ghcr.io/div-protocol/onlyoffice-ds-div:10.0.0.1-div.N` et affiche le digest
dans le résumé du job. Déployez toujours par digest.

Exemple minimal :

```sh
docker run -d -p 127.0.0.1:9981:80 -e JWT_SECRET=<secret> ghcr.io/div-protocol/onlyoffice-ds-div:10.0.0.1-div.N@sha256:<digest>
```

Utilisez une instance dédiée au mode chiffré, avec son propre secret JWT. Derrière le reverse proxy, limitez `frame-ancestors` à
l'origine de la page hôte et bloquez `/example` et `/info`.

Monter de version OnlyOffice : changer `OO_IMAGE` (digest), `SDKJS_TAG` et `SDKJS_COMMIT`, vérifier que les patchs s'appliquent,
relancer le test de fumée et les tests navigateur de bout en bout.

## Licence

AGPL-3.0 (`LICENSE`), comme sdkjs. Les modifications sont entièrement contenues dans `patches/`.
