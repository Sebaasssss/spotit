#!/usr/bin/env bash
# Configura una EC2 con Ubuntu para los proyectos del equipo, con los pasos vistos en clase:
#   1. Git            2. Docker (repo oficial)      3. usuarios en el grupo docker
#   4. Jenkins LTS con apt y systemd (puerto 8080), con la «configuración importante» de la
#      unidad 3: /tmp como tmpfs de 2 GB para que los ejecutores no queden offline
# y lo que necesita una instancia compartida de 2 GB:
#   5. swap, logs y caché de Docker acotados
# El proxy inverso (nginx + certbot) no se instala en el host: corre en Docker
# (infra/proxy/proxy.sh), igual que los proyectos.
#
# Sirve de dos formas (es idempotente: se puede correr varias veces sin romper nada):
#   - Como "user data" al crear la instancia (corre como root; la salida queda en
#     /var/log/cloud-init-output.log).
#   - Por SSH/PuTTY:   sudo bash infra/ec2/configurar-ec2.sh
#
# Variables opcionales:
#   SWAP_GB=4                     tamaño del swap
#   JENKINS_HEAP=512m             memoria máxima de Jenkins (Java -Xmx)
#   TMP_SIZE=2G                   tamaño del /tmp en memoria (mínimo 1G para los ejecutores)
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
TMP_SIZE="${TMP_SIZE:-2G}"
JENKINS_HOME=/var/lib/jenkins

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
# (puede montar / en un contenedor). Mitigaciones en docs/despliegue.md §7: solo ramas del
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

# «CONFIGURACIÓN IMPORTANTE» (Notion, unidad 3): Jenkins marca sus ejecutores como offline si
# /tmp tiene menos de 1 GB libre. Se monta /tmp como tmpfs de 2 GB, permanente con una unidad
# de systemd. Un tmpfs solo ocupa la memoria que de verdad usa (y puede ir al swap).
sudo tee /etc/systemd/system/tmp.mount >/dev/null <<EOF
[Unit]
Description=Temporary Directory
Before=local-fs.target

[Mount]
What=tmpfs
Where=/tmp
Type=tmpfs
Options=mode=1777,nosuid,nodev,size=$TMP_SIZE

[Install]
WantedBy=local-fs.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable tmp.mount
if findmnt -n -o FSTYPE /tmp | grep -q tmpfs; then
	sudo mount -o "remount,size=$TMP_SIZE" /tmp
else
	sudo systemctl start tmp.mount
fi
df -h /tmp

sudo systemctl enable jenkins
# Se reinicia para que tome el grupo docker, la memoria y el /tmp nuevo.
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
echo "/tmp:           $(df -h /tmp | awk 'NR==2 {print $2 " (" $1 ")"}')"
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
echo "Siguiente (docs/despliegue.md):"
echo "  1. Cierra la sesión SSH y vuelve a entrar para que $USUARIO use docker sin sudo."
echo "  2. IP elástica asociada a esta instancia y el dominio de DuckDNS apuntando a ella."
echo "  3. Proxy con HTTPS: copia infra/proxy/.env.example a infra/proxy/.env, rellénalo y corre"
echo "     bash infra/proxy/proxy.sh iniciar   y después   bash infra/proxy/proxy.sh certificado"
echo "  4. Jenkins: los dos pipelines (test y prod) y el webhook (docs/despliegue.md §7)."
