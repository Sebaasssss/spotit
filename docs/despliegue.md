# Despliegue de SpotIt en AWS (EC2 + Docker + Jenkins)

Guía paso a paso para llevar SpotIt a una instancia EC2 con Ubuntu, siguiendo el método visto en la materia: SSH (`.pem`) o PuTTY (`.ppk`), Docker desde el repositorio oficial, Jenkins LTS con apt y un webhook de GitHub. **Todavía no se ha desplegado nada**: este documento y los archivos de `infra/` describen cómo se hará.

Archivos:

| Archivo | Para qué |
|---|---|
| [`infra/ec2/configurar-ec2.sh`](../infra/ec2/configurar-ec2.sh) | Prepara la instancia (Git, Docker, Jenkins). Idempotente; sirve como *user data* o por SSH. |
| [`infra/ec2/desplegar.sh`](../infra/ec2/desplegar.sh) | Trae `prod`, levanta el compose base, espera a que esté sano. Lo usa Jenkins. |
| [`Jenkinsfile`](../Jenkinsfile) | Pipeline Multibranch: CI en todas las ramas, despliegue solo en `prod`. |
| [`docker-compose.yml`](../docker-compose.yml) | Servicios, redes con alias, volúmenes y `caddy` (perfil `https`). |
| [`infra/caddy/Caddyfile`](../infra/caddy/Caddyfile) | HTTPS automático con Let's Encrypt. |
| [`infra/docker-manual.sh`](../infra/docker-manual.sh) | La misma arquitectura sin Compose, con los comandos de clase. |

## 1. Arquitectura

```mermaid
flowchart TB
  usuario(["Navegador / PWA"])
  github(["GitHub<br/>webhook push"])

  subgraph ec2["EC2 Ubuntu — grupo de seguridad: 22 (tu IP), 80, 443, 8080"]
    jenkins["Jenkins LTS (apt + systemd)<br/>:8080"]
    subgraph docker["Docker"]
      caddy["caddy<br/>:80 y :443 → web:8080"]
      subgraph publica["red spotit-publica"]
        web["frontend · alias web<br/>nginx :8080 (host 127.0.0.1:8081)"]
      end
      api["backend · alias api<br/>gunicorn :8000"]
      worker["push-worker<br/>enviar_push --loop"]
      subgraph datos["red spotit-datos (internal: sin salida)"]
        db[("db · alias basedatos<br/>PostgreSQL 16 :5432")]
      end
      pgdata[("volumen pgdata")]
      media[("volumen media")]
      certs[("caddy_data / caddy_config")]
    end
  end

  push(["Servicios de push<br/>FCM · Apple · Mozilla"])

  usuario -- "HTTPS 443" --> caddy
  github -- "http://IP:8080/github-webhook/" --> jenkins
  jenkins -- "desplegar.sh (solo prod)" --> docker
  caddy --> web
  web -- "/api → api:8000" --> api
  api -- "basedatos:5432" --> db
  worker -- "basedatos:5432" --> db
  worker -- "HTTPS" --> push
  db --- pgdata
  api --- media
  web -. "solo lectura" .- media
  caddy --- certs
```

- `spotit-publica`: `caddy`, `frontend` (alias `web`), `backend` (alias `api`) y `push-worker`. Tiene salida a internet (el worker la necesita para enviar los avisos).
- `spotit-datos` (`internal: true`): `db` (alias `basedatos`), `backend` y `push-worker`. Sin salida a internet y sin puertos publicables: la base nunca queda expuesta.
- Compose antepone el nombre del proyecto a las redes (`spotit_spotit-publica`, `spotit_spotit-datos`); así el CI (`-p spotit-ci-N`) tiene redes propias y su `basedatos` nunca se mezcla con el de producción. `docker-manual.sh` crea `spotit-publica` y `spotit-datos` tal cual.

### Puertos de la instancia

