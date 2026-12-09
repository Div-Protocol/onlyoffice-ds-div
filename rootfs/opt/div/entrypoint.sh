#!/usr/bin/env bash
set -euo pipefail

# Entrypoint du DS DIV : vide le cache des documents puis passe la main à l'entrypoint de l'image.
#
# Le cache peut contenir des documents (Editor.bin, output.docx, changes.zip) des sessions en clair.
# En Community, docservice n'expire que les clés ouvertes depuis son propre démarrage (état en RAM) :
# ce qui reste d'un run précédent n'est jamais purgé et le volume le garde d'un conteneur à l'autre.
# En mode chiffré, ces fichiers ne contiennent que du chiffré, mais on purge quand même.
#
# Seul data/ est vidé : cache/files/forgotten (documents dont le callback a échoué) est conservé,
# c'est par là qu'on récupère des changements non sauvegardés à la réouverture.

CACHE_DATA_DIR=/var/lib/onlyoffice/documentserver/App_Data/cache/files/data

IFS=/ read -ra components <<< "${CACHE_DATA_DIR#/}"
prefix=""
for component in "${components[@]}"; do
    prefix+="/${component}"
    if [[ -L "${prefix}" ]]; then
        echo "DIV : purge du cache refusée, ${prefix} est un lien symbolique" >&2
        exit 1
    fi
done

if [[ -d "${CACHE_DATA_DIR}" ]]; then
    count=$(find "${CACHE_DATA_DIR}/" -mindepth 1 -maxdepth 1 | wc -l)
    find "${CACHE_DATA_DIR}/" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +
    echo "DIV : cache purgé au démarrage, ${count} entrées supprimées de ${CACHE_DATA_DIR}"
elif [[ -e "${CACHE_DATA_DIR}" ]]; then
    echo "DIV : purge du cache refusée, ${CACHE_DATA_DIR} n'est pas un dossier" >&2
    exit 1
fi

# Sans JWT, n'importe qui rejoint une session et y injecte des changements : l'instance chiffrée l'impose.
if [[ "${JWT_ENABLED:-true}" != "true" ]]; then
    echo "DIV : JWT_ENABLED doit valoir true (reçu : ${JWT_ENABLED})" >&2
    exit 1
fi
if [[ -z "${JWT_SECRET:-}" ]]; then
    echo "DIV : JWT_SECRET est obligatoire (le secret aléatoire de l'image casserait le backend)" >&2
    exit 1
fi
# Le secret est inséré tel quel dans une expression json -e du script de l'image : pas de guillemet ni d'antislash.
if (( ${#JWT_SECRET} < 32 )) || [[ ! "${JWT_SECRET}" =~ ^[A-Za-z0-9+/=._-]+$ ]]; then
    echo "DIV : JWT_SECRET doit faire au moins 32 caractères parmi [A-Za-z0-9+/=._-] (openssl rand -hex 32)" >&2
    exit 1
fi

# Un docker restart garde /var/run : le pid et la socket du supervisord d'avant font croire au script de
# l'image que supervisor tourne déjà, et docservice ne redémarre jamais (constaté le 08/12, nginx répond 502).
rm -f /var/run/supervisord.pid /var/run/supervisor.sock

[[ -f /opt/div/VERSION ]] && echo "DIV : $(cat /opt/div/VERSION)"

exec /app/ds/run-document-server.sh "$@"
