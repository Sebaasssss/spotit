#!/usr/bin/env bash
# Prueba en local la cadena de la EC2: navegador → nginx «del host» (HTTPS, el bloque de
# agregar-sitio.sh con un certificado autofirmado) → nginx del contenedor → Django, con el
# compose base (sin el override de desarrollo), cookies Secure y NUM_PROXIES=2.
#
# Uso (desde cualquier carpeta, con Docker y el .env local):
#   bash infra/proxy/prueba-local/probar.sh subir     # genera certificado y bloque, levanta todo
#   bash infra/proxy/prueba-local/probar.sh bajar     # detiene (conserva los datos)
#
# Con el stack arriba, la app queda en https://localhost:8443 y las pruebas e2e corren contra ella:
#   cd frontend && E2E_BASE_URL=https://localhost:8443 E2E_IGNORAR_HTTPS=1 npx playwright test
# Lo que no se puede probar aquí: el certificado real de Let's Encrypt y su renovación.
set -euo pipefail

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$RAIZ"
DIR=infra/proxy/prueba-local
GEN="$DIR/.generado"
compose=(docker compose -f docker-compose.yml -f "$DIR/compose.prueba.yml")

subir() {
	mkdir -p "$GEN/certs"
	if [ ! -f "$GEN/certs/cert.pem" ]; then
		# MSYS_NO_PATHCONV: en Git Bash, que no convierta "/CN=localhost" en una ruta de Windows.
		MSYS_NO_PATHCONV=1 openssl req -x509 -newkey rsa:2048 -nodes -days 7 \
			-subj "/CN=localhost" -addext "subjectAltName=DNS:localhost" \
			-keyout "$GEN/certs/key.pem" -out "$GEN/certs/cert.pem" 2>/dev/null
		chmod 644 "$GEN/certs/key.pem" # lo lee el nginx del contenedor; es de usar y tirar
	fi
	# El mismo bloque que en la EC2; certbot haría estos cambios (443 + certificado).
	bash infra/proxy/agregar-sitio.sh --imprimir localhost 8081 12m |
		sed -e 's|listen 80;|listen 443 ssl;\n    ssl_certificate /etc/nginx/certs/cert.pem;\n    ssl_certificate_key /etc/nginx/certs/key.pem;|' \
			-e '/listen \[::\]:80;/d' \
			-e 's|http://127.0.0.1:8081|http://web:8080|' >"$GEN/sitio.conf"
	# Como en la EC2: el frontend publicado solo en 127.0.0.1.
	HTTP_BIND=127.0.0.1 "${compose[@]}" up -d --build --wait
	echo
	echo "Listo: https://localhost:8443 (certificado autofirmado)"
}

bajar() {
	HTTP_BIND=127.0.0.1 "${compose[@]}" down
}

case "${1:-}" in
	subir) subir ;;
	bajar) bajar ;;
	*)
		echo "Uso: $0 {subir|bajar}" >&2
		exit 2
		;;
esac