| Puerto | Qué | Abierto a |
|---|---|---|
| 22 | SSH | **Solo tu IP** |
| 8080 | Jenkins (en el host, con apt) | Internet o tu IP + rangos de webhooks de GitHub (ver §5) |
| 80 | Caddy: reto de Let's Encrypt y redirección a HTTPS | Internet |
| 443 | Caddy: la app (HTTPS) | Internet |
| 8081 | nginx del frontend, publicado solo en `127.0.0.1` | Nadie de fuera (no va en el grupo de seguridad) |
| 8000 | backend | **Nunca** (no se publica en el host) |
| 5432 | PostgreSQL | **Nunca** (red interna) |

El conflicto Jenkins ↔ nginx se resuelve así: el contenedor de nginx sigue escuchando en el 8080 **por dentro**, pero en la EC2 se publica en `HTTP_BIND=127.0.0.1` y `HTTP_PORT=8081`; Caddy lo alcanza por la red (`web:8080`). En desarrollo nada cambia (`0.0.0.0:8080`).

## 2. Crear la instancia

1. **AMI:** Ubuntu Server 24.04 LTS (64 bits, x86).
2. **Tipo:** `t3.small` (2 vCPU, 2 GB). En AWS Academy pueden estar restringidos algunos tipos; si solo se permite `t2.micro` (1 GB), cuenta con el swap de 2 GB que crea el script y evita builds en paralelo (el `Jenkinsfile` ya usa `disableConcurrentBuilds`, pero varias ramas pueden coincidir: dispara una a la vez). Disco: 20–30 GB gp3 (imágenes de Docker y Jenkins).
3. **Par de llaves:** crea uno nuevo. `.pem` para SSH (Linux, macOS, PowerShell) o `.ppk` para PuTTY. Guárdalo fuera del repo; no se puede volver a descargar.
4. **Grupo de seguridad** (reglas de entrada; por defecto solo trae el 22):

   | Tipo | Puerto | Origen |
   |---|---|---|
   | SSH | 22 | Mi IP |
   | TCP personalizado | 8080 | 0.0.0.0/0 (o tu IP + rangos de GitHub, ver §5) |
   | HTTP | 80 | 0.0.0.0/0 |
   | HTTPS | 443 | 0.0.0.0/0 |

   **Nunca** abras 5432 ni 8000.
5. **User data** (opcional): en *Advanced details → User data* pega el contenido de `infra/ec2/configurar-ec2.sh`. Corre como root al primer arranque; la salida queda en `/var/log/cloud-init-output.log`.

### IP pública, IP elástica y DuckDNS

- Crea un subdominio gratis en <https://www.duckdns.org> (p. ej. `spotit-xxx.duckdns.org`). El **token** de DuckDNS es secreto: no va al repo.
- **Con IP elástica** (EC2 → Elastic IPs → Allocate → Associate): apunta DuckDNS a esa IP una vez y listo.
- **Si el laboratorio no permite IP elástica** (AWS Academy cambia la IP pública cada vez que se reinicia el laboratorio), tras cada arranque:
  1. Actualiza DuckDNS con la IP nueva desde el servidor (el token en un archivo `600`, nunca en el repo):
     ```sh
     echo 'TU_TOKEN' | sudo tee /etc/duckdns.token >/dev/null && sudo chmod 600 /etc/duckdns.token
     curl -s "https://www.duckdns.org/update?domains=spotit-xxx&token=$(sudo cat /etc/duckdns.token)&ip="
     ```
     (`ip=` vacío: DuckDNS toma la IP de quien llama). Puedes dejarlo en el `crontab` de root cada 5 minutos.
  2. **Jenkins cambia de URL** (`http://IP_NUEVA:8080`): actualiza *Manage Jenkins → System → Jenkins URL*.
  3. **El webhook de GitHub deja de llegar**: edita su *Payload URL* con la IP nueva (o usa `http://spotit-xxx.duckdns.org:8080/github-webhook/`, que sigue valiendo tras actualizar DuckDNS).
  4. La app sigue en `https://spotit-xxx.duckdns.org`: el certificado es del dominio, no de la IP.

## 3. Conectarse

```sh
chmod 400 spotit.pem
ssh -i spotit.pem ubuntu@IP_PUBLICA
```

