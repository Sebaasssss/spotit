#!/usr/bin/env bash
# Configura una EC2 con Ubuntu para los proyectos del equipo, con los pasos vistos en clase:
#   1. Git            2. Docker (repo oficial)      3. usuarios en el grupo docker
#   4. Jenkins LTS con apt y systemd (puerto 8080)
# y lo que necesita una instancia compartida de 2 GB:
#   5. swap, logs y caché de Docker acotados
#   6. nginx + certbot en el host: el proxy inverso con HTTPS para todos los proyectos
#
# Sirve de dos formas (es idempotente: se puede correr varias veces sin romper nada):
#   - Como "user data" al crear la instancia (corre como root; la salida queda en
#     /var/log/cloud-init-output.log).
#   - Por SSH/PuTTY:   sudo bash infra/ec2/configurar-ec2.sh
#
# Variables opcionales:
#   SWAP_GB=4                     tamaño del swap
#   JENKINS_HEAP=512m             memoria máxima de Jenkins (Java -Xmx)
#   SITIOS="dom:puerto[:tamaño[:ws]] …" y CERTBOT_EMAIL=…
#                                 publica esos sitios con infra/proxy/agregar-sitio.sh (solo si
#                                 el script corre desde el repo y el DNS ya apunta aquí)
#
# No contiene secretos. Al final imprime versiones, IP pública y la contraseña inicial de Jenkins.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
	echo "Ejecútalo con sudo: sudo bash $0" >&2
	exit 1
fi

export DEBIAN_FRONTEND=noninteractive
# El usuario de la AMI de Ubuntu. Por SSH con sudo se toma SUDO_USER.
USUARIO="${SUDO_USER:-ubuntu}"
[ "$USUARIO" = root ] && USUARIO=ubuntu
SWAP_GB="${SWAP_GB:-4}"
JENKINS_HEAP="${JENKINS_HEAP:-512m}"
JENKINS_HOME=/var/lib/jenkins
DIR_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

paso() { printf '\n========== %s ==========\n' "$*"; }

# ---------------------------------------------------------------------------
paso "1. Actualizar paquetes e instalar Git"
sudo apt update
sudo apt install -y git

# ---------------------------------------------------------------------------
paso "2. Docker desde el repositorio oficial"
sudo apt install -y ca-certificates curl gnupg lsb-release
sudo install -m 0755 -d /etc/apt/keyrings
if [ ! -s /etc/apt/keyrings/docker.asc ]; then
	sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
	sudo chmod a+r /etc/apt/keyrings/docker.asc
fi
if [ ! -f /etc/apt/sources.list.d/docker.list ]; then
	# Comando de la clase tal cual (lee VERSION_CODENAME de /etc/os-release de la instancia).
	# shellcheck source=/dev/null
	echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" |
		sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
fi
sudo apt update
sudo apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
sudo systemctl enable --now docker

# ---------------------------------------------------------------------------
paso "3. Usuario $USUARIO en el grupo docker"
# En clase: sudo usermod -aG docker $USER y volver a entrar. Aquí $USER sería root (user data),
# por eso se usa el usuario de la AMI. Hay que cerrar la sesión SSH y volver a entrar.
sudo usermod -aG docker "$USUARIO"

# ---------------------------------------------------------------------------
paso "4. Jenkins LTS (apt + systemd)"
sudo apt install -y fontconfig openjdk-21-jre
if [ ! -s /etc/apt/keyrings/jenkins-keyring.asc ]; then
	sudo wget -O /etc/apt/keyrings/jenkins-keyring.asc \
		https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key
fi
if [ ! -f /etc/apt/sources.list.d/jenkins.list ]; then
	echo "deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc]" \
		https://pkg.jenkins.io/debian-stable binary/ | sudo tee /etc/apt/sources.list.d/jenkins.list >/dev/null
fi
sudo apt update
sudo apt install -y jenkins
# Añadido a la clase: Jenkins ejecuta el pipeline (docker build y docker compose), así que
# también va en el grupo docker. RIESGO: estar en ese grupo equivale a ser root en el host
# (puede montar / en un contenedor). Mitigaciones en docs/despliegue.md §5: solo ramas del
# repo propio, nunca PR de forks, admin con contraseña fuerte y Jenkins actualizado.
sudo usermod -aG docker jenkins

# Memoria: Jenkins comparte 2 GB con los proyectos. Se fija el máximo de Java y un solo
# ejecutor, para que nunca compilen dos ramas (ni dos proyectos) a la vez.
sudo install -d /etc/systemd/system/jenkins.service.d
printf '[Service]\nEnvironment="JAVA_OPTS=-Djava.awt.headless=true -Xmx%s"\n' "$JENKINS_HEAP" |
	sudo tee /etc/systemd/system/jenkins.service.d/memoria.conf >/dev/null
sudo install -d -o jenkins -g jenkins "$JENKINS_HOME/init.groovy.d"
sudo tee "$JENKINS_HOME/init.groovy.d/un-ejecutor.groovy" >/dev/null <<'EOF'
// Lo instala infra/ec2/configurar-ec2.sh: un solo build a la vez en esta instancia de 2 GB.
import jenkins.model.Jenkins
Jenkins.get().setNumExecutors(1)
Jenkins.get().save()
EOF
sudo chown jenkins:jenkins "$JENKINS_HOME/init.groovy.d/un-ejecutor.groovy"
sudo systemctl daemon-reload
sudo systemctl enable jenkins
# Se reinicia para que tome el grupo docker y la memoria.
sudo systemctl restart jenkins

# ---------------------------------------------------------------------------
paso "5. Swap, logs y caché de Docker"

