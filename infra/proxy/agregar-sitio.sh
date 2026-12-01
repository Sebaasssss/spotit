#!/usr/bin/env bash
# Publica un proyecto de la EC2 por HTTPS: crea su bloque `server` en el nginx del host, que
# reenvía a 127.0.0.1:<puerto>, y pide su certificado a Let's Encrypt con certbot.
#
# Un sitio por dominio (un subdominio de DuckDNS por proyecto y entorno). Todos los
# proyectos de la instancia comparten este mismo nginx: es la única configuración HTTPS.
# Requiere haber corrido antes infra/ec2/configurar-ec2.sh (instala nginx y certbot).
#
# Uso:
#   sudo CERTBOT_EMAIL=tu@correo infra/proxy/agregar-sitio.sh <dominio> <puerto> [tamaño_max] [ws]
#   infra/proxy/agregar-sitio.sh --imprimir <dominio> <puerto> [tamaño_max] [ws]   # solo muestra
#
#   dominio     p. ej. spotit-xxx.duckdns.org (debe apuntar ya a la IP de la instancia)
#   puerto      el que publica el proyecto en 127.0.0.1 (ver la tabla de puertos de
#               docs/despliegue.md); 8080 para Jenkins
#   tamaño_max  límite del cuerpo de una petición (subidas), formato de nginx: 12m por defecto
#   ws          escribe "ws" si el proyecto usa WebSockets
#
# Variables:
#   CERTBOT_EMAIL  correo para los avisos de caducidad de Let's Encrypt (obligatoria con certbot)
#   SIN_CERTBOT=1  solo HTTP, sin certificado (para probar el bloque antes de tener el DNS)
#   FORZAR=1       pide el certificado aunque el dominio no resuelva a la IP de esta instancia
#
# Es idempotente: volver a correrlo regenera el bloque y vuelve a instalar el certificado que
# ya existe (no pide uno nuevo hasta que esté por caducar). La renovación la hace sola el
# timer de certbot (systemctl list-timers certbot.timer).
set -euo pipefail

CONF_GLOBAL=/etc/nginx/conf.d/spotit-proxy.conf

fallar() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}
info() { printf '\n==> %s\n' "$*"; }

uso() {
	sed -n '9,17p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 2
}

# Bloque server del sitio. certbot le añade después el 443, el certificado y la redirección
# de http a https ("# managed by Certbot").
generar() {
	local dominio="$1" puerto="$2" tamano="$3" ws="$4" extra=""
	if [ "$ws" = ws ]; then
		extra="
        # WebSockets: \$connection_upgrade viene del map de $CONF_GLOBAL.
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$connection_upgrade;
        proxy_read_timeout 1h;"
	else
		extra="
        proxy_read_timeout 60s;"
	fi
	cat <<EOF
# Generado por infra/proxy/agregar-sitio.sh: no lo edites a mano, vuelve a correr el script.
# $dominio → 127.0.0.1:$puerto
server {
    listen 80;
    listen [::]:80;
    server_name $dominio;

    client_max_body_size $tamano;

    location / {
        proxy_pass http://127.0.0.1:$puerto;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        # Se sobrescribe, no se añade: si el cliente manda su propio X-Forwarded-For, se
        # descarta. Así el proyecto puede confiar en la IP que llega aquí.
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-Port \$server_port;$extra
    }
}
EOF
}

ip_publica() {
	# Servicio de metadatos de la instancia (IMDSv2, el que exigen las AMI nuevas).
	local token
	token="$(curl -fsS -m 3 -X PUT http://169.254.169.254/latest/api/token \
		-H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null || true)"
	curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $token" \
		http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || true
}

# --- Argumentos ---
imprimir=false
if [ "${1:-}" = --imprimir ]; then
	imprimir=true
	shift