Con PuTTY: *Session → Host* `ubuntu@IP_PUBLICA`, *Connection → SSH → Auth → Credentials* el `.ppk`.

## 4. Configurar la EC2 (`configurar-ec2.sh`)

Si no lo pusiste como *user data*:

```sh
git clone https://github.com/TU_USUARIO/spotit.git /tmp/spotit-setup   # o copia el script con scp
sudo bash /tmp/spotit-setup/infra/ec2/configurar-ec2.sh
exit    # vuelve a entrar para que ubuntu use docker sin sudo
```

Hace, en el orden de la clase: `apt update` + Git; Docker desde el repo oficial (llave en `/etc/apt/keyrings/docker.asc`, `docker.list`, `docker-ce … docker-compose-plugin`); `usermod -aG docker` para `ubuntu`; Jenkins LTS (`fontconfig openjdk-21-jre`, llave `jenkins.io-2026.key`, repo `debian-stable`, `systemctl`). Añadidos comentados en el script: `jenkins` en el grupo `docker`, 2 GB de swap, `/opt/spotit` (dueño `jenkins`) y una *deploy key*. Al final imprime versiones, IP, contraseña inicial de Jenkins y la llave pública.

## 5. Jenkins

1. Abre `http://IP_PUBLICA:8080` y pega la contraseña inicial (`sudo cat /var/lib/jenkins/secrets/initialAdminPassword`).
2. *Install suggested plugins*. Después, en *Manage Jenkins → Plugins*, instala **GitHub Integration** (*GitHub Integration Plugin for Jenkins*), como en clase.
3. Crea el **usuario administrador** con contraseña fuerte (Jenkins queda expuesto en el 8080).
4. *Manage Jenkins → System → Jenkins URL*: `http://IP_PUBLICA:8080/`.
5. **Credencial para leer el repo** (si es privado): *Manage Jenkins → Credentials → Global → Add*: *Username with password* con tu usuario de GitHub y un **token de acceso de solo lectura** (*fine-grained*, permiso *Contents: Read* sobre este repo). ID: `github-spotit`.
6. **Nuevo job → Multibranch Pipeline** `spotit`:
   - *Branch Sources → GitHub*: credencial `github-spotit`, URL del repo.
   - *Build Configuration*: `by Jenkinsfile`, ruta `Jenkinsfile`.
   - *Scan Multibranch Pipeline Triggers*: marca *Periodically if not otherwise run* (p. ej. 15 min) como respaldo por si un webhook no llega.
7. **Webhook en GitHub** (*Settings → Webhooks → Add webhook*):
   - Payload URL: `http://IP_PUBLICA:8080/github-webhook/`
   - Content type: `application/json`
   - Evento: *Just the push event*.

   **Qué necesita Multibranch para el webhook:** la fuente de ramas *GitHub* la aporta el plugin **GitHub Branch Source** (viene con los sugeridos) y el endpoint `/github-webhook/` lo atiende el plugin **GitHub**, que es su dependencia. Con eso, cada push hace que Jenkins re-indexe la rama y lance su build. Si con *GitHub Integration* el push no dispara nada, revisa en *Manage Jenkins → System → GitHub* que los *hooks* estén gestionados por Jenkins o queda el escaneo periódico del paso 6.
