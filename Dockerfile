# syntax=docker/dockerfile:1.7
#
# ONLYOFFICE Document Server 10.0.0.1 + sdkjs patché DIV (mode chiffré natif dans le navigateur).
#
# Étape 1 : sdkjs au tag v10.0.0.1 (commit vérifié), patchs de patches/sdkjs, build.py --product word,
#           minification terser (noms de propriétés conservés), précompression gzip.
# Étape 2 : server au tag v10.0.0.169 (commit vérifié), patchs de patches/server, docservice recompilé avec pkg
#           (Node 20, comme le binaire officiel). L'image officielle 10.0.0.1 est le build 10.0.0-169
#           (paquet onlyoffice-documentserver) : le tag git v10.0.0.1 du server est plus ancien et ne lit pas
#           sa config (aiSettings.proxy manquant au démarrage).
# Étape 3 : image officielle épinglée par digest ; on remplace uniquement sdkjs/word/sdk-all{,-min}.js et
#           server/DocService/docservice, on ajoute la config DIV et l'entrypoint (purge du cache), on
#           pré-génère polices et caches JS.
#
# Licence : AGPL-3.0 (voir LICENSE). Les sources des modifications sont les patchs de ce dépôt.

ARG OO_IMAGE=onlyoffice/documentserver:10.0.0.1@sha256:ca17889f10b11141cc6441836aebdd2835cf3e1b49681b2fd6e155c94b7850b3
# Images Node épinglées par digest : elles produisent le JS servi aux navigateurs et le binaire docservice.
ARG NODE_IMAGE=node:22-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb
ARG NODE20_IMAGE=node:20-bookworm-slim@sha256:2cf067cfed83d5ea958367df9f966191a942351a2df77d6f0193e162b5febfc0

FROM ${NODE_IMAGE} AS sdkjs
ARG SDKJS_TAG=v10.0.0.1
ARG SDKJS_COMMIT=e2ab5f1641be8139cecc97de890f4d78e0c004fb
RUN apt-get update \
 && apt-get install -y --no-install-recommends git python3 ca-certificates \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /build
RUN git clone --quiet --depth 1 --branch "${SDKJS_TAG}" https://github.com/ONLYOFFICE/sdkjs.git sdkjs \
 && test "$(git -C sdkjs rev-parse HEAD)" = "${SDKJS_COMMIT}" \
 || { echo "sdkjs ${SDKJS_TAG} ne pointe pas sur ${SDKJS_COMMIT}" >&2; exit 1; }
