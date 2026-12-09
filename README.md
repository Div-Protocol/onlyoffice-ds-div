# onlyoffice-ds-div

Image ONLYOFFICE Document Server 10.0.0.1 de DIV Protocol pour l'**édition chiffrée de bout en bout dans le navigateur**.

En mode chiffré, le serveur de documents ne reçoit du contenu que sous forme de modifications `ENCRYPTED;…` et d'un fichier
scellé par la page hôte (enveloppe `DIVENC02` du Drive). Les clés et la cryptographie sont dans la page qui intègre l'éditeur (l'hôte crypto du Drive, hors de ce dépôt).
Le pont sdkjs ajouté ici ne contient ni clé ni code cryptographique : il transmet les demandes de sdkjs à la page par `postMessage`.
Ce que cela protège, et ce que cela ne protège pas, est détaillé dans « Modèle de menace et limites ».

Ce dépôt ne contient que du code sous AGPL-3.0 (patchs de sdkjs, build, config). L'hôte crypto du Drive n'en fait pas partie.

## Contenu

| Chemin | Rôle |
|---|---|
| `patches/sdkjs/0001-crypto-bridge.patch` | `common/cryptoBridge.js` : implémente `AscCommon.createCryptoProvider` / `CryptoProvider` par `postMessage` vers `hostOrigin` |
| `patches/sdkjs/0002-encryption-worker-batch.patch` | déchiffrements groupés dans l'`EncryptionWorker` (tient 50 rédacteurs) |
| `patches/sdkjs/0003-encrypt-own-changes-first.patch` | nos chiffrements passent avant les déchiffrements en attente |
| `patches/sdkjs/0004-decrypted-save-chunks.patch` | une sauvegarde distante déchiffrée n'absorbe plus les premiers morceaux de la suivante (sauvegardes > 1,5 Mo) |
| `patches/sdkjs/0005-forcesave-sessions.patch` | toute sauvegarde chiffrée est un forcesave (`/savefile?forcesavetype`, status 6) : la session, ses changements et la clé restent, plus de reconnexion des co-éditeurs ; `openFile` et `buildFile` portent la session (`<documentId>\|<openedAt>`) pour que l'hôte ouvre la base de la session ; sauvegarde périodique `save {auto}` sans blocage de l'éditeur |
| `patches/sdkjs/0006-crypto-export.patch` | « Télécharger sous » et impression en mode chiffré : `cryptoDownloadAs` envoie à l'hôte ce que le DS aurait converti, avec les images et, pour le PDF, les polices chargées par l'éditeur ; l'éditeur attend la réponse de l'hôte ; les URL `blob:` des images sont déclarées au renderer comme `media/<nom>` |
| `patches/server/0001-encrypted-save-refreshes-co-editors.patch` | après une sauvegarde chiffrée, le DS déconnecte les éditeurs chiffrés avec le code « update version » : ils rouvrent sur la nouvelle clé au lieu d'écrire dans la session close |
| `patches/server/0002-reject-save-on-closed-session.patch` | le DS refuse (409) une sauvegarde arrivée sur une session déjà close par une sauvegarde : elle écraserait le fichier plus récent |
| `patches/server/0003-waitauth-sends-openedat.patch` | un éditeur qui a attendu le premier (`waitAuth`) reçoit aussi `openedAt` : le mode chiffré s'en sert pour identifier la session (patch sdkjs 0005) |
| `Dockerfile` | sdkjs v10.0.0.1 (commit vérifié) + patchs, build, minification terser ; image officielle et images Node épinglées par digest, terser et pkg par `package-lock.json` (`build/`) |
| `rootfs/` | entrypoint (purge du cache, `JWT_SECRET` obligatoire), `local-production-linux.json` |
| `test/smoke.sh` | test de fumée de l'image |
| `.github/workflows/build.yml` | build, test et publication sur `ghcr.io/div-protocol/onlyoffice-ds-div` |

## Ce que l'image change par rapport à l'officielle