# Swap: con Jenkins, dos entornos de SpotIt y otro proyecto, los builds de Node se quedan
# sin memoria en 2 GB y el proceso muere sin aviso. Necesita disco: crea la instancia con 30 GB.
if ! swapon --show | grep -q '^/swapfile'; then
	sudo fallocate -l "${SWAP_GB}G" /swapfile
	sudo chmod 600 /swapfile
	sudo mkswap /swapfile
	sudo swapon /swapfile
	grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi
# Usar el swap solo cuando haga falta (por defecto 60).
echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/99-swappiness.conf >/dev/null
sudo sysctl -q -p /etc/sysctl.d/99-swappiness.conf

# Logs de los contenedores rotados y caché de build con tope, para no llenar el disco.
if [ ! -f /etc/docker/daemon.json ]; then
	sudo tee /etc/docker/daemon.json >/dev/null <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" },
  "builder": { "gc": { "enabled": true, "defaultKeepStorage": "3GB" } }
}
EOF
	sudo systemctl restart docker
else
	echo "/etc/docker/daemon.json ya existe; no se modifica."
fi

# ---------------------------------------------------------------------------
paso "6. nginx + certbot (proxy inverso con HTTPS para todos los proyectos)"
sudo apt install -y nginx certbot python3-certbot-nginx

# Ajustes comunes a todos los sitios. El map lo usan los sitios con WebSockets.
sudo tee /etc/nginx/conf.d/spotit-proxy.conf >/dev/null <<'EOF'
# Lo instala infra/ec2/configurar-ec2.sh. Común a todos los sitios del proxy.
server_tokens off;

map $http_upgrade $connection_upgrade {
    default upgrade;
    ''      close;
}
EOF

# Peticiones por IP o con un dominio que no está configurado: se cierran sin respuesta, en
# lugar de mostrar la página de bienvenida de nginx o el primer proyecto.
sudo rm -f /etc/nginx/sites-enabled/default
sudo tee /etc/nginx/sites-available/00-por-defecto.conf >/dev/null <<'EOF'
# Lo instala infra/ec2/configurar-ec2.sh.
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    return 444;
}
EOF
sudo ln -sf /etc/nginx/sites-available/00-por-defecto.conf /etc/nginx/sites-enabled/00-por-defecto.conf
sudo nginx -t
sudo systemctl enable --now nginx
sudo systemctl reload nginx
# El paquete de certbot trae un timer de systemd que renueva los certificados dos veces al día
# y recarga nginx. Se deja activo explícitamente.
sudo systemctl enable --now certbot.timer

if [ -n "${SITIOS:-}" ]; then
	AGREGAR="$DIR_SCRIPT/../proxy/agregar-sitio.sh"
	if [ -f "$AGREGAR" ]; then
		for sitio in $SITIOS; do
			IFS=: read -r dom puerto tamano ws <<<"$sitio"
			bash "$AGREGAR" "$dom" "$puerto" "${tamano:-12m}" ${ws:+"$ws"} ||
				echo "No se pudo publicar $dom; revisa el DNS y vuelve a correr agregar-sitio.sh."
		done
	else
		echo "SITIOS definido, pero no está infra/proxy/agregar-sitio.sh junto a este script"
		echo "(¿corrió como user data?). Clona el repo y usa agregar-sitio.sh para cada sitio."
	fi
fi

# ---------------------------------------------------------------------------
paso "Resumen"
# IP pública por el servicio de metadatos de la instancia. IMDSv2 (con token) porque las
# AMI nuevas lo exigen; si no responde, se muestra "desconocida".
TOKEN="$(curl -fsS -m 3 -X PUT http://169.254.169.254/latest/api/token \
	-H 'X-aws-ec2-metadata-token-ttl-seconds: 60' 2>/dev/null || true)"
IP="$(curl -fsS -m 3 -H "X-aws-ec2-metadata-token: $TOKEN" \
	http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null || echo desconocida)"

echo "git:            $(git --version)"
echo "docker:         $(docker --version)"
echo "docker compose: $(docker compose version)"
echo "java:           $(java -version 2>&1 | head -n 1)"
echo "jenkins:        $(jenkins --version 2>/dev/null || dpkg-query -W -f='${Version}' jenkins)"
echo "nginx:          $(nginx -v 2>&1)"
echo "certbot:        $(certbot --version 2>&1)"
echo "renovación:     $(systemctl is-active certbot.timer) (certbot.timer)"
echo "swap:           $(swapon --show --noheadings | awk '{print $1, $3}')"
echo "disco /:        $(df -h / | awk 'NR==2 {print $4 " libres de " $2}')"
echo
echo "IP pública:     $IP"
echo "Jenkins:        http://$IP:8080"
for _ in $(seq 1 30); do
	[ -f "$JENKINS_HOME/secrets/initialAdminPassword" ] && break
	sleep 2
done
if [ -f "$JENKINS_HOME/secrets/initialAdminPassword" ]; then
	echo "Contraseña inicial de Jenkins: $(sudo cat "$JENKINS_HOME/secrets/initialAdminPassword")"
else
	echo "Contraseña inicial: aún no existe; luego: sudo cat $JENKINS_HOME/secrets/initialAdminPassword"
fi
echo
echo "Siguiente:"
echo "  1. Cierra la sesión SSH y vuelve a entrar para que $USUARIO use docker sin sudo."
echo "  2. Apunta los subdominios de DuckDNS a $IP y publica cada uno:"
echo "     sudo CERTBOT_EMAIL=tu@correo bash infra/proxy/agregar-sitio.sh <dominio> <puerto>"
echo "  3. Configura Jenkins (docs/despliegue.md §5)."
