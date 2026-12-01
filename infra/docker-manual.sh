#!/usr/bin/env bash
# SpotIt sin Docker Compose: la misma arquitectura con los comandos vistos en clase
# (docker network create / volume create / build -t / run -d / network connect --alias).
#
# Compose sigue siendo la forma recomendada (docker-compose.yml). Este script es la
# equivalencia didáctica, con los mismos alias de red que el compose:
#   spotit-publica  web (frontend) ↔ api (backend); push-worker (salida a internet)
#   spotit-datos    api, push-worker ↔ basedatos (db)        --internal: sin salida
#
# Uso (desde cualquier carpeta; necesita el .env en la raíz del repo):
#   infra/docker-manual.sh subir     # redes, volúmenes, imágenes y contenedores, en orden
#   infra/docker-manual.sh estado    # contenedores, redes y salud
#   infra/docker-manual.sh bajar     # detiene y borra los contenedores (conserva datos)
#   infra/docker-manual.sh limpiar   # bajar + redes e imágenes; pregunta antes de borrar datos
#
# Variables opcionales: PUERTO (por defecto HTTP_PORT del .env u 8080), BIND (HTTP_BIND u
# 0.0.0.0) y VERSION (etiqueta de las imágenes, v1.0). En Windows/Git Bash usa
# MSYS_NO_PATHCONV=1 para que no convierta las rutas de los volúmenes.
set -euo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$RAIZ"

RED_PUBLICA=spotit-publica
RED_DATOS=spotit-datos
VOL_DATOS=spotit-pgdata
VOL_MEDIA=spotit-media
VERSION="${VERSION:-v1.0}"
IMG_BACKEND="spotit-backend:${VERSION}"
IMG_FRONTEND="spotit-frontend:${VERSION}"
C_DB=spotit-db
C_BACKEND=spotit-backend
C_WORKER=spotit-push-worker
C_FRONTEND=spotit-frontend
CONTENEDORES=("$C_FRONTEND" "$C_WORKER" "$C_BACKEND" "$C_DB")

info() { printf '\n==> %s\n' "$*"; }
fallar() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# Lee una variable del .env sin ejecutarlo (puede contener secretos y caracteres especiales).
valor_env() {
	local linea
	linea="$(grep -E "^$1=" .env | tail -n 1 || true)"
	printf '%s' "${linea#*=}"
}

existe_red() { docker network inspect "$1" >/dev/null 2>&1; }
existe_volumen() { docker volume inspect "$1" >/dev/null 2>&1; }
existe_contenedor() { docker container inspect "$1" >/dev/null 2>&1; }

esperar_sano() {
	local nombre="$1" limite="${2:-180}" estado=""
	printf 'Esperando a que %s esté sano' "$nombre"
	for ((i = 0; i < limite; i += 2)); do
		estado="$(docker inspect --format '{{.State.Health.Status}}' "$nombre" 2>/dev/null || echo ausente)"
		if [ "$estado" = healthy ]; then
			printf ' listo.\n'
			return 0
		fi
		if [ "$estado" = unhealthy ] || [ "$estado" = ausente ]; then
			break
		fi
		printf '.'
		sleep 2
	done
	printf '\n'
	docker logs --tail 30 "$nombre" >&2 || true
	fallar "$nombre no quedó sano (estado: ${estado:-desconocido})."
}

