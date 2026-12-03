#!/usr/bin/env bash
# Proxy inverso del equipo (nginx + certbot en Docker): un solo dominio, un solo certificado y
# una ruta por proyecto y entorno (rutas.txt). Ver docs/despliegue.md §5.
#
# Uso (en la EC2, desde cualquier carpeta):
#   bash infra/proxy/proxy.sh iniciar       # genera la configuración y levanta nginx (HTTP)
#   bash infra/proxy/proxy.sh certificado   # emite el certificado de todos los nombres y pasa a HTTPS
#   bash infra/proxy/proxy.sh recargar      # tras cambiar rutas.txt (sin nombres nuevos)
#   bash infra/proxy/proxy.sh estado        # contenedores, certificado y respuesta de cada nombre
#   bash infra/proxy/proxy.sh imprimir-ruta <host> <destino> [tamaño] [ws]   # solo muestra un bloque
#
# Configuración en infra/proxy/.env (no se versiona; ver .env.example de esta carpeta):
#   DOMINIO=equipo.duckdns.org   el dominio de DuckDNS del equipo (apuntando a la IP elástica)
#   CERTBOT_EMAIL=…              correo para los avisos de caducidad de Let's Encrypt
#   UPSTREAM_HOST=127.0.0.1      dónde escuchan los proyectos (solo se cambia en pruebas locales)
# Variables: FORZAR=1 pide el certificado aunque algún nombre no resuelva a esta instancia.
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GEN="$DIR/generado"
RUTAS="${RUTAS:-$DIR/rutas.txt}" # otra lista solo para pruebas locales
compose=(docker compose --project-directory "$DIR" -f "$DIR/docker-compose.yml")
# Pruebas locales: un archivo extra de Compose (p. ej. sin red del host).
[ -z "${COMPOSE_EXTRA:-}" ] || compose+=(-f "$COMPOSE_EXTRA")

info() { printf '\n==> %s\n' "$*"; }
fallar() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}

# --- Configuración -------------------------------------------------------------------------

valor_env() {
	[ -f "$DIR/.env" ] || return 0
	local linea
	linea="$(grep -E "^$1=" "$DIR/.env" | tail -n 1 || true)"
	printf '%s' "${linea#*=}"
}

cargar() {
	DOMINIO="${DOMINIO:-$(valor_env DOMINIO)}"
	DOMINIO="${DOMINIO,,}"
	CERTBOT_EMAIL="${CERTBOT_EMAIL:-$(valor_env CERTBOT_EMAIL)}"
	UPSTREAM_HOST="${UPSTREAM_HOST:-$(valor_env UPSTREAM_HOST)}"
	UPSTREAM_HOST="${UPSTREAM_HOST:-127.0.0.1}"
	[[ "$DOMINIO" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$ ]] ||
		fallar "define DOMINIO en infra/proxy/.env (p. ej. equipo.duckdns.org)."
	CERT_DIR="/etc/letsencrypt/live/$DOMINIO"
}