COPY patches/sdkjs/ /build/patches/
RUN cd sdkjs \
 && for p in /build/patches/*.patch; do git apply --whitespace=nowarn "$p" && echo "patch: $(basename "$p")"; done \
 && python3 build/build.py --product word >/dev/null \
 && grep -q 'createCryptoProvider' deploy/sdkjs/word/sdk-all-min.js
COPY build/package.json build/package-lock.json /build/minify/
RUN cd /build/minify && npm ci --no-audit --no-fund --ignore-scripts
# Pas de mangle des propriétés ni du niveau global : web-apps et le pont appellent sdkjs par noms exportés.
RUN mkdir -p /build/out \
 && for f in sdk-all-min.js sdk-all.js; do \
      node --max-old-space-size=3072 /build/minify/node_modules/.bin/terser \
        "sdkjs/deploy/sdkjs/word/$f" --compress --mangle --ecma 2015 -o "/build/out/$f" \
      && gzip -9k "/build/out/$f"; \
    done \
 && grep -q 'AscCommon.createCryptoProvider=function' /build/out/sdk-all-min.js \
 && chmod 444 /build/out/* \
 && ls -la /build/out

FROM ${NODE20_IMAGE} AS docservice
ARG SERVER_TAG=v10.0.0.169
ARG SERVER_COMMIT=f9a8df6e7c9aa388c0d525965923c803f4cbc071
# pkg 6.19 récupère un Node 20 précompilé (pkg-fetch 3.5) ; à partir de 6.20, pkg-fetch 3.6 n'en publie plus pour Node 20.
# Version et dépendances figées par build/pkg/package-lock.json.
# Version et build annoncés par docservice : build_tools les écrit au build. web-apps compare la version à la
# sienne et demande de recharger la page si elles diffèrent.
ARG OO_BUILD_VERSION=10.0.0
ARG OO_BUILD_NUMBER=169
ARG OO_BUILD_DATE=10/8/2026
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY build/pkg/package.json build/pkg/package-lock.json /build/pkg/
RUN cd /build/pkg && npm ci --no-audit --no-fund --ignore-scripts
RUN git clone --quiet --depth 1 --branch "${SERVER_TAG}" https://github.com/ONLYOFFICE/server.git server \
 && test "$(git -C server rev-parse HEAD)" = "${SERVER_COMMIT}" \
 || { echo "server ${SERVER_TAG} ne pointe pas sur ${SERVER_COMMIT}" >&2; exit 1; }
COPY patches/server/ /build/patches/
RUN cd server \
 && for p in /build/patches/*.patch; do git apply --whitespace=nowarn "$p" && echo "patch: $(basename "$p")"; done \
 && sed -i -e "s|^const buildVersion = '[^']*';|const buildVersion = '${OO_BUILD_VERSION}';|" \
           -e "s|^const buildNumber = [0-9]*;|const buildNumber = ${OO_BUILD_NUMBER};|" Common/sources/commondefines.js \
 && sed -i "s|^const buildDate = '[^']*';|const buildDate = '${OO_BUILD_DATE}';|" Common/sources/license.js \
 && grep -q "buildVersion = '${OO_BUILD_VERSION}'" Common/sources/commondefines.js \
 && grep -q "buildNumber = ${OO_BUILD_NUMBER};" Common/sources/commondefines.js \
 && grep -q "buildDate = '${OO_BUILD_DATE}'" Common/sources/license.js \
 && npm ci --prefix Common --omit=dev --no-audit --no-fund \
 && npm ci --prefix DocService --omit=dev --no-audit --no-fund \
 && npm ci --prefix FileConverter --omit=dev --no-audit --no-fund \
 && cd DocService \
 && /build/pkg/node_modules/.bin/pkg . -t node20-linux-x64 --options max_old_space_size=4096 -o /build/out/docservice \
 && test -x /build/out/docservice

FROM ${OO_IMAGE}
ARG SDKJS_TAG=v10.0.0.1
ARG SDKJS_COMMIT=e2ab5f1641be8139cecc97de890f4d78e0c004fb
ARG SERVER_TAG=v10.0.0.169
ARG SERVER_COMMIT=f9a8df6e7c9aa388c0d525965923c803f4cbc071
ARG DIV_REVISION=dev
ARG WORD_DIR=/var/www/onlyoffice/documentserver/sdkjs/word

# Propriétaire et droits posés à la copie : un chown/chmod dans une couche suivante recopierait les fichiers.
COPY --from=sdkjs --chown=ds:ds /build/out/ ${WORD_DIR}/
COPY --from=docservice --chown=ds:ds --chmod=555 /build/out/docservice /var/www/onlyoffice/documentserver/server/DocService/docservice
COPY --chmod=755 rootfs/opt/div/entrypoint.sh /opt/div/entrypoint.sh
COPY --chmod=644 rootfs/etc/onlyoffice/documentserver/local-production-linux.json /etc/onlyoffice/documentserver/local-production-linux.json

# Polices, thèmes et caches JS (x2t -create-js-cache, donc avec notre sdkjs) générés au build :
# le DS ne redémarre plus docservice une minute après le démarrage (piège n° 4 du journal Option A).
# Le 2e argument (« conteneur K8s ») saute les chown -R du script officiel : ils recopiaient dans cette couche
# tout sdkjs/ et server/FileConverter/bin (~320 Mo) pour un simple changement de propriétaire. On ne rend à ds
# que ce que la génération a créé (fichiers neufs, donc déjà dans la couche).
# Plugins : la marketplace installe du code tiers qui lit le document en clair, et le gestionnaire de plugins
# (PLUGINS_ENABLED) télécharge au démarrage des plugins non épinglés (traducteur, Zotero…). Aucun en mode chiffré.
RUN rm -f ${WORD_DIR}/sdk-all.cache \
 && rm -rf /var/www/onlyoffice/documentserver/sdkjs-plugins/marketplace \
 && echo '[]' > /var/www/onlyoffice/documentserver/sdkjs-plugins/plugin-list-default.json \
 && rm -f /var/www/onlyoffice/documentserver/sdkjs-plugins/plugin-list-default.json.gz \
 && touch /tmp/div-gen-start \
 && documentserver-generate-allfonts.sh true true \
 && find /var/www/onlyoffice/documentserver -xdev -newer /tmp/div-gen-start ! -user ds -exec chown -h ds:ds {} + \
 && rm -f /tmp/div-gen-start \
 && printf 'sdkjs %s (%s), server %s (%s) + patchs DIV %s\n' "${SDKJS_TAG}" "${SDKJS_COMMIT}" "${SERVER_TAG}" "${SERVER_COMMIT}" "${DIV_REVISION}" > /opt/div/VERSION

# Polices déjà générées. Si des polices sont montées dans /usr/share/fonts/truetype/custom, passer GENERATE_FONTS=true.
ENV GENERATE_FONTS=false \
    PLUGINS_ENABLED=false \
    WOPI_ENABLED=false \
    JWT_ENABLED=true \
    DS_LOG_LEVEL=WARN

LABEL org.opencontainers.image.title="onlyoffice-ds-div" \
      org.opencontainers.image.description="ONLYOFFICE Document Server 10.0.0.1 avec sdkjs patché pour l'édition chiffrée de bout en bout dans le navigateur" \
      org.opencontainers.image.licenses="AGPL-3.0-only" \
      org.opencontainers.image.source="https://github.com/Div-Protocol/onlyoffice-ds-div" \
      org.opencontainers.image.revision="${DIV_REVISION}" \
      org.opencontainers.image.base.name="onlyoffice/documentserver:10.0.0.1"

ENTRYPOINT ["/bin/bash", "/opt/div/entrypoint.sh"]