subir() {
	[ -f .env ] || fallar "falta .env en $RAIZ (cópialo de .env.example y rellénalo)."
	if grep -qE '^DATABASE_URL=.*@db:' .env; then
		fallar "DATABASE_URL usa el host 'db'; cámbialo al alias 'basedatos' (ver .env.example)."
	fi
	local puerto bind
	puerto="${PUERTO:-$(valor_env HTTP_PORT)}"
	bind="${BIND:-$(valor_env HTTP_BIND)}"
	puerto="${puerto:-8080}"
	bind="${bind:-0.0.0.0}"

	info "1. Redes"
	existe_red "$RED_PUBLICA" || docker network create "$RED_PUBLICA"
	# --internal: la base no tiene salida a internet ni puertos publicables.
	existe_red "$RED_DATOS" || docker network create --internal "$RED_DATOS"
	docker network ls --filter name=spotit-

	info "2. Volúmenes"
	existe_volumen "$VOL_DATOS" || docker volume create "$VOL_DATOS"
	existe_volumen "$VOL_MEDIA" || docker volume create "$VOL_MEDIA"

	info "3. Imágenes"
	docker build -t "$IMG_BACKEND" backend
	docker build -t "$IMG_FRONTEND" \
		--build-arg "VITE_MAPA_CENTRO=$(valor_env VITE_MAPA_CENTRO)" frontend

	info "4. Base de datos (red $RED_DATOS, alias basedatos)"
	existe_contenedor "$C_DB" || docker run -d --name "$C_DB" \
		--restart unless-stopped \
		--network "$RED_DATOS" --network-alias basedatos \
		--env-file .env \
		-v "$VOL_DATOS":/var/lib/postgresql/data \
		--health-cmd 'pg_isready -U "$POSTGRES_USER" -d "$POSTGRES_DB"' \
		--health-interval 5s --health-timeout 5s --health-retries 10 \
		--health-start-period 60s --health-start-interval 2s \
		postgres:16-alpine
	esperar_sano "$C_DB"

	info "5. Backend (alias api en las dos redes; aplica migraciones al arrancar)"
	if ! existe_contenedor "$C_BACKEND"; then
		docker run -d --name "$C_BACKEND" \
			--restart unless-stopped \
			--network "$RED_DATOS" --network-alias api \
			--env-file .env -e MEDIA_X_ACCEL=True \
			-v "$VOL_MEDIA":/app/media \
			--health-cmd 'python healthcheck.py' \
			--health-interval 10s --health-timeout 5s --health-retries 5 --health-start-period 20s \
			"$IMG_BACKEND"
		# Segunda red, como en clase: así nginx lo encuentra por "api".
		docker network connect --alias api "$RED_PUBLICA" "$C_BACKEND"
	fi
	esperar_sano "$C_BACKEND"

	info "6. push-worker (base + salida a internet para los servicios de push)"
	if ! existe_contenedor "$C_WORKER"; then
		docker run -d --name "$C_WORKER" \
			--restart unless-stopped \
			--network "$RED_DATOS" \
			--env-file .env \
			--entrypoint python \
			"$IMG_BACKEND" manage.py enviar_push --loop
		docker network connect "$RED_PUBLICA" "$C_WORKER"
	fi

	info "7. Frontend (alias web; único con puerto publicado: $bind:$puerto)"
	existe_contenedor "$C_FRONTEND" || docker run -d --name "$C_FRONTEND" \
		--restart unless-stopped \
		--network "$RED_PUBLICA" --network-alias web \
		-v "$VOL_MEDIA":/srv/media:ro \
		-p "$bind:$puerto:8080" \
		--health-cmd 'wget -q --spider http://127.0.0.1:8080/' \
		--health-interval 30s --health-timeout 5s --health-retries 3 --health-start-period 10s \
		"$IMG_FRONTEND"
	esperar_sano "$C_FRONTEND"

	estado
	printf '\nSpotIt en http://%s:%s\n' "$([ "$bind" = 0.0.0.0 ] && echo localhost || echo "$bind")" "$puerto"
}

estado() {
	info "Contenedores"
	docker ps -a --filter name=spotit- --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
	for red in "$RED_PUBLICA" "$RED_DATOS"; do
		if existe_red "$red"; then
			info "Red $red"
			docker network inspect "$red" \
				--format '{{range .Containers}}{{.Name}} {{.IPv4Address}}{{"\n"}}{{end}}'
		fi
	done
}

bajar() {
	info "Deteniendo y borrando contenedores (los volúmenes se conservan)"
	for c in "${CONTENEDORES[@]}"; do
		existe_contenedor "$c" && docker rm -f "$c"
	done
	return 0
}

limpiar() {
	bajar
	info "Borrando redes e imágenes"
	for red in "$RED_PUBLICA" "$RED_DATOS"; do
		existe_red "$red" && docker network rm "$red"
	done
	docker image rm "$IMG_BACKEND" "$IMG_FRONTEND" 2>/dev/null || true
	printf '\n¿Borrar también los datos (%s y %s)? Escribe "borrar" para confirmar: ' "$VOL_DATOS" "$VOL_MEDIA"
	local respuesta=""
	read -r respuesta || true
	if [ "$respuesta" = borrar ]; then
		docker volume rm "$VOL_DATOS" "$VOL_MEDIA"
		echo "Datos borrados."
	else
		echo "Datos conservados."
	fi
}

case "${1:-}" in
	subir) subir ;;
	estado) estado ;;
	bajar) bajar ;;
	limpiar) limpiar ;;
	*)
		echo "Uso: $0 {subir|estado|bajar|limpiar}" >&2
		exit 2
		;;
esac
