#!/usr/bin/env bash
# Despliega SpotIt en la EC2: trae la rama prod, levanta el compose base (sin el override
# de desarrollo), espera a que los servicios estén sanos y limpia imágenes viejas.
#
# Lo ejecuta Jenkins (usuario jenkins) en la etapa "Despliegue" cuando la rama es prod,
# o una persona en el servidor:   sudo -u jenkins bash infra/ec2/desplegar.sh
#
# Revertir a una versión anterior:  sudo -u jenkins bash infra/ec2/desplegar.sh <commit>
#
# No contiene secretos: el .env vive en el servidor (DIR/.env, permisos 600), creado a mano
# a partir de .env.example. Sale con error (≠ 0) si algo falla.
set -euo pipefail

DIR="${DIR:-/opt/spotit}"
RAMA="${RAMA:-prod}"
REVISION="${1:-}"
LIMITE="${LIMITE:-300}" # segundos para que todo quede sano

info() { printf '\n==> %s\n' "$*"; }
fallar() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

cd "$DIR" || fallar "no existe $DIR (clona el repo ahí; ver docs/despliegue.md)."
[ -d .git ] || fallar "$DIR no es un repositorio git."
[ -f .env ] || fallar "falta $DIR/.env: créalo desde .env.example (permisos 600)."
permisos="$(stat -c '%a' .env)"
case "$permisos" in
	600 | 400) ;;
	*) fallar ".env tiene permisos $permisos; deben ser 600 (chmod 600 $DIR/.env)." ;;
esac

info "Código: rama $RAMA${REVISION:+, revisión $REVISION}"
anterior="$(git rev-parse --short HEAD)"
git fetch --prune origin
if [ -n "$REVISION" ]; then
	git checkout --detach "$REVISION"
else
	git checkout "$RAMA"
	git pull --ff-only origin "$RAMA"
fi
actual="$(git rev-parse --short HEAD)"
echo "Antes: $anterior   Ahora: $actual"

# HTTPS con caddy solo si hay dominio en el .env.
perfil=()
if grep -qE '^DOMINIO=.+' .env; then
	perfil=(--profile https)
fi
compose=(docker compose -f docker-compose.yml "${perfil[@]}")

info "Construyendo y levantando (${perfil[*]:-sin HTTPS})"
"${compose[@]}" up -d --build --remove-orphans

info "Esperando a que backend y frontend estén sanos (máx. ${LIMITE} s)"
inicio=$SECONDS
for servicio in backend frontend; do
	id="$("${compose[@]}" ps -q "$servicio")"
	[ -n "$id" ] || fallar "el servicio $servicio no está corriendo."
	while :; do
		estado="$(docker inspect --format '{{.State.Health.Status}}' "$id")"
		[ "$estado" = healthy ] && {
			echo "$servicio: sano"
			break
		}
		if [ "$estado" = unhealthy ] || ((SECONDS - inicio > LIMITE)); then
			"${compose[@]}" logs --tail 40 "$servicio" >&2 || true
			fallar "$servicio no quedó sano ($estado). Para volver a la versión anterior: $0 $anterior"
		fi
		sleep 3
	done
done
servicios=(push-worker)
[ "${#perfil[@]}" -gt 0 ] && servicios+=(caddy)
for servicio in "${servicios[@]}"; do
	[ "$(docker inspect --format '{{.State.Running}}' "$("${compose[@]}" ps -q "$servicio")")" = true ] ||
		fallar "$servicio no está corriendo."
	echo "$servicio: corriendo"
done

info "Limpiando imágenes sin uso"
docker image prune -f

info "Desplegado $actual"
"${compose[@]}" ps