- `sdkjs/word/sdk-all-min.js` et `sdk-all.js` (+ `.gz`) remplacés par notre build. Seul Word est patché ; cell, slide et visio sont ceux de l'image.
- `server/DocService/docservice` recompilé (pkg, Node 20) depuis server `v10.0.0.169` : l'image officielle 10.0.0.1 est le
  build 10.0.0-169, pas le tag git `v10.0.0.1`, plus ancien, dont la config ne correspond pas. Version et build annoncés
  (10.0.0, 169) sont réécrits comme le fait build_tools, sinon web-apps demande de recharger la page.
- Sauvegarde chiffrée en co-édition : toute sauvegarde chiffrée est un forcesave (patch sdkjs 0005, status 6) ; la
  session, ses changements et la clé restent, les co-éditeurs continuent sans rechargement. `openFile` et `buildFile`
  portent la session (`<documentId>|<openedAt>`, patch server 0003 pour l'éditeur qui a attendu le premier) : un
  éditeur qui rejoint ouvre la base de la session, sur laquelle le DS rejoue les changements. Les patchs server 0001
  (déconnexion 4008 des éditeurs chiffrés après une sauvegarde qui clôt la session) et 0002 (409 sur une session close)
  restent des garde-fous pour un intégrateur qui sauvegarderait sans forcesave.
- L'entrypoint efface le pid et la socket de supervisord : après un `docker restart`, docservice redémarre.
- Polices, thèmes et caches JS (`x2t -create-js-cache`) générés au build : pas de redémarrage de docservice après le démarrage.
- `GENERATE_FONTS=false`, `JWT_ENABLED=true`, `WOPI_ENABLED=false`, `DS_LOG_LEVEL=WARN` par défaut.
- Plugins retirés : pas de marketplace, et `PLUGINS_ENABLED=false` (sinon le DS télécharge au démarrage des plugins non
  épinglés, dont un traducteur qui envoie la sélection à un service externe). `aiSettings.enable` à `false`.
- `autoAssembly` désactivé. Le DS ne saute la sauvegarde automatique que si un participant chiffré est **connecté** ; un minuteur
  qui expire après le départ de tous tenterait d'assembler des changements chiffrés. En mode chiffré, la sauvegarde vient de la page.
- Cache de fichiers expiré en 5 min et purgé à chaque démarrage.
- L'entrypoint refuse de démarrer si `JWT_ENABLED` ne vaut pas `true`, sans `JWT_SECRET`, ou avec un secret de moins de
  32 caractères (alphabet `[A-Za-z0-9+/=._-]`).

## Construire et tester

```sh
docker build --build-arg DIV_REVISION=$(git rev-parse --short HEAD) -t onlyoffice-ds-div:10.0.0.1-div.N .
test/smoke.sh onlyoffice-ds-div:10.0.0.1-div.N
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

Sans `encryptionKeys`, l'éditeur est en clair. Avec `encryptionKeys`, tout problème est une erreur critique, jamais un
repli en clair : `hostOrigin` absent ou invalide (https exigé, http seulement pour localhost), `cryptoMode` autre que 1,
éditeur hors iframe, pas de réponse de l'hôte à `init` sous 30 s.
Le protocole `postMessage` est décrit en tête de `common/cryptoBridge.js` (patch 0001).

En mode chiffré, le pont refuse ce qui donnerait du contenu en clair au DS : images insérées par URL ou collées en HTML
avec des images distantes (commande `imgurls` : le DS irait les télécharger et les stockerait en clair), conversions côté
serveur (téléchargement, impression, publipostage) et messages du chat. L'export passe par l'hôte (requête `downloadAs`).

Export et impression en mode chiffré (Word, patch 0006) :

- `cryptoDownloadAs` reçoit de sdkjs ce que le DS aurait converti, en base64 : l'Editor.bin (`DOCY;…`) pour un format
  bureautique, le flux du renderer pour le PDF et l'impression. Le pont y joint toutes les images du document (comme
  pour `buildFile`) et, pour le PDF, les fichiers de police que l'éditeur a chargés (décodés, par identifiant de
  fichier) : le flux du renderer ne nomme que les polices, x2t dessine le texte avec les fichiers qu'il trouve.
  L'hôte convertit avec x2t WASM dans sa page et télécharge le fichier, ou imprime le PDF depuis une frame cachée.
  L'éditeur reste bloqué jusqu'à la réponse de l'hôte et affiche une erreur de téléchargement (-83) s'il échoue ;
- le renderer écrit une image `blob:` via `g_oDocumentBlobUrls.getImageBase64`, qui laisse une URL inconnue telle
  quelle : le pont y déclare ses URL comme `media/<nom>`, le chemin qu'il écrit pour une URL du DS en clair ;
- seuls « Télécharger sous » et l'impression passent : tout autre appelant (publipostage) reçoit une erreur ;
- formats produits par l'hôte du Drive (x2t WASM, build CryptPad 9.3.2) : docx, dotx, odt, ott, rtf, PDF et PDF/A.
  Refusés : HTML, EPUB, FB2, images et DOCXF (x2t les produit avec le moteur de rendu du DS, absent du WASM) et TXT
  (ce build écrit l'octet bas de chaque caractère, quel que soit l'encodage demandé, et une sortie UTF-16 vide).
  L'hôte passe la liste des formats qu'il produit dans `encryptionKeys.saveFormats` : le pont la rend à web-apps par
  `api.getSaveFormats()`, et « Télécharger sous » et « Enregistrer une copie » ne proposent que ceux-là. Un format
  demandé quand même par l'API reçoit l'erreur de téléchargement (-83).

Images en mode chiffré (Word) :

- **ouvertes avec le document** : l'hôte les extrait (`openFile`, `media`), l'éditeur les affiche depuis des URL `blob:` ;
- **insérées** (fichier, glisser-déposer, image collée en `data:`) : le pont lit les octets dans l'iframe, l'hôte les
  chiffre (`encryptImage`), le pont les envoie à `POST /upload/<docId>` sous la forme texte
  `ENCRYPTED;<fmt>;<base64 de iv ‖ chiffré>` (format du Desktop). Le DS stocke ce corps tel quel sous
  `media/<hash>.<fmt>` ; la modification de co-édition porte ce nom habituel, l'éditeur affiche un `blob:` du clair ;
- **chez les co-éditeurs** : sdkjs résout le nom en URL du DS (`pathurls`), le pont télécharge le corps, l'hôte le
  déchiffre (`decryptImage`), l'image est affichée depuis un `blob:` ;
- **sauvegarde** : `buildFile` reçoit `media: {<nom>: octets en clair}` pour toutes les images connues du document
  (ouvertes, insérées par soi ou par d'autres, téléchargées et déchiffrées au besoin). Si une image utilisée par le
  document ne peut pas être obtenue, la sauvegarde échoue plutôt que de produire un fichier sans elle.

Formats gardés tels quels : png, jpg, gif, bmp, svg ; tout autre format que le navigateur sait décoder (webp, avif…) est
converti en png dans l'iframe. Pas de correction de l'orientation EXIF (le DS la fait pour les images en clair).
Le corps envoyé est un tiers plus gros que l'image (base64) : au-delà d'environ 19 Mo d'image, le DS répond 413
(`limits_image_size`, 25 Mo). Le chemin d'images du Desktop (`isPasswordCryptoPresent`) reste désactivé : il passe par des
boîtes de dialogue natives et la file de chiffrement des modifications.

Côté intégrateur :

- `editorConfig.encryptionKeys = { cryptoMode: 1, hostOrigin, saveFormats: [<c_oAscFileType>…] }` : `saveFormats` liste
  les formats d'export que la page sait produire (voir Export) ;
- sur `onRequestRefreshFile` (envoyé par le patch server 0001 si une sauvegarde clôt la session), appeler `refreshFile()`
  avec la nouvelle clé : le pont repart d'un état neuf (nouveau provider, file de chiffrement vidée). Détruire puis
  recréer l'éditeur marche aussi ;
- signer `document.permissions.chat: false` dans le jeton de la config (côté backend) : le DS refuse alors tout message
  de chat et n'en relaie aucun, même envoyé directement sur le socket, et web-apps masque le chat. Le refus du pont ne
  couvre que l'API de l'éditeur. Ajouter la permission dans le navigateur après signature ne marche pas : le DS
  refuse la session si les permissions diffèrent du jeton. Désactiver aussi les plugins (`customization.plugins: false`) ;
- le correcteur tourne dans un worker de l'iframe (`spell.wasm`) : seuls les dictionnaires sont téléchargés depuis le
  DS, qui voit donc la langue mais aucun mot. Les commentaires (Word) passent dans les modifications chiffrées ;
- ne jamais mettre de matériel de clé dans `encryptionKeys` : il transite par le DS.

**Le DS n'impose pas le mode chiffré** : un document ouvert sans `encryptionKeys` est édité en clair. C'est le backend
qui garantit que seuls les fichiers E2EE sont routés vers cette instance, et l'instance n'est pas utilisée pour le mode managé.
Seul Word est patché : un tableur ou une présentation ouvert avec `encryptionKeys` est édité **en clair** sans erreur.
Le backend ne doit router ici que des documents Word.

## Modèle de menace et limites

Protégé : un DS honnête mais curieux, ou compromis **passivement** (lecture de la mémoire, du disque, des journaux, du
trafic) ne voit ni le contenu ni les clés. Vérifié par scan du conteneur pendant et après une session (0 trace).

Non protégé, par construction :

- **Le DS sert le JavaScript de l'éditeur.** Un DS modifié (admin, attaquant qui contrôle l'instance ou l'image) peut
  servir un sdkjs qui lit le document affiché et l'exfiltre, ou utiliser l'hôte comme oracle de chiffrement et de
  déchiffrement pour le fichier ouvert. L'intégrité de l'image (build reproductible, épinglage par digest, droits de
  publication) fait donc partie de la sécurité.
- **`api.js` chargé depuis le DS par la page hôte** s'exécute dans l'origine de l'hôte, celle qui détient les clés.
  L'intégrateur doit embarquer sa propre copie relue d'`api.js` plutôt que la charger depuis le DS.
- **Intégrité** : le DS peut rejouer, réordonner ou retenir des modifications chiffrées, et (secret JWT en main) forger un
  callback de sauvegarde. Le backend doit refuser pour un document E2EE tout fichier qui n'est pas une enveloppe chiffrée de l'hôte et tout callback sur
  une clé qui n'est plus la clé courante.
- **Métadonnées** visibles du DS : titre, identifiants et noms des participants, rythme et taille des modifications,
  verrous, curseurs, et pour les images insérées : format, taille (à quelques octets près) et moment de l'insertion.
- **Sauvegarde en co-édition** : le fichier est l'état de l'éditeur qui sauvegarde, une fois sa file de déchiffrement vidée.
  Une modification d'un co-éditeur acceptée par le DS mais pas encore reçue par cet éditeur n'y est pas : elle reste
  dans la session et entre dans la sauvegarde suivante.
- **Changements hors du Drive** : quand le dernier éditeur ferme sans sauvegarder, les changements chiffrés restent dans
  la mémoire du DS (pas de base de données dans cette image) ; un redémarrage de docservice les perd.

## Publication et déploiement

Un tag `v10.0.0.1-div.N` déclenche la CI, qui publie `ghcr.io/div-protocol/onlyoffice-ds-div:10.0.0.1-div.N` et affiche le digest
dans le résumé du job. Déployez toujours par digest.

Exemple minimal :

```sh
docker run -d -p 127.0.0.1:9981:80 -e JWT_SECRET=<secret> ghcr.io/div-protocol/onlyoffice-ds-div:10.0.0.1-div.N@sha256:<digest>
```

Utilisez une instance dédiée au mode chiffré, avec son propre secret JWT. Derrière le reverse proxy, limitez `frame-ancestors` à
l'origine de la page hôte et bloquez `/example` et `/info`. Laissez `/upload` ouvert : les images insérées en mode chiffré
y passent (chiffrées, avec le jeton de session de l'éditeur).

Monter de version OnlyOffice : changer `OO_IMAGE` (digest), `SDKJS_TAG`, `SDKJS_COMMIT`, `SERVER_TAG` et `SERVER_COMMIT`, vérifier que les patchs s'appliquent,
relancer le test de fumée et les tests navigateur de bout en bout.

## Licence

AGPL-3.0 (`LICENSE`), comme sdkjs. Les modifications sont entièrement contenues dans `patches/`.
