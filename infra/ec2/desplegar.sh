#!/usr/bin/env bash
# Despliega un entorno de SpotIt en la EC2 desde el código de este checkout: levanta el
# compose base (sin el override de desarrollo) como proyecto `spotit-<entorno>`, espera a que
# los servicios estén sanos, comprueba /api/health/ y limpia imágenes viejas.
#
# Lo ejecuta Jenkins en el workspace de la rama: `test` despliega spotit-test y `prod`
# despliega spotit-prod. Antes, el Jenkinsfile copia el .env del entorno desde su credencial
# «Secret file» (spotit-env-test o spotit-env-prod) a ./.env con permisos 600, y lo borra al
# terminar. Los contenedores conservan sus variables; el .env no se queda en el disco.
#
# Uso:   bash infra/ec2/desplegar.sh <test|prod>
#
# Sale con error (≠ 0) si algo falla. No contiene secretos.
set -euo pipefail

ENTORNO="${1:-}"
LIMITE="${LIMITE:-300}" # segundos para que todo quede sano

info() { printf '\n==> %s\n' "$*"; }
fallar() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

case "$ENTORNO" in
	test | prod) ;;
	*) fallar "uso: $0 <test|prod>" ;;
esac
PROYECTO="spotit-$ENTORNO"

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$RAIZ"

# Lee una variable del .env sin ejecutarlo (tiene secretos y caracteres especiales).
valor_env() {
	local linea
	linea="$(grep -E "^$1=" .env | tail -n 1 || true)"
	printf '%s' "${linea#*=}"
}

# --- El .env del entorno ---
[ -f .env ] || fallar "falta .env en $RAIZ (el Jenkinsfile lo copia de la credencial spotit-env-$ENTORNO)."
permisos="$(stat -c '%a' .env)"
case "$permisos" in
	600 | 400) ;;
	*) fallar ".env tiene permisos $permisos; deben ser 600." ;;
esac
# Reglas de la instancia compartida: nada publicado fuera de 127.0.0.1 (el proxy del host pone
# el HTTPS), sin DEBUG y con el puerto y el dominio de este entorno.
[ "$(valor_env HTTP_BIND)" = 127.0.0.1 ] ||
	fallar "HTTP_BIND debe ser 127.0.0.1 en la EC2 (solo el proxy del equipo se publica)."
case "$(valor_env DEBUG)" in
	False | false | 0 | "") ;;
	*) fallar "DEBUG debe ser False en la EC2." ;;
esac
PUERTO="$(valor_env HTTP_PORT)"
[[ "$PUERTO" =~ ^[0-9]+$ ]] || fallar "define HTTP_PORT (8081 prod, 8082 test; ver docs/despliegue.md)."
DOMINIO="$(valor_env DOMINIO)"
[ -n "$DOMINIO" ] || fallar "define DOMINIO (el subdominio de DuckDNS de este entorno)."
grep -qE "^DATABASE_URL=.*@basedatos:" .env ||
	fallar "DATABASE_URL debe apuntar al alias de red 'basedatos' (ver .env.example)."

compose=(docker compose -p "$PROYECTO" -f docker-compose.yml)
info "Entorno $ENTORNO: proyecto $PROYECTO, commit $(git rev-parse --short HEAD), 127.0.0.1:$PUERTO, https://$DOMINIO"

# --- Levantar ---
info "Construyendo y levantando"
"${compose[@]}" up -d --build --remove-orphans

info "Esperando a que backend y frontend estén sanos (máx. ${LIMITE} s)"
inicio=$SECONDS
for servicio in backend frontend; do
	id="$("${compose[@]}" ps -q "$servicio")"
	[ -n "$id" ] || fallar "el servicio $servicio no está corriendo."
	while :; do
		estado="$(docker inspect --format '{{.State.Health.Status}}' "$id")"
		if [ "$estado" = healthy ]; then
			echo "$servicio: sano"
			break
		fi
		if [ "$estado" = unhealthy ] || ((SECONDS - inicio > LIMITE)); then
			"${compose[@]}" logs --tail 40 "$servicio" >&2 || true
			fallar "$servicio no quedó sano ($estado). Para volver a la versión anterior, ver docs/despliegue.md §10."
		fi
		sleep 3
	done
done
id="$("${compose[@]}" ps -q push-worker)"
[ -n "$id" ] && [ "$(docker inspect --format '{{.State.Running}}' "$id")" = true ] ||
	fallar "push-worker no está corriendo."
echo "push-worker: corriendo"

# --- Comprobación de punta a punta por el puerto local (lo mismo que recibe el proxy) ---
info "Comprobando http://127.0.0.1:$PUERTO/api/health/ con Host: $DOMINIO"
salud="$(curl -fsS -m 10 -H "Host: $DOMINIO" -H 'X-Forwarded-Proto: https' \
	"http://127.0.0.1:$PUERTO/api/health/")" ||
	fallar "/api/health/ no respondió. ¿DOMINIO está en ALLOWED_HOSTS?"
echo "$salud"

info "Limpiando imágenes sin uso"
docker image prune -f

info "Desplegado $PROYECTO"
"${compose[@]}" ps