8. **Limitar el 8080** (opcional, más seguro): en el grupo de seguridad cambia `0.0.0.0/0` por tu IP más los rangos de webhooks de GitHub (lista `hooks` de <https://api.github.com/meta>; cambian de vez en cuando).

### Qué hace el pipeline en cada rama

| Rama | Checkout | Backend (ruff + `manage.py test`) | Frontend (oxlint + typecheck + vitest) | Build de imágenes (tag = commit) | Despliegue |
|---|---|---|---|---|---|
| `feat/…`, `fix/…` (si se indexan) | ✔ | ✔ | ✔ | ✔ | — |
| `develop` | ✔ | ✔ | ✔ | ✔ | — |
| `test` | ✔ | ✔ | ✔ | ✔ | — |
| `main` | ✔ | ✔ | ✔ | ✔ | — |
| `prod` | ✔ | ✔ | ✔ | ✔ | ✔ `infra/ec2/desplegar.sh` |

- Las pruebas del backend corren con `docker compose -p spotit-ci-${BUILD_NUMBER} -f docker-compose.yml` (sin el override): solo `db` y `backend`, **sin publicar puertos** en el host, con un `.env` de CI generado en el momento (no secreto) y `down -v` en `post { always }`.
- **Playwright no corre en Jenkins**: las pruebas e2e se ejecutan en local contra el compose (`cd frontend && npx playwright test`).

## 6. El repositorio y el `.env` en el servidor

`/opt/spotit` es de `jenkins` (`desplegar.sh` corre como `jenkins`, que también ejecuta el compose).

1. **Deploy key** (repo privado): pega en GitHub → *Settings → Deploy keys* la llave pública que imprimió `configurar-ec2.sh` (`sudo cat /var/lib/jenkins/.ssh/spotit_deploy.pub`), **sin** *Allow write access*. La privada nunca sale del servidor.
2. Clona como `jenkins`:
   ```sh
   sudo -u jenkins git clone git@github.com:TU_USUARIO/spotit.git /opt/spotit
   sudo -u jenkins git -C /opt/spotit switch prod
   ```
3. Crea el `.env` de producción a partir de `.env.example` (dueño `jenkins`, permisos `600`):
   ```sh
   sudo -u jenkins cp /opt/spotit/.env.example /opt/spotit/.env
   sudo -u jenkins chmod 600 /opt/spotit/.env
   sudo -u jenkins nano /opt/spotit/.env
   ```
   Valores de producción:
   ```ini
   SECRET_KEY=…                       # python3 -c "import secrets; print(secrets.token_urlsafe(50))"
   DEBUG=False
   ALLOWED_HOSTS=spotit-xxx.duckdns.org
   CSRF_TRUSTED_ORIGINS=https://spotit-xxx.duckdns.org
   AUTH_COOKIE_SECURE=True
   POSTGRES_PASSWORD=…                # larga y aleatoria; la misma dentro de DATABASE_URL
   DATABASE_URL=postgres://spotit:…@basedatos:5432/spotit
   HTTP_BIND=127.0.0.1
   HTTP_PORT=8081
   DOMINIO=spotit-xxx.duckdns.org
   VAPID_PUBLIC_KEY=…                 # ver §8
   VAPID_PRIVATE_KEY=…
   VAPID_SUBJECT=mailto:contacto@tu-dominio
   ```
4. **Alternativa:** guardar el `.env` como credencial *Secret file* de Jenkins (ID `spotit-env-prod`) y descomentar en el `Jenkinsfile` el bloque `withCredentials`, que lo instala con `install -m 600` antes de desplegar. Por defecto se usa el archivo del servidor.

## 7. Levantar

**Con Compose (recomendado)**, como `jenkins`:

```sh
sudo -u jenkins bash /opt/spotit/infra/ec2/desplegar.sh
```

Equivale a `git pull` de `prod` + `docker compose -f docker-compose.yml --profile https up -d --build` + esperar a que `backend` y `frontend` estén sanos + `docker image prune -f`. El perfil `https` (Caddy) se activa solo si `DOMINIO` tiene valor. Sale con error si algo falla.

**Con el script manual** (equivalencia didáctica de la clase; no incluye Caddy):

```sh
cd /opt/spotit && sudo -u jenkins bash infra/docker-manual.sh subir     # bajar | estado | limpiar
```

Crea las redes (`docker network create`, `--internal` para datos), los volúmenes, las imágenes `spotit-backend:v1.0` y `spotit-frontend:v1.0`, y arranca `db` → (sana) → `backend` (+ `docker network connect --alias api`) → `push-worker` → `frontend`, el único con `-p`. Si lo pruebas en otro puerto (p. ej. `PUERTO=8090`), añade ese origen a `CSRF_TRUSTED_ORIGINS` o el login responderá 403.

## 8. HTTPS y claves VAPID

- **HTTPS (obligatorio para la PWA: cámara, GPS, service worker y push):** Caddy pide y renueva solo el certificado de Let's Encrypt para `DOMINIO`. Requisitos: DuckDNS apunta a la IP actual y el grupo de seguridad abre 80 y 443. Los certificados se guardan en el volumen `caddy_data` (no se pierden al redesplegar).
- **VAPID de producción** (una sola vez; cambiarlas invalida todas las suscripciones):
  ```sh
  cd /opt/spotit
  sudo -u jenkins docker compose -f docker-compose.yml run --rm --no-deps --entrypoint python backend manage.py generar_vapid
  ```
  Pega las dos líneas en el `.env` del servidor, añade `VAPID_SUBJECT` y vuelve a desplegar. Nunca en el repo ni en las imágenes (el `.env` llega solo al arrancar).

## 9. Respaldo y restauración

**Base de datos** (`pgdata`), desde `/opt/spotit`:

```sh
sudo -u jenkins docker compose -f docker-compose.yml exec -T db \
  sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > spotit-$(date +%F).dump
```

**Fotos** (`media`):

```sh
docker run --rm -v spotit_media:/datos:ro -v "$PWD":/respaldo alpine \
  tar czf /respaldo/media-$(date +%F).tar.gz -C /datos .
```

Copia los respaldos **fuera de la instancia** (tu equipo con `scp`, o un bucket S3). Restaurar la base:

```sh
sudo -u jenkins docker compose -f docker-compose.yml exec -T db \
  sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < spotit-AAAA-MM-DD.dump
```

## 10. Revertir a una versión anterior

- **Lo normal (gestión de cambios):** revertir el cambio en `develop` con un PR (`git revert`) y promoverlo `develop → test → prod`.
- **Urgente:** desplegar un commit anterior de `prod` directamente en el servidor:
  ```sh
  sudo -u jenkins bash /opt/spotit/infra/ec2/desplegar.sh <commit>
  ```
  Si ese despliegue falla, el propio script imprime el comando para volver al commit anterior. Cuidado con las migraciones: si la versión nueva migró la base, restaura el respaldo previo antes de volver a una versión más vieja.

## 11. Flujo de ramas

`main` (subida inicial; ya no se toca) → `develop` →PR→ `test` →PR→ `prod`.

- Las ramas de trabajo (`feat/…`, `fix/…`, `docs/…`) salen de `develop` y vuelven a `develop` con PR.
- La promoción `develop → test → prod` se hace siempre con PR y solo la hace el responsable del proyecto. Nunca se fusiona ni se hace push directo a `main`, `test` ni `prod`.
- `main` contiene la base inicial (Fases 1 a 5), fusionada antes de adoptar este flujo. Desde la Fase 6 no recibe merges y no se reescribe.

## 12. Lista de verificación

- [ ] Instancia Ubuntu creada; llave `.pem`/`.ppk` guardada fuera del repo.
- [ ] Grupo de seguridad: 22 (tu IP), 8080, 80, 443. Ni 5432 ni 8000.
- [ ] `configurar-ec2.sh` terminó e imprimió versiones, IP y contraseña de Jenkins; sesión SSH reabierta.
- [ ] DuckDNS apunta a la IP (elástica o actualizada tras reiniciar el laboratorio).
- [ ] Jenkins desbloqueado, plugins sugeridos + GitHub Integration, admin con contraseña fuerte, Jenkins URL correcta.
- [ ] Deploy key de solo lectura en GitHub; repo clonado en `/opt/spotit` como `jenkins`.
- [ ] `/opt/spotit/.env` con permisos `600`, `DEBUG=False`, dominio, `HTTP_BIND=127.0.0.1`, `HTTP_PORT=8081`, claves VAPID.
- [ ] Job Multibranch creado; webhook `application/json` con evento *push* entregado (✔ verde en GitHub).
- [ ] Un push a `develop` corre CI sin desplegar; un push a `prod` despliega.
- [ ] `https://DOMINIO` abre la app con candado; `/api/health/` responde `ok`.
- [ ] Respaldo de `pgdata` y `media` probado y copiado fuera de la instancia.
