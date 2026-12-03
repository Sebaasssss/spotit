#!/usr/bin/env bash
# PLANTILLA — copiar al repo del proyecto como infra/desplegar.sh y poner su nombre corto en
# PROYECTO (abajo). Ver infra/segundo-proyecto/GUIA.md. Versión genérica de infra/ec2/desplegar.sh
# de SpotIt.
#
# Despliega un entorno en la instancia compartida desde el código de este checkout: levanta el
# docker-compose.yml de la raíz como proyecto `<PROYECTO>-<entorno>`, espera a que todos los
# servicios estén sanos y comprueba la ruta de salud por el puerto local, con el Host del dominio.
#
# Lo ejecuta Jenkins: `test` despliega <PROYECTO>-test y `prod` despliega <PROYECTO>-prod. Antes,
# el Jenkinsfile copia el .env del entorno desde su credencial «Secret file» a ./.env (600) y lo
# borra al terminar.
#
# Uso:   bash infra/desplegar.sh <test|prod>
#
# Reglas de la instancia que se comprueban antes de levantar nada (si alguna falla, no despliega):
#   - .env con permisos 600, HTTP_BIND=127.0.0.1, HTTP_PORT = el de este entorno, DOMINIO y sin DEBUG.
#   - En el compose resuelto: un solo puerto publicado (el de HTTP_PORT, en 127.0.0.1), sin
#     container_name, sin network_mode host y sin servicios privilegiados.
set -euo pipefail

# --- CAMBIAR: nombre corto del proyecto (minúsculas, números y guiones; p. ej. "biblioteca") ---
PROYECTO="${PROYECTO:-CAMBIAR}"
# Puertos asignados a este proyecto en la instancia (no cambiarlos: SpotIt usa 8081 y 8082).
PUERTO_PROD=8091
PUERTO_TEST=8092
LIMITE="${LIMITE:-300}" # segundos para que todo quede sano

ENTORNO="${1:-}"

info() { printf '\n==> %s\n' "$*"; }
fallar() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

[[ "$PROYECTO" =~ ^[a-z][a-z0-9-]{1,30}$ ]] && [ "$PROYECTO" != spotit ] ||
	fallar "pon el nombre corto del proyecto en PROYECTO (minúsculas, sin espacios, distinto de spotit)."
case "$ENTORNO" in
	test) PUERTO_ESPERADO=$PUERTO_TEST ;;
	prod) PUERTO_ESPERADO=$PUERTO_PROD ;;
	*) fallar "uso: $0 <test|prod>" ;;
esac
NOMBRE="$PROYECTO-$ENTORNO"

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$RAIZ"

# Lee una variable del .env sin ejecutarlo (tiene secretos y caracteres especiales).
valor_env() {
	local linea
	linea="$(grep -E "^$1=" .env | tail -n 1 || true)"
	printf '%s' "${linea#*=}"
}

# --- El .env del entorno ---
[ -f .env ] || fallar "falta .env (el Jenkinsfile lo copia de la credencial $PROYECTO-env-$ENTORNO)."
case "$(uname -s)" in
	MINGW* | MSYS* | CYGWIN*)
		# Simulación en Windows (Git Bash): NTFS no guarda permisos Unix; se avisa y se sigue.
		echo "Aviso: en Windows no se comprueban los permisos del .env (en la instancia sí)." ;;
	*)
		case "$(stat -c '%a' .env)" in
			600 | 400) ;;
			*) fallar ".env debe tener permisos 600." ;;
		esac
		;;
esac
[ "$(valor_env HTTP_BIND)" = 127.0.0.1 ] || fallar "HTTP_BIND debe ser 127.0.0.1 en la instancia."
[ "$(valor_env HTTP_PORT)" = "$PUERTO_ESPERADO" ] ||
	fallar "HTTP_PORT debe ser $PUERTO_ESPERADO en $ENTORNO (8091 prod, 8092 test)."
case "$(valor_env DEBUG)" in
	False | false | 0 | "") ;;
	*) fallar "DEBUG debe estar apagado en la instancia." ;;
