#!/usr/bin/env bash
# Configura una EC2 con Ubuntu para SpotIt, con los mismos pasos y comandos vistos en clase:
#   1. Git            2. Docker (repo oficial)      3. usuarios en el grupo docker
#   4. Jenkins LTS con apt y systemd (puerto 8080)
#
# Sirve de dos formas (es idempotente: se puede correr varias veces sin romper nada):
#   - Como "user data" al crear la instancia (corre como root; la salida queda en
#     /var/log/cloud-init-output.log).
#   - Por SSH/PuTTY:   sudo bash infra/ec2/configurar-ec2.sh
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
DIR_APP=/opt/spotit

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
# Añadido a la clase: Jenkins ejecuta el pipeline (docker build, compose y el despliegue),
# así que también va en el grupo docker. Se reinicia para que tome el grupo nuevo.
sudo usermod -aG docker jenkins
sudo systemctl enable jenkins
sudo systemctl restart jenkins

# ---------------------------------------------------------------------------
paso "5. Extras para SpotIt (no estaban en la clase; ver docs/despliegue.md)"

# Swap de 2 GB: Jenkins + Docker + builds de Node se quedan sin memoria en instancias de
# 1–2 GB (t2.micro, t3.small) y el proceso muere sin aviso.
if ! swapon --show | grep -q '^/swapfile'; then
	sudo fallocate -l 2G /swapfile
	sudo chmod 600 /swapfile
	sudo mkswap /swapfile
	sudo swapon /swapfile
	grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab >/dev/null
fi

# Carpeta del despliegue: la usa infra/ec2/desplegar.sh, que corre como el usuario jenkins.
# Dueño jenkins; el .env (600) también será de jenkins, que es quien ejecuta el compose.
sudo install -d -m 750 -o jenkins -g jenkins "$DIR_APP"
# El usuario de la AMI puede entrar a mirar (grupo jenkins) sin ser dueño.
sudo usermod -aG jenkins "$USUARIO"

# Deploy key de solo lectura para clonar el repo privado como jenkins. La llave privada se
# queda en el servidor; la pública se imprime al final para pegarla en GitHub
# (Settings → Deploy keys, sin permiso de escritura).
JENKINS_HOME=/var/lib/jenkins
LLAVE="$JENKINS_HOME/.ssh/spotit_deploy"
if [ ! -f "$LLAVE" ]; then
	sudo -u jenkins mkdir -p "$JENKINS_HOME/.ssh"
	sudo -u jenkins chmod 700 "$JENKINS_HOME/.ssh"
	sudo -u jenkins ssh-keygen -t ed25519 -N '' -C "spotit-deploy@$(hostname)" -f "$LLAVE" >/dev/null
fi
if ! sudo -u jenkins grep -q 'spotit_deploy' "$JENKINS_HOME/.ssh/config" 2>/dev/null; then
	printf 'Host github.com\n  IdentityFile %s\n  IdentitiesOnly yes\n' "$LLAVE" |
		sudo -u jenkins tee -a "$JENKINS_HOME/.ssh/config" >/dev/null
	sudo -u jenkins chmod 600 "$JENKINS_HOME/.ssh/config"
fi
sudo -u jenkins sh -c "ssh-keyscan -t ed25519 github.com >> '$JENKINS_HOME/.ssh/known_hosts' 2>/dev/null"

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
echo "swap:           $(swapon --show --noheadings | awk '{print $1, $3}')"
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
echo "Deploy key (pégala en GitHub → Settings → Deploy keys, solo lectura):"
sudo cat "$LLAVE.pub"
echo
echo "Siguiente: cierra la sesión SSH y vuelve a entrar para que $USUARIO use docker sin sudo."
