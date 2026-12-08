#!/usr/bin/env bash
# Test de fumée de l'image : démarre un conteneur jetable et vérifie ce qui doit l'être avant un déploiement.
# Usage : test/smoke.sh <image> [port]
set -euo pipefail
IMAGE=${1:?usage: test/smoke.sh <image> [port]}
PORT=${2:-18981}
NAME=ds-div-smoke-$$
SECRET=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
fail() { echo "ÉCHEC : $*" >&2; docker logs --tail 40 "$NAME" >&2 || true; exit 1; }
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

# 1. Sans JWT_SECRET, l'entrypoint doit refuser de démarrer.
if docker run --rm "$IMAGE" >/dev/null 2>&1; then fail "le conteneur démarre sans JWT_SECRET"; fi
echo "ok   refus de démarrer sans JWT_SECRET"
if docker run --rm -e JWT_SECRET="$SECRET" -e JWT_ENABLED=false "$IMAGE" >/dev/null 2>&1; then fail "le conteneur démarre avec JWT_ENABLED=false"; fi
if docker run --rm -e JWT_SECRET=court "$IMAGE" >/dev/null 2>&1; then fail "le conteneur démarre avec un JWT_SECRET court"; fi
echo "ok   refus de démarrer sans JWT ou avec un secret court"

docker run -d --name "$NAME" -p "127.0.0.1:${PORT}:80" -e JWT_SECRET="$SECRET" "$IMAGE" >/dev/null

# 2. Santé : /healthcheck = true en moins de 3 minutes.
for i in $(seq 1 90); do
  [ "$(curl -fs "http://127.0.0.1:${PORT}/healthcheck" || true)" = "true" ] && break
  [ "$i" = 90 ] && fail "/healthcheck n'a pas répondu true"
  sleep 2
done
echo "ok   /healthcheck"

# 3. Pas de redémarrage de docservice après démarrage (polices pré-générées) : on attend 70 s.
sleep 70
n=$(docker exec "$NAME" sh -c "grep -c \"spawned: 'docservice'\" /var/log/supervisor/supervisord.log" || echo 0)
[ "$n" = 1 ] || fail "docservice lancé $n fois (attendu 1)"
echo "ok   docservice lancé une seule fois"

# 4. Le sdkjs servi au navigateur est le nôtre (pont crypto) et minifié, .gz cohérent.
TAG=$(docker exec "$NAME" sh -c "sed -n 's/.*cache_tag \"\(.*\)\".*/\1/p' /etc/nginx/includes/ds-cache.conf")
URL="http://127.0.0.1:${PORT}/10.0.0-${TAG}/sdkjs/word/sdk-all-min.js"
body=$(curl -fs "$URL") || fail "sdk-all-min.js introuvable ($URL)"
grep -q 'AscCommon.createCryptoProvider=function' <<<"$body" || fail "sdk-all-min.js sans le pont crypto"
grep -q 'encryptImage' <<<"$body" || fail "sdk-all-min.js sans les images chiffrées du pont"
[ "${#body}" -lt 2600000 ] || fail "sdk-all-min.js non minifié (${#body} octets)"
curl -fs -H 'Accept-Encoding: gzip' "$URL" | gunzip | grep -q 'AscCommon.createCryptoProvider=function' || fail "sdk-all-min.js.gz incohérent"
echo "ok   sdkjs patché servi (${#body} octets)"

# 5. Configuration effective.
check_json() { docker exec "$NAME" sh -c "cat /etc/onlyoffice/documentserver/local-production-linux.json" | grep -q "$1" || fail "config : $1 absent"; }
check_json '"autoAssembly"'
cfg() { docker exec "$NAME" python3 -c "import json;c=json.load(open('/etc/onlyoffice/documentserver/local-production-linux.json'));print(json.dumps($1))"; }
[ "$(cfg "c['services']['CoAuthoring']['autoAssembly']['enable']")" = false ] || fail "autoAssembly non désactivé"
[ "$(cfg "c['aiSettings']['enable']")" = false ] || fail "aiSettings non désactivé"
docker exec "$NAME" sh -c "grep -q '\"browser\": true' /etc/onlyoffice/documentserver/local.json" || fail "JWT non activé dans local.json"
docker exec "$NAME" sh -c "grep -q '$SECRET' /etc/onlyoffice/documentserver/local.json" || fail "JWT_SECRET non appliqué"
echo "ok   config : autoAssembly et IA désactivés, JWT activé avec le secret fourni"

# 5 bis. Pas de plugins : ni marketplace, ni gestionnaire au démarrage.
docker exec "$NAME" sh -c '! test -e /var/www/onlyoffice/documentserver/sdkjs-plugins/marketplace' || fail "marketplace présente"
docker exec "$NAME" sh -c 'test "$(cat /var/www/onlyoffice/documentserver/sdkjs-plugins/plugin-list-default.json)" = "[]"' || fail "liste de plugins non vide"
echo "ok   aucun plugin"

# 6. Sans jeton, le DS refuse une commande (JWT appliqué côté serveur).
r=$(curl -s -X POST -H 'Content-Type: application/json' -d '{"c":"version"}' "http://127.0.0.1:${PORT}/coauthoring/CommandService.ashx")
grep -q '"error":6' <<<"$r" || fail "CommandService sans jeton : $r (attendu error 6)"
echo "ok   CommandService refuse les requêtes sans jeton"

# 7. Pages d'exemple non démarrées.
{ docker exec "$NAME" supervisorctl status ds:example || true; } | grep -q STOPPED || fail "ds:example démarré"
echo "ok   exemple arrêté"

echo "--- $(docker exec "$NAME" cat /opt/div/VERSION)"
echo "SMOKE OK"
