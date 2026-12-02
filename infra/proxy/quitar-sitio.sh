#!/usr/bin/env bash
# Saca un dominio del proxy: borra su bloque `server` del nginx del host y vuelve a emitir el
# certificado compartido sin él. Úsalo cuando un subdominio ya no se usa o deja de apuntar a
# la instancia: mientras siga en el certificado, su fallo impide renovar el de todos.
#
# Uso:
#   sudo CERTBOT_EMAIL=tu@correo infra/proxy/quitar-sitio.sh <dominio>
#
# Variables: CERTBOT_EMAIL (obligatoria si quedan otros dominios), CERT_NOMBRE (por defecto
# "equipo"), FORZAR=1 (omite la comprobación de DNS de los dominios que quedan).
set -euo pipefail

DIR_PROXY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fallar() {
	printf 'ERROR: %s\n' "$*" >&2
	exit 1
}
info() { printf '\n==> %s\n' "$*"; }

# shellcheck source=infra/proxy/certificado.sh
. "$DIR_PROXY/certificado.sh"

[ $# -eq 1 ] || fallar "uso: $0 <dominio>"
DOMINIO="${1,,}"
[ "$(id -u)" -eq 0 ] || fallar "ejecútalo con sudo."

# Primero el certificado: los bloques de los demás dominios siguen apuntando a él.
quedan=()
estaba=false
while IFS= read -r d; do
	if [ "$d" = "$DOMINIO" ]; then
		estaba=true
	else
		quedan+=("$d")
	fi
done < <(dominios_del_certificado)

if ! $estaba; then
	echo "$DOMINIO no está en el certificado $CERT_NOMBRE."
elif [ "${#quedan[@]}" -eq 0 ]; then
	info "Era el único dominio: se borra el certificado $CERT_NOMBRE"
	certbot delete --cert-name "$CERT_NOMBRE" --non-interactive
else
	info "Certificado $CERT_NOMBRE sin $DOMINIO: ${quedan[*]}"
	comprobar_dns "${quedan[@]}"
	emitir_certificado "${quedan[@]}"
fi

info "Bloque server de $DOMINIO"
rm -f "/etc/nginx/sites-enabled/$DOMINIO.conf" "/etc/nginx/sites-available/$DOMINIO.conf"
nginx -t
systemctl reload nginx

info "Listo: $DOMINIO ya no se publica"
