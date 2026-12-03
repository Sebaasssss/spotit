#!/usr/bin/env bash
# Revisa la instancia compartida y deja evidencia de que cumple la rúbrica: qué proyectos
# corren, que ningún contenedor publica puertos fuera de 127.0.0.1, qué escucha el host hacia
# fuera (solo 22, 80, 443 y 8080), memoria, disco, el certificado compartido y el HTTPS de
# cada dominio. Solo lee: no cambia nada.
#
# Uso (en la EC2):   bash infra/ec2/revisar-instancia.sh   (con un usuario del grupo docker)
#   En local (Git Bash) también corre: lo que no exista (ss, el proxy) se salta con aviso.
#
# Sale con 1 si encuentra un problema (algo publicado fuera de 127.0.0.1, un puerto del host
# que no debería escuchar o un dominio sin HTTPS); con 0 si todo está bien.
set -uo pipefail

DIR_PROXY="$(cd "$(dirname "${BASH_SOURCE[0]}")/../proxy" && pwd)"
proxy=(docker compose --project-directory "$DIR_PROXY" -f "$DIR_PROXY/docker-compose.yml")
# Puertos que pueden escuchar hacia fuera en el host: SSH, nginx (80/443) y Jenkins.
PERMITIDOS_HOST="22 80 443 8080"
problemas=0

titulo() { printf '\n=== %s ===\n' "$*"; }
mal() {
	printf 'PROBLEMA: %s\n' "$*"
	problemas=$((problemas + 1))
}
hay() { command -v "$1" >/dev/null 2>&1; }

titulo "Instancia"
echo "Fecha:   $(date '+%Y-%m-%d %H:%M:%S %Z')"
echo "Equipo:  $(hostname)"
if hay free; then
	free -m | awk 'NR==1 || /^Mem|^Swap/'
fi
hay df && df -h / | awk 'NR==2 {print "Disco /: " $4 " libres de " $2 " (" $5 " usado)"}'

titulo "Proyectos de Docker Compose"
docker compose ls

titulo "Puertos publicados por contenedores (deben ser solo 127.0.0.1)"
while IFS=$'\t' read -r nombre puertos; do
	[ -n "$puertos" ] || continue
	echo "$nombre  $puertos"
	# Un puerto publicado se ve como «IP:puerto->interno/tcp»; sin IP o con 0.0.0.0/:: está abierto.
	for p in ${puertos//,/ }; do
		case "$p" in
			*'->'*)
				case "$p" in
					127.0.0.1:*) ;;
					*) mal "$nombre publica $p (solo se permite 127.0.0.1)" ;;
				esac
				;;
		esac
	done
done < <(docker ps --format '{{.Names}}\t{{.Ports}}')

titulo "Puertos que escucha el host hacia fuera (permitidos: $PERMITIDOS_HOST)"
if hay ss; then
	while read -r direccion; do
		puerto="${direccion##*:}"
		ip="${direccion%:*}"
		case "$ip" in
			127.* | '[::1]' | '[::ffff:127.0.0.1]') continue ;;
		esac
		if [[ " $PERMITIDOS_HOST " == *" $puerto "* ]]; then
			echo "ok  $direccion"
		else
			mal "el host escucha en $direccion (fuera de $PERMITIDOS_HOST)"
		fi
	done < <(ss -Hltn | awk '{print $4}' | sort -u)
	echo "Recuerda: el grupo de seguridad de AWS debe abrir solo $PERMITIDOS_HOST."
else
	echo "ss no está disponible aquí (solo en la EC2)."
fi

titulo "Memoria por contenedor"
docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.MemPerc}}'

titulo "Proxy (nginx + certbot en Docker) y certificado"
dominios=()
if [ -n "$("${proxy[@]}" ps -q nginx 2>/dev/null)" ]; then
	"${proxy[@]}" ps
	[ "$(docker inspect -f '{{.State.Running}}' "$("${proxy[@]}" ps -q nginx)")" = true ] ||
		mal "el nginx del proxy no está corriendo"
	if [ -n "$("${proxy[@]}" ps -q certbot)" ]; then
		echo "Renovación: el servicio certbot corre (certbot renew cada 12 h)."
	else
		mal "el servicio certbot no corre: el certificado no se renovará solo (proxy.sh certificado)"
	fi
	salida="$("${proxy[@]}" run --rm --no-deps --entrypoint certbot certbot certificates 2>/dev/null || true)"
	echo "$salida" | sed -n 's/^ *\(Certificate Name\|Domains\|Expiry Date\):/\1:/p'
	read -r -a dominios <<<"$(echo "$salida" | sed -n 's/^ *Domains: //p' | head -n 1)"
	[ "${#dominios[@]}" -gt 0 ] || mal "el proxy no tiene certificado (bash infra/proxy/proxy.sh certificado)"
	[ "${#dominios[@]}" -le 1 ] || [ "$(echo "$salida" | grep -c 'Certificate Name')" -eq 1 ] ||
		mal "hay más de un certificado: debe ser uno solo para todos los nombres"
else
	echo "El proxy no está levantado aquí (en la EC2: bash infra/proxy/proxy.sh iniciar)."
fi

if [ "${#dominios[@]}" -gt 0 ]; then
	titulo "HTTPS de cada dominio"
	for d in "${dominios[@]}"; do
		codigo="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "https://$d/" || true)"
		redirige="$(curl -s -o /dev/null -m 10 -w '%{http_code}' "http://$d/" || true)"
		case "$codigo" in
			2?? | 3??) echo "ok  https://$d → $codigo (http → $redirige)" ;;
			*) mal "https://$d responde ${codigo:-sin respuesta}" ;;
		esac
	done
fi

titulo "Resultado"
if [ "$problemas" -eq 0 ]; then
	echo "Sin problemas."
	exit 0
fi
echo "$problemas problema(s). Revisa las líneas PROBLEMA de arriba."
exit 1