esac
DOMINIO="$(valor_env DOMINIO)"
[ -n "$DOMINIO" ] || fallar "define DOMINIO (<proyecto>-test.DOMINIO o <proyecto>.DOMINIO del equipo)."
RUTA_SALUD="$(valor_env RUTA_SALUD)"
RUTA_SALUD="${RUTA_SALUD:-/}"

compose=(docker compose -p "$NOMBRE" -f docker-compose.yml)

# --- El compose resuelto cumple las reglas de la instancia ---
info "Revisando docker-compose.yml para $NOMBRE"
# El primer Python que funcione (en Windows, `python3` puede ser el acceso directo de la tienda).
PY=""
for candidato in python3 python; do
	if "$candidato" -c 'import json' >/dev/null 2>&1; then
		PY="$candidato"
		break
	fi
done
[ -n "$PY" ] || fallar "hace falta python3 para revisar el compose."
"${compose[@]}" config --format json | "$PY" -c '
import json, sys
puerto = sys.argv[1]
config = json.load(sys.stdin)
errores, publicados = [], []
for nombre, s in config.get("services", {}).items():
    if s.get("container_name"):
        errores.append(f"{nombre}: container_name (Compose ya pone el nombre por proyecto)")
    if s.get("network_mode") == "host":
        errores.append(f"{nombre}: network_mode host")
    if s.get("privileged"):
        errores.append(f"{nombre}: privileged")
    for p in s.get("ports", []):
        publicados.append((nombre, p.get("host_ip") or "0.0.0.0", str(p.get("published"))))
for red, r in (config.get("networks") or {}).items():
    if r.get("external"):
        errores.append(f"red {red}: external (cada proyecto usa solo sus redes)")
if len(publicados) != 1:
    errores.append(f"debe haber exactamente un puerto publicado y hay {len(publicados)}: {publicados}")
for nombre, ip, pub in publicados:
    if ip != "127.0.0.1" or pub != puerto:
        errores.append(f"{nombre} publica {ip}:{pub}; solo se permite 127.0.0.1:{puerto}")
if errores:
    print("\n".join("  - " + e for e in errores), file=sys.stderr)
    sys.exit(1)
print("  correcto: un solo puerto, 127.0.0.1:" + puerto)
' "$PUERTO_ESPERADO" || fallar "docker-compose.yml no cumple las reglas de la instancia (ver arriba)."

# --- Levantar ---
info "Entorno $ENTORNO: proyecto $NOMBRE, commit $(git rev-parse --short HEAD 2>/dev/null || echo sin-git), 127.0.0.1:$PUERTO_ESPERADO, https://$DOMINIO"
"${compose[@]}" up -d --build --remove-orphans

info "Esperando a que todos los servicios estén sanos (máx. ${LIMITE} s)"
inicio=$SECONDS
for id in $("${compose[@]}" ps -q); do
	nombre="$(docker inspect --format '{{.Name}}' "$id")"
	while :; do
		estado="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$id")"
		case "$estado" in
			healthy | running)
				echo "${nombre#/}: $estado"
				break
				;;
		esac
		if [ "$estado" = unhealthy ] || [ "$estado" = exited ] || ((SECONDS - inicio > LIMITE)); then
			docker logs --tail 40 "$id" >&2 || true
			fallar "${nombre#/} no quedó sano ($estado)."
		fi
		sleep 3
	done
done

# --- Comprobación por el puerto local (lo mismo que recibe el proxy del host) ---
info "Comprobando http://127.0.0.1:$PUERTO_ESPERADO$RUTA_SALUD con Host: $DOMINIO"
curl -fsS -m 10 -o /dev/null -w 'HTTP %{http_code}\n' \
	-H "Host: $DOMINIO" -H 'X-Forwarded-Proto: https' \
	"http://127.0.0.1:$PUERTO_ESPERADO$RUTA_SALUD" ||
	fallar "$RUTA_SALUD no respondió 2xx. ¿DOMINIO está en los hosts permitidos de la app?"

info "Limpiando imágenes sin uso"
docker image prune -f

info "Desplegado $NOMBRE"
"${compose[@]}" ps
