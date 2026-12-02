#!/usr/bin/env bash
# Publica un proyecto de la EC2 por HTTPS: crea su bloque `server` en el nginx del host, que
# reenvía a 127.0.0.1:<puerto>, y añade el dominio al certificado compartido de Let's Encrypt.
#
# Un sitio por dominio (un subdominio de DuckDNS por proyecto y entorno). Todos los
# proyectos comparten este mismo nginx y UN SOLO certificado con todos los dominios: es la
# única configuración HTTPS (ver certificado.sh). Para sacar un dominio: quitar-sitio.sh.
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
#   FORZAR=1       pide el certificado aunque algún dominio no resuelva a esta instancia
#   CERT_NOMBRE    nombre del certificado compartido (por defecto "equipo")
#
# Es idempotente: volver a correrlo regenera el bloque y vuelve a instalar el certificado
# (no pide uno nuevo si la lista de dominios no cambió y sigue vigente). La renovación la
# hace sola el timer de certbot (systemctl list-timers certbot.timer).
set -euo pipefail

DIR_PROXY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_GLOBAL=/etc/nginx/conf.d/spotit-proxy.conf

fallar() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}
info() { printf '\n==> %s\n' "$*"; }

uso() {
	sed -n '10,18p' "$0" | sed 's/^# \{0,1\}//' >&2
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

# shellcheck source=infra/proxy/certificado.sh
. "$DIR_PROXY/certificado.sh"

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

# --- Certificado compartido: los dominios que ya tenía más este ---
dominios=()
while IFS= read -r d; do
	[ "$d" = "$DOMINIO" ] || dominios+=("$d")
done < <(dominios_del_certificado)
dominios+=("$DOMINIO")

info "Comprobando el DNS de los ${#dominios[@]} dominios del certificado $CERT_NOMBRE"
comprobar_dns "${dominios[@]}"

info "Certificado compartido $CERT_NOMBRE (certbot --nginx)"
emitir_certificado "${dominios[@]}"

info "Listo: https://$DOMINIO"
echo "Dominios del certificado $CERT_NOMBRE: ${dominios[*]}"
echo "Comprueba: curl -sI https://$DOMINIO | head -n 1"
