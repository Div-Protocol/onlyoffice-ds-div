# syntax=docker/dockerfile:1.7
#
# ONLYOFFICE Document Server 10.0.0.1 + sdkjs patché DIV (mode chiffré natif dans le navigateur).
#
# Étape 1 : sdkjs au tag v10.0.0.1 (commit vérifié), patchs de patches/sdkjs, build.py --product word,
#           minification terser (noms de propriétés conservés), précompression gzip.
# Étape 2 : image officielle épinglée par digest ; on remplace uniquement sdkjs/word/sdk-all{,-min}.js,
#           on ajoute la config DIV et l'entrypoint (purge du cache), on pré-génère polices et caches JS.
#
# Licence : AGPL-3.0 (voir LICENSE). Les sources des modifications sont les patchs de ce dépôt.

ARG OO_IMAGE=onlyoffice/documentserver:10.0.0.1@sha256:ca17889f10b11141cc6441836aebdd2835cf3e1b49681b2fd6e155c94b7850b3
ARG NODE_IMAGE=node:22-bookworm-slim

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
 && ls -la /build/out

FROM ${OO_IMAGE}
ARG SDKJS_TAG=v10.0.0.1
ARG SDKJS_COMMIT=e2ab5f1641be8139cecc97de890f4d78e0c004fb
ARG DIV_REVISION=dev
ARG WORD_DIR=/var/www/onlyoffice/documentserver/sdkjs/word

COPY --from=sdkjs /build/out/ ${WORD_DIR}/
COPY --chmod=755 rootfs/opt/div/entrypoint.sh /opt/div/entrypoint.sh
COPY --chmod=644 rootfs/etc/onlyoffice/documentserver/local-production-linux.json /etc/onlyoffice/documentserver/local-production-linux.json

# Polices, thèmes et caches JS (x2t -create-js-cache, donc avec notre sdkjs) générés au build :
# le DS ne redémarre plus docservice une minute après le démarrage (piège n° 4 du journal Option A).
RUN rm -f ${WORD_DIR}/sdk-all.cache \
 && documentserver-generate-allfonts.sh true \
 && chown -R ds:ds ${WORD_DIR} \
 && chmod 444 ${WORD_DIR}/sdk-all-min.js* ${WORD_DIR}/sdk-all.js* \
 && printf 'sdkjs %s (%s) + patchs DIV %s\n' "${SDKJS_TAG}" "${SDKJS_COMMIT}" "${DIV_REVISION}" > /opt/div/VERSION

# Polices déjà générées. Si des polices sont montées dans /usr/share/fonts/truetype/custom, passer GENERATE_FONTS=true.
ENV GENERATE_FONTS=false \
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