# Rutas de rutas.txt como líneas «subnombre puerto tamaño ws nombre visible».
RUTAS_LEIDAS=()
leer_rutas() {
	RUTAS_LEIDAS=()
	local sub puerto tamano ws nombre
	while read -r sub puerto tamano ws nombre; do
		[ -n "${sub:-}" ] && [[ "$sub" != \#* ]] || continue
		[[ "$sub" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || fallar "rutas.txt: subnombre inválido «$sub»."
		[[ "$puerto" =~ ^[0-9]+$ ]] && [ "$puerto" -ge 1024 ] && [ "$puerto" -le 65535 ] ||
			fallar "rutas.txt: puerto inválido en «$sub»."
		[[ "$tamano" =~ ^[0-9]+[kKmMgG]?$ ]] || fallar "rutas.txt: tamaño inválido en «$sub»."
		[ "$ws" = ws ] || [ "$ws" = - ] || fallar "rutas.txt: escribe «ws» o «-» en «$sub»."
		RUTAS_LEIDAS+=("$sub $puerto $tamano $ws ${nombre:-$sub}")
	done <"$RUTAS"
	[ "${#RUTAS_LEIDAS[@]}" -gt 0 ] || fallar "rutas.txt no tiene ninguna ruta."
}

nombres() {
	local ruta
	printf '%s\n' "$DOMINIO"
	for ruta in "${RUTAS_LEIDAS[@]}"; do
		printf '%s.%s\n' "${ruta%% *}" "$DOMINIO"
	done
}

hay_certificado() {
	"${compose[@]}" run --rm --no-deps -T --entrypoint sh certbot \
		-c "test -s '$CERT_DIR/fullchain.pem'" >/dev/null 2>&1
}

# --- Configuración de nginx ----------------------------------------------------------------

# Cabeceras hacia el proyecto. X-Forwarded-For se SOBRESCRIBE con la IP de la conexión: lo que
# mande el cliente se descarta y el proyecto puede confiar en esa IP (límites de intentos).
cabeceras() {
	cat <<'EOF'
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_set_header X-Forwarded-Host $host;
        proxy_set_header X-Forwarded-Port $server_port;
EOF
}

# Bloque de una ruta. $5 = ruta al certificado (vacío: HTTP en el puerto 80, sin TLS).
bloque_ruta() {
	local host="$1" destino="$2" tamano="$3" ws="$4" cert="${5:-}"
	echo "# $host → $destino"
	echo "server {"
	if [ -n "$cert" ]; then
		echo "    listen 443 ssl;"
		echo "    listen [::]:443 ssl;"
		echo "    http2 on;"
		echo "    ssl_certificate $cert/fullchain.pem;"
		echo "    ssl_certificate_key $cert/privkey.pem;"
	else
		echo "    listen 80;"
		echo "    listen [::]:80;"
		echo "    location /.well-known/acme-challenge/ { root /var/www/certbot; }"
	fi
	echo "    server_name $host;"
	echo "    client_max_body_size $tamano;"
	echo ""
	echo "    location / {"
	echo "        proxy_pass http://$destino;"
	cabeceras
	if [ "$ws" = ws ]; then
		echo "        proxy_set_header Upgrade \$http_upgrade;"
		echo "        proxy_set_header Connection \$connection_upgrade;"
		echo "        proxy_read_timeout 1h;"
	else
		echo "        proxy_read_timeout 60s;"
	fi
	echo "    }"
	echo "}"
}

bloque_portada() {
	local cert="${1:-}"
	echo "# $DOMINIO → portada del equipo"
	echo "server {"
	if [ -n "$cert" ]; then
		echo "    listen 443 ssl;"
		echo "    listen [::]:443 ssl;"
		echo "    http2 on;"
		echo "    ssl_certificate $cert/fullchain.pem;"
		echo "    ssl_certificate_key $cert/privkey.pem;"
	else
		echo "    listen 80;"
		echo "    listen [::]:80;"
		echo "    location /.well-known/acme-challenge/ { root /var/www/certbot; }"
	fi
	echo "    server_name $DOMINIO;"
	echo "    root /usr/share/nginx/portada;"
	echo "    location / { try_files \$uri /index.html; }"
	echo "}"
}

generar_portada() {
	local esquema="$1" ruta sub nombre enlaces=""
	for ruta in "${RUTAS_LEIDAS[@]}"; do
		sub="${ruta%% *}"
		nombre="$(cut -d' ' -f5- <<<"$ruta")"
		enlaces+="      <li><a href=\"$esquema://$sub.$DOMINIO/\">$nombre</a> <span>$sub.$DOMINIO</span></li>"$'\n'
	done
	mkdir -p "$GEN/portada"
	cat >"$GEN/portada/index.html" <<EOF
<!doctype html>
<html lang="es-MX">
  <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>Proyectos del equipo</title>
    <style>
      body { margin: 0; font: 17px/1.5 system-ui, sans-serif; background: #f6f3ec; color: #1b2421; }
      main { max-width: 560px; margin: 0 auto; padding: 40px 20px; }
      h1 { font-size: 1.75rem; margin: 0 0 8px; }
      p { margin: 0 0 24px; color: #4a5652; }
      ul { list-style: none; padding: 0; margin: 0; border-top: 1px solid #cfc7b6; }
      li { padding: 14px 0; border-bottom: 1px solid #cfc7b6; display: grid; gap: 2px; }
      a { color: #0e5a4f; font-weight: 700; text-decoration-thickness: 2px; text-underline-offset: 3px; }
      a:focus-visible { outline: 3px solid #1b2421; outline-offset: 2px; }
      span { color: #4a5652; font-size: 0.875rem; }
    </style>
  </head>
  <body>
    <main>
      <h1>Proyectos del equipo</h1>
      <p>Cada proyecto tiene su entorno de producción y su entorno de pruebas.</p>
      <ul>
$enlaces      </ul>
    </main>
  </body>
</html>
EOF
}

generar() {
	cargar
	leer_rutas
	local cert="" ruta sub puerto tamano ws
	if hay_certificado; then cert="$CERT_DIR"; fi
	mkdir -p "$GEN/conf.d"
	{
		echo "# Generado por infra/proxy/proxy.sh desde rutas.txt: no se edita a mano."
		echo "server_tokens off;"
		echo "map \$http_upgrade \$connection_upgrade { default upgrade; '' close; }"
		echo "ssl_protocols TLSv1.2 TLSv1.3;"
		echo "ssl_session_cache shared:SSL:5m;"
		echo ""
		echo "# Puerto 80: el reto de Let's Encrypt y, con certificado, la redirección a HTTPS."
		echo "server {"
		echo "    listen 80 default_server;"
		echo "    listen [::]:80 default_server;"
		echo "    server_name _;"
		echo "    location /.well-known/acme-challenge/ { root /var/www/certbot; }"
		if [ -n "$cert" ]; then
			echo "    location / { return 301 https://\$host\$request_uri; }"
		else
			echo "    location / { return 404; }"
		fi
		echo "}"
		if [ -n "$cert" ]; then
			echo ""
			echo "# Nombres que no son del equipo: se rechaza el TLS en lugar de mostrar otro sitio."
			echo "server {"
			echo "    listen 443 ssl default_server;"
			echo "    listen [::]:443 ssl default_server;"
			echo "    ssl_reject_handshake on;"
			echo "}"
		fi
		echo ""
		bloque_portada "$cert"
		for ruta in "${RUTAS_LEIDAS[@]}"; do
			read -r sub puerto tamano ws _ <<<"$ruta"
			echo ""
			bloque_ruta "$sub.$DOMINIO" "$UPSTREAM_HOST:$puerto" "$tamano" "$ws" "$cert"
		done
	} >"$GEN/conf.d/default.conf"
	generar_portada "$([ -n "$cert" ] && echo https || echo http)"
	if [ -n "$cert" ]; then
		echo "Configuración generada con HTTPS ($(nombres | wc -l) nombres)."
	else
		echo "Configuración generada solo con HTTP: aún no hay certificado (proxy.sh certificado)."
	fi
}

recargar_nginx() {
	"${compose[@]}" exec -T nginx nginx -t
	"${compose[@]}" exec -T nginx nginx -s reload
}

# --- Comandos ------------------------------------------------------------------------------

iniciar() {
	info "Generando la configuración"
	generar
	info "Levantando nginx"
	"${compose[@]}" up -d nginx
	sleep 2
	"${compose[@]}" exec -T nginx nginx -t
	"${compose[@]}" ps
	echo
	echo "Siguiente: bash infra/proxy/proxy.sh certificado"
}

ip_publica() {
	local token
	token="$(curl -fsS -m 3 -X PUT http://169.254.169.254/latest/api/token \
		-H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null || true)"
	curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $token" \
		http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || true
}

certificado() {
	cargar
	leer_rutas
	[ -n "$CERTBOT_EMAIL" ] || fallar "define CERTBOT_EMAIL en infra/proxy/.env."
	[ -n "$("${compose[@]}" ps -q nginx)" ] || iniciar

	# Let's Encrypt limita los intentos fallidos (5 por hora y nombre): si el DNS aún no
	# apunta aquí, mejor detenerse antes que gastarlos.
	info "Comprobando que cada nombre apunta a esta instancia"
	local ip malos=() n resuelve args=()
	ip="$(ip_publica)"
	echo "IP pública: ${ip:-desconocida}"
	while read -r n; do
		resuelve="$(getent ahostsv4 "$n" 2>/dev/null | awk 'NR==1 {print $1}' || true)"
		printf '  %-45s → %s\n' "$n" "${resuelve:-nada}"
		[ -n "$ip" ] && [ "$ip" = "$resuelve" ] || malos+=("$n")
		args+=(-d "$n")
	done < <(nombres)
	if [ "${#malos[@]}" -gt 0 ] && [ -z "${FORZAR:-}" ]; then
		fallar "no apuntan a esta instancia: ${malos[*]}. Revisa DuckDNS e IP elástica (o FORZAR=1)."
	fi

	info "Certificado de Let's Encrypt (certonly --webroot) para ${#args[@]} nombres"
	# Primero se generan los bloques HTTP para que el reto de cada nombre se pueda servir.
	generar
	recargar_nginx
	"${compose[@]}" run --rm --no-deps --entrypoint certbot certbot certonly \
		--webroot --webroot-path /var/www/certbot \
		--cert-name "$DOMINIO" "${args[@]}" \
		--email "$CERTBOT_EMAIL" --agree-tos --no-eff-email \
		--non-interactive --expand --keep-until-expiring

	info "Pasando a HTTPS"
	generar
	recargar_nginx
	"${compose[@]}" up -d certbot
	echo
	echo "Listo: https://$DOMINIO (la renovación la hace el servicio certbot cada 12 h)."
}

recargar() {
	info "Generando y recargando"
	generar
	recargar_nginx
}

estado() {
	cargar
	leer_rutas
	info "Contenedores del proxy"
	"${compose[@]}" ps
	info "Certificado"
	"${compose[@]}" run --rm --no-deps --entrypoint certbot certbot certificates --cert-name "$DOMINIO" 2>/dev/null |
		sed -n 's/^ *\(Certificate Name\|Domains\|Expiry Date\):/  \1:/p' || true
	info "Respuesta de cada nombre"
	local n codigo
	while read -r n; do
		codigo="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "https://$n/" || true)"
		printf '  https://%-45s %s\n' "$n" "${codigo:-sin respuesta}"
	done < <(nombres)
}

case "${1:-}" in
	iniciar) iniciar ;;
	certificado) certificado ;;
	recargar) recargar ;;
	estado) estado ;;
	generar) generar ;;
	imprimir-ruta)
		[ $# -ge 3 ] || fallar "uso: $0 imprimir-ruta <host> <destino> [tamaño] [ws] [carpeta-del-certificado]"
		bloque_ruta "$2" "$3" "${4:-12m}" "${5:--}" "${6:-}"
		;;
	*)
		sed -n '5,11p' "$0" | sed 's/^# \{0,1\}//' >&2
		exit 2
		;;
esac