fi
[ $# -ge 2 ] && [ $# -le 4 ] || uso
DOMINIO="${1,,}"
PUERTO="$2"
TAMANO="${3:-12m}"
WS="${4:-}"

# localhost solo se acepta para la prueba local (prueba-local/probar.sh).
[[ "$DOMINIO" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] ||
	{ $imprimir && [ "$DOMINIO" = localhost ]; } ||
	fallar "dominio inválido: $DOMINIO"
[[ "$PUERTO" =~ ^[0-9]+$ ]] && [ "$PUERTO" -ge 1024 ] && [ "$PUERTO" -le 65535 ] ||
	fallar "puerto inválido: $PUERTO (entre 1024 y 65535)"
[[ "$TAMANO" =~ ^[0-9]+[kKmMgG]?$ ]] || fallar "tamaño inválido: $TAMANO (p. ej. 12m)"
[ -z "$WS" ] || [ "$WS" = ws ] || fallar "cuarto argumento: escribe ws o nada"

if $imprimir; then
	generar "$DOMINIO" "$PUERTO" "$TAMANO" "$WS"
	exit 0
fi

[ "$(id -u)" -eq 0 ] || fallar "ejecútalo con sudo."
command -v nginx >/dev/null || fallar "nginx no está instalado: corre antes infra/ec2/configurar-ec2.sh."
[ -f "$CONF_GLOBAL" ] || fallar "falta $CONF_GLOBAL: corre antes infra/ec2/configurar-ec2.sh."
if [ -z "${SIN_CERTBOT:-}" ]; then
	command -v certbot >/dev/null || fallar "certbot no está instalado: corre antes infra/ec2/configurar-ec2.sh."
	[ -n "${CERTBOT_EMAIL:-}" ] || fallar "define CERTBOT_EMAIL (o SIN_CERTBOT=1 para solo HTTP)."
fi

# --- Comprobaciones del puerto (avisos, no errores: el proyecto puede desplegarse después) ---
escuchando="$(ss -Hltn "sport = :$PUERTO" 2>/dev/null | awk '{print $4}' || true)"
if [ -z "$escuchando" ]; then
	echo "Aviso: nada escucha todavía en el puerto $PUERTO; el sitio dará 502 hasta que se despliegue."
elif ! grep -qE '^127\.0\.0\.1:' <<<"$escuchando"; then
	echo "Aviso: el puerto $PUERTO escucha en: $(tr '\n' ' ' <<<"$escuchando")."
	echo "       Los proyectos deben publicarse solo en 127.0.0.1 (Jenkins en el 8080 es la excepción)."
fi

# --- Bloque server ---
info "Sitio $DOMINIO → 127.0.0.1:$PUERTO (máx. $TAMANO${WS:+, WebSockets})"
DISPONIBLE="/etc/nginx/sites-available/$DOMINIO.conf"
HABILITADO="/etc/nginx/sites-enabled/$DOMINIO.conf"
respaldo=""
if [ -f "$DISPONIBLE" ]; then
	respaldo="$(mktemp)"
	cp "$DISPONIBLE" "$respaldo"
fi
generar "$DOMINIO" "$PUERTO" "$TAMANO" "$WS" >"$DISPONIBLE"
ln -sf "$DISPONIBLE" "$HABILITADO"
if ! nginx -t; then
	if [ -n "$respaldo" ]; then
		cp "$respaldo" "$DISPONIBLE"
	else
		rm -f "$DISPONIBLE" "$HABILITADO"
	fi
	fallar "la configuración no es válida; se dejó como estaba."
fi
systemctl reload nginx
[ -z "$respaldo" ] || rm -f "$respaldo"

if [ -n "${SIN_CERTBOT:-}" ]; then
	info "Listo (solo HTTP): http://$DOMINIO"
	exit 0
fi

# --- Certificado ---
# Let's Encrypt limita los intentos fallidos (5 por hora y dominio): si el DNS aún no apunta
# aquí, mejor detenerse antes que gastar intentos.
info "Comprobando que $DOMINIO apunta a esta instancia"
ip="$(ip_publica)"
resuelve="$(getent ahostsv4 "$DOMINIO" | awk 'NR==1 {print $1}' || true)"
echo "IP pública: ${ip:-desconocida}   $DOMINIO resuelve a: ${resuelve:-nada}"
if [ -z "${FORZAR:-}" ] && { [ -z "$ip" ] || [ "$ip" != "$resuelve" ]; }; then
	fallar "$DOMINIO no apunta a esta instancia. Actualiza DuckDNS y espera un minuto (o FORZAR=1)."
fi

info "Certificado de Let's Encrypt (certbot --nginx)"
# --keep-until-expiring: si ya hay certificado vigente, solo lo vuelve a instalar en el bloque
# recién generado. --redirect: http → https.
certbot --nginx -d "$DOMINIO" \
	--non-interactive --agree-tos -m "$CERTBOT_EMAIL" \
	--redirect --keep-until-expiring
nginx -t
systemctl reload nginx

info "Listo: https://$DOMINIO"
echo "Comprueba: curl -sI https://$DOMINIO | head -n 1"
