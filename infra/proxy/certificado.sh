#!/usr/bin/env bash
# Funciones del certificado compartido. Las cargan agregar-sitio.sh y quitar-sitio.sh (no se
# ejecuta solo).
#
# Todos los dominios de la instancia (los dos proyectos del equipo, sus entornos y, si se
# publica, Jenkins) van en UN SOLO certificado de Let's Encrypt, llamado $CERT_NOMBRE: una sola
# configuración HTTPS para todas las apps. Agregar o quitar un dominio vuelve a emitirlo con
# la lista completa.
#
# Riesgo de un certificado compartido: Let's Encrypt valida TODOS los dominios en cada emisión
# y renovación. Si uno deja de apuntar a la instancia (p. ej. alguien no actualizó su DuckDNS
# tras reiniciar el laboratorio), falla la renovación de todos. Por eso, antes de pedir el
# certificado se comprueba el DNS de cada dominio, y quitar-sitio.sh saca uno que ya no se use.

CERT_NOMBRE="${CERT_NOMBRE:-equipo}"

ip_publica() {
	# Servicio de metadatos de la instancia (IMDSv2, el que exigen las AMI nuevas).
	local token
	token="$(curl -fsS -m 3 -X PUT http://169.254.169.254/latest/api/token \
		-H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null || true)"
	curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $token" \
		http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || true
}

# Dominios que tiene hoy el certificado compartido (uno por línea; nada si no existe).
dominios_del_certificado() {
	certbot certificates --cert-name "$CERT_NOMBRE" 2>/dev/null |
		sed -n 's/^ *Domains: //p' | tr ' ' '\n' | sed '/^$/d'
}

# Comprueba que cada dominio resuelve a la IP pública de esta instancia. Let's Encrypt limita
# los intentos fallidos (5 por hora y dominio): mejor detenerse antes que gastarlos.
comprobar_dns() {
	local ip dominio resuelve malos=()
	ip="$(ip_publica)"
	echo "IP pública de la instancia: ${ip:-desconocida}"
	for dominio in "$@"; do
		resuelve="$(getent ahostsv4 "$dominio" | awk 'NR==1 {print $1}' || true)"
		printf '  %-40s → %s\n' "$dominio" "${resuelve:-nada}"
		if [ -z "$ip" ] || [ "$ip" != "$resuelve" ]; then
			malos+=("$dominio")
		fi
	done
	if [ "${#malos[@]}" -gt 0 ] && [ -z "${FORZAR:-}" ]; then
		fallar "no apuntan a esta instancia: ${malos[*]}. Actualiza DuckDNS (o quita el dominio con quitar-sitio.sh) y vuelve a intentar; FORZAR=1 omite esta comprobación."
	fi
}

# Emite (o vuelve a instalar) el certificado compartido con exactamente esta lista de dominios
# y lo instala en el bloque server de cada uno, con redirección http → https.
emitir_certificado() {
	local argumentos=() dominio
	for dominio in "$@"; do
		argumentos+=(-d "$dominio")
	done
	[ -n "${CERTBOT_EMAIL:-}" ] || fallar "define CERTBOT_EMAIL (correo para los avisos de Let's Encrypt)."
	# --cert-name fija el nombre y reemplaza su lista de dominios; --keep-until-expiring: si la
	# lista no cambió y sigue vigente, solo lo reinstala en los bloques (no pide uno nuevo).
	certbot --nginx --cert-name "$CERT_NOMBRE" "${argumentos[@]}" \
		--non-interactive --agree-tos -m "$CERTBOT_EMAIL" \
		--redirect --keep-until-expiring
	nginx -t
	systemctl reload nginx
}
