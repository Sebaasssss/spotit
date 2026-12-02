# Despliegue en AWS (EC2 + Docker + Jenkins + nginx con certbot)

Guía paso a paso para llevar SpotIt (y el segundo proyecto del equipo) a **una sola** instancia EC2 con Ubuntu, siguiendo el método visto en la materia: SSH (`.pem`) o PuTTY (`.ppk`), Docker desde el repositorio oficial, Jenkins LTS con apt, webhooks de GitHub, DuckDNS y certbot. **Todavía no se ha desplegado nada**: este documento y los archivos de `infra/` describen cómo se hará.

Archivos:

| Archivo | Para qué |
|---|---|
| [`infra/ec2/configurar-ec2.sh`](../infra/ec2/configurar-ec2.sh) | Prepara la instancia: Git, Docker, Jenkins, swap, nginx y certbot. Idempotente; sirve como *user data* o por SSH. |
| [`infra/proxy/agregar-sitio.sh`](../infra/proxy/agregar-sitio.sh) | Publica un proyecto por HTTPS: bloque `server` en el nginx del host y su dominio añadido al certificado compartido (certbot). |
| [`infra/proxy/quitar-sitio.sh`](../infra/proxy/quitar-sitio.sh) | Saca un dominio del proxy y vuelve a emitir el certificado compartido sin él. |
| [`infra/ec2/desplegar.sh`](../infra/ec2/desplegar.sh) | Levanta un entorno (`test` o `prod`) con su propio `docker compose -p`, espera a que esté sano y comprueba `/api/health/`. Lo usa Jenkins. |
| [`Jenkinsfile`](../Jenkinsfile) | Pipeline Multibranch: CI en `develop` y los PR; CI + despliegue en `test` y en `prod`. |
| [`docker-compose.yml`](../docker-compose.yml) | Servicios, redes con alias, volúmenes y topes de memoria. |
| [`infra/ec2/revisar-instancia.sh`](../infra/ec2/revisar-instancia.sh) | Solo lee: proyectos, puertos publicados (solo `127.0.0.1`), puertos del host, memoria, disco, certificado y HTTPS de cada dominio. Evidencia para la rúbrica. |
| [`infra/segundo-proyecto/`](../infra/segundo-proyecto/GUIA.md) | Guía, plantillas y formulario para integrar el segundo proyecto del equipo en esta instancia (§13). |
| [`infra/docker-manual.sh`](../infra/docker-manual.sh) | La misma arquitectura sin Compose, con los comandos de clase (didáctico, para local). |
| [`infra/proxy/prueba-local/`](../infra/proxy/prueba-local/probar.sh) | Prueba en local la cadena de la EC2 (proxy HTTPS con el bloque de `agregar-sitio.sh` → nginx del contenedor → Django) para correr el e2e detrás de ella. |

## 1. Arquitectura

```mermaid
flowchart TB
  usuario(["Navegador / PWA"])
  github(["GitHub<br/>webhook"])

  subgraph ec2["EC2 Ubuntu — grupo de seguridad: 22 (tu IP), 80, 443, 8080"]
    proxy["nginx del host + certbot<br/>:80 y :443<br/>un server por dominio"]
    jenkins["Jenkins LTS (apt)<br/>:8080"]
    subgraph prod["proyecto spotit-prod"]
      webp["frontend (web)<br/>127.0.0.1:8081"]
      apip["backend (api)"]
      wp["push-worker"]
      dbp[("db (basedatos)")]
    end
    subgraph test["proyecto spotit-test"]
      webt["frontend (web)<br/>127.0.0.1:8082"]
      apit["backend (api)"]
      wt["push-worker"]
      dbt[("db (basedatos)")]
    end
    otro["segundo proyecto<br/>127.0.0.1:8091 y :8092"]
  end

  push(["Servicios de push<br/>FCM · Apple · Mozilla"])

  usuario -- "https://spotit-…duckdns.org" --> proxy
  usuario -- "https://spotit-test-…duckdns.org" --> proxy
  proxy --> webp
  proxy --> webt
  proxy --> otro
  proxy -. "opcional: https://jenkins-…" .-> jenkins
  github -- "/github-webhook/" --> jenkins
  jenkins -- "desplegar.sh test / prod" --> prod
  jenkins --> test
  webp --> apip --> dbp
  wp --> dbp
  webt --> apit --> dbt
  wt --> dbt
  wp --> push
  wt --> push
```

- **Una sola configuración HTTPS para todos los proyectos:** el nginx del host termina el TLS de todos los dominios con **un solo certificado** de Let's Encrypt que los incluye a todos (`equipo`), con un bloque `server` por dominio que reenvía a `127.0.0.1:<puerto>` del proyecto. Ningún contenedor publica puertos hacia fuera.
- **Un proyecto de Compose por entorno:** `docker compose -p spotit-test` y `-p spotit-prod`. Compose antepone el proyecto a redes, volúmenes y contenedores (`spotit-prod_pgdata`, `spotit-prod-db-1`), así que los entornos no comparten nada: cada uno tiene su base, sus fotos y su `basedatos`.
- **Redes de cada entorno:** `spotit-publica` (frontend `web`, backend `api`, push-worker; con salida a internet, que el worker necesita para los avisos) y `spotit-datos` con `internal: true` (db `basedatos`, backend, push-worker): la base no tiene salida a internet ni puertos publicables.
- **Cadena de un request:** navegador → nginx del host (TLS; fija `X-Forwarded-Proto: https` y **sobrescribe** `X-Forwarded-For` con la IP real) → nginx del contenedor (sirve la PWA, añade su IP a `X-Forwarded-For`) → gunicorn. Django confía en `X-Forwarded-Proto` (`SECURE_PROXY_SSL_HEADER`) y toma la IP del cliente de la penúltima entrada (`NUM_PROXIES=2`) para los límites de intentos.

### Puertos

**Grupo de seguridad** (lo único accesible desde fuera):

| Puerto | Qué | Origen |
|---|---|---|
| 22 | SSH | **Solo tu IP** |
| 80 | nginx del host: reto de Let's Encrypt y redirección a HTTPS | 0.0.0.0/0 |
| 443 | nginx del host: todos los proyectos por HTTPS | 0.0.0.0/0 |
| 8080 | Jenkins | 0.0.0.0/0 (lo pide la rúbrica; ver §7 para limitarlo) |

Nada más: ni 3306, ni 5432, ni 8000, ni los puertos locales de abajo.

**Puertos locales** (solo `127.0.0.1`, **no** van en el grupo de seguridad; los usa el nginx del host):

| Puerto | Proyecto | Dominio (ejemplo) |
|---|---|---|
| 8080 | Jenkins (escucha en todas las interfaces) | `jenkins-xxx.duckdns.org` (opcional) |
| 8081 | spotit-prod | `spotit-xxx.duckdns.org` |
| 8082 | spotit-test | `spotit-test-xxx.duckdns.org` |
| 8091 | segundo proyecto, prod | `proyecto2-xxx.duckdns.org` |
| 8092 | segundo proyecto, test | `proyecto2-test-xxx.duckdns.org` |

Nunca se publican 5432 ni 8000: la base y el backend solo existen dentro de las redes de Docker.

## 2. Crear la instancia

1. **AMI:** Ubuntu Server 24.04 LTS (64 bits, x86).
2. **Tipo:** `t3.small` (2 vCPU, 2 GB). Si el laboratorio permite `t3.medium` (4 GB), úsala: con dos proyectos en dos entornos más Jenkins, 2 GB obliga a usar swap (ver §6).
3. **Disco: 30 GB gp3.** Los 8 GB por defecto no alcanzan: Jenkins, las imágenes de dos proyectos, la caché de build y 4 GB de swap.
4. **Par de llaves:** crea uno nuevo. `.pem` para SSH (Linux, macOS, PowerShell) o `.ppk` para PuTTY. Guárdalo fuera del repo; no se puede volver a descargar.
5. **Grupo de seguridad:** las reglas de la tabla de §1. **Nunca** abras 5432, 8000 ni los 808x locales.
6. **User data** (opcional): en *Advanced details → User data* pega el contenido de `infra/ec2/configurar-ec2.sh`. Corre como root al primer arranque; la salida queda en `/var/log/cloud-init-output.log`.

### DuckDNS: un subdominio por proyecto y entorno

- Cada integrante del equipo usa **su propia cuenta** de <https://www.duckdns.org> y crea los subdominios de **su** proyecto (uno para prod y uno para test; quien administre Jenkins, uno más si el webhook va por HTTPS). Todos apuntan a la IP pública de la misma EC2. Los nombres no van fijos en el código: se pasan a `agregar-sitio.sh` y al `.env` de cada entorno (`DOMINIO`).
- El **token** de DuckDNS es secreto: no va al repo ni se comparte entre cuentas.
- **Con IP elástica** (EC2 → Elastic IPs → Allocate → Associate): cada quien apunta sus subdominios a esa IP una vez y listo.
- **Si el laboratorio no permite IP elástica** (AWS Academy cambia la IP pública cada vez que se reinicia el laboratorio), tras cada arranque **cada integrante** actualiza sus subdominios. Desde el servidor, con el token en un archivo `600`:
  ```sh
  echo 'TU_TOKEN' | sudo tee /etc/duckdns-spotit.token >/dev/null && sudo chmod 600 /etc/duckdns-spotit.token
  curl -s "https://www.duckdns.org/update?domains=spotit-xxx,spotit-test-xxx&token=$(sudo cat /etc/duckdns-spotit.token)&ip="
  ```
  (`ip=` vacío: DuckDNS toma la IP de quien llama). Puede quedar en el `crontab` de root cada 5 minutos, un archivo de token por cuenta. Los certificados no cambian: son del dominio, no de la IP. Si el webhook usa `http://IP:8080`, también hay que editar su *Payload URL*; con el dominio de Jenkins (§7) no.

## 3. Conectarse

```sh
chmod 400 spotit.pem
ssh -i spotit.pem ubuntu@IP_PUBLICA
```

Con PuTTY: *Session → Host* `ubuntu@IP_PUBLICA`, *Connection → SSH → Auth → Credentials* el `.ppk`.

## 4. Configurar la EC2 (`configurar-ec2.sh`)

Si no lo pusiste como *user data*, copia el repo al servidor y córrelo. El repo hace falta en el servidor solo para los scripts de `infra/` (Jenkins clona su propia copia):

```sh
git clone https://github.com/TU_USUARIO/spotit.git ~/spotit   # repo privado: usuario + token de solo lectura como contraseña
sudo bash ~/spotit/infra/ec2/configurar-ec2.sh
exit    # vuelve a entrar para que ubuntu use docker sin sudo
```

(Alternativa sin token: `scp -r infra ubuntu@IP:~/spotit/` desde tu equipo.)

Qué hace, en el orden de la clase y con lo que necesita una instancia compartida:

1. `apt update` + Git.
2. Docker desde el repo oficial (llave en `/etc/apt/keyrings/docker.asc`, `docker.list`, `docker-ce … docker-compose-plugin`).
3. `usermod -aG docker` para `ubuntu`.
4. Jenkins LTS (`fontconfig openjdk-21-jre`, llave `jenkins.io-2026.key`, repo `debian-stable`, `systemctl`), `jenkins` en el grupo `docker`, **máximo de Java 512 MB** (override de systemd) y **un solo ejecutor** (`init.groovy.d/un-ejecutor.groovy`).
5. Swap de 4 GB con `swappiness=10`; logs de Docker rotados (10 MB × 3) y caché de build con tope de 3 GB (`/etc/docker/daemon.json`).
6. **nginx + certbot** (`nginx certbot python3-certbot-nginx`): ajustes comunes en `/etc/nginx/conf.d/spotit-proxy.conf`, un sitio por defecto que cierra las peticiones a dominios desconocidos (`return 444`) y `certbot.timer` activo para la renovación.

Al final imprime versiones, estado de la renovación, swap, disco libre, IP pública y la contraseña inicial de Jenkins.

## 5. Proxy inverso y certificados (`agregar-sitio.sh`)

Con el subdominio apuntando ya a la IP de la instancia, se publica cada proyecto y entorno:

```sh
cd ~/spotit
export CERTBOT_EMAIL=tu@correo.com
sudo -E bash infra/proxy/agregar-sitio.sh spotit-xxx.duckdns.org 8081        # SpotIt prod
sudo -E bash infra/proxy/agregar-sitio.sh spotit-test-xxx.duckdns.org 8082   # SpotIt test
sudo -E bash infra/proxy/agregar-sitio.sh jenkins-xxx.duckdns.org 8080 50m   # Jenkins por HTTPS (opcional)
```

Argumentos: `<dominio> <puerto> [tamaño_máximo] [ws]`. El tamaño máximo por defecto es `12m` (SpotIt sube fotos de hasta 10 MB más el formulario); `ws` añade las cabeceras de WebSockets. `--imprimir` muestra el bloque sin instalar nada.

Qué hace:

1. Escribe `/etc/nginx/sites-available/<dominio>.conf` (un `server` que reenvía a `127.0.0.1:<puerto>` con `Host`, `X-Real-IP`, `X-Forwarded-Proto`, `X-Forwarded-Host`, `X-Forwarded-Port` y `X-Forwarded-For` **sobrescrito**), lo habilita, valida con `nginx -t` (si falla, deja todo como estaba) y recarga.
2. Arma la lista de dominios del certificado compartido (`sudo certbot certificates --cert-name equipo`) más el nuevo, y comprueba con el servicio de metadatos que **todos** resuelven a la IP de esta instancia; si alguno no, se detiene antes de gastar intentos de Let's Encrypt (límite de 5 fallos por hora).
3. `certbot --nginx --cert-name equipo -d <dominio1> -d <dominio2> … --redirect --keep-until-expiring`: vuelve a emitir el certificado con la lista completa, lo instala en el bloque de cada dominio y redirige http → https. Si la lista no cambió y sigue vigente, solo lo vuelve a instalar.

**Riesgo del certificado compartido:** Let's Encrypt valida todos los dominios en cada emisión y renovación. Si uno deja de apuntar a la instancia (alguien no actualizó su DuckDNS tras reiniciar el laboratorio, o un subdominio se dejó de usar), falla la renovación de todos. Arreglo: actualizar ese DuckDNS o sacar el dominio con un comando:

```sh
sudo -E bash infra/proxy/quitar-sitio.sh <dominio>   # borra su bloque y emite el certificado sin él
```

Es idempotente: si cambia el puerto o el tamaño, se vuelve a correr con los valores nuevos.

**Renovación:** el paquete de certbot instala `certbot.timer`, que intenta renovar dos veces al día y recarga nginx cuando renueva. Comprobaciones:

```sh
systemctl list-timers certbot.timer      # próxima ejecución
sudo certbot certificates                # dominios y fechas de caducidad
sudo certbot renew --dry-run             # simula la renovación de todos
```

## 6. Memoria en 2 GB

Jenkins, los dos entornos de SpotIt y el segundo proyecto comparten la instancia. Medidas:

- **Topes por contenedor** (`mem_limit` en el compose, ajustables por entorno en el `.env`) y Postgres con `shared_buffers` y `max_connections` bajos.
- **Jenkins** con `-Xmx512m` y **un solo ejecutor**: nunca compilan dos ramas ni dos proyectos a la vez.
- En `test` y `prod` las imágenes se construyen una sola vez (en el despliegue).
- **4 GB de swap** para los picos de los builds (Vite, TypeScript, `npm ci`), que serán lentos pero no mueren.

Presupuesto estimado (se mide en el despliegue con `free -m` y `docker stats --no-stream`):

| Qué | Tope | Uso esperado en reposo |
|---|---|---|
| Ubuntu, Docker, nginx del host | — | ~350 MB |
| Jenkins (`-Xmx512m`) | — | ~600 MB |
| spotit-prod: db / backend (2 workers) / push-worker / frontend | 256m / 320m / 160m / 64m | ~330 MB |
| spotit-test: db / backend (1 worker) / push-worker / frontend | 192m / 224m / 128m / 64m | ~230 MB |
| Segundo proyecto (prod + test) | a acordar | ~400 MB |
| **Total** | | **~1.9 GB** (al límite: el swap absorbe los builds) |

Valores en el `.env` de cada entorno:

| Variable | prod | test |
|---|---|---|
| `WEB_CONCURRENCY` | 2 | 1 |
| `DB_MEM` / `BACKEND_MEM` / `WORKER_MEM` / `FRONTEND_MEM` | `256m` / `320m` / `160m` / `64m` | `192m` / `224m` / `128m` / `64m` |
| `DB_SHARED_BUFFERS` / `DB_MAX_CONNECTIONS` | `64MB` / `30` | `32MB` / `20` |

Si un contenedor llega a su tope, Docker lo reinicia (`restart: unless-stopped`) y `docker inspect` muestra `OOMKilled: true`: sube ese tope y baja otro.

## 7. Jenkins

1. Abre `http://IP_PUBLICA:8080` y pega la contraseña inicial (`sudo cat /var/lib/jenkins/secrets/initialAdminPassword`).
2. *Install suggested plugins*. Después, en *Manage Jenkins → Plugins*, instala **GitHub Integration** (*GitHub Integration Plugin for Jenkins*), como en clase.
3. Crea el **usuario administrador** con contraseña fuerte. En *Manage Jenkins → Security*: sin acceso anónimo de lectura y, en *Authorization*, **Project-based Matrix Authorization Strategy** (plugin *Matrix Authorization Strategy*, de los sugeridos): tu usuario con todos los permisos y *Authenticated Users* solo con *Overall/Read*. Así cada proyecto da permisos dentro de su carpeta (paso 5).
4. *Manage Jenkins → System → Jenkins URL*: `https://jenkins-xxx.duckdns.org/` si lo publicaste con `agregar-sitio.sh`, o `http://IP_PUBLICA:8080/`.
5. **Una carpeta por proyecto.** *New Item → Folder* `spotit` (plugin *Folders*, de los sugeridos). El segundo proyecto tendrá su carpeta `<proyecto>` (§13). Las credenciales se crean **dentro de la carpeta** (*spotit → Credentials → Folder → Global credentials → Add credentials*), no en *System*: así el pipeline de un proyecto no puede leer los `.env` del otro. Nada de esto va al repo ni a un archivo del servidor:

   | ID | Tipo | Contenido |
   |---|---|---|
   | `github-spotit` | *Username with password* | Usuario de GitHub y, como contraseña, un token **fine-grained** limitado a este repo con permisos de solo lectura: *Contents: Read*, *Metadata: Read* y *Pull requests: Read*. |
   | `spotit-env-test` | *Secret file* | El `.env` del entorno de pruebas (§8). |
   | `spotit-env-prod` | *Secret file* | El `.env` de producción (§8). |

   Sin permiso de *Commit statuses*, Jenkins no puede marcar el resultado en los PR de GitHub (solo deja un aviso en su log); el resultado se ve en Jenkins. Es el precio de un token de solo lectura.
6. **Dentro de la carpeta `spotit`: New Item → Multibranch Pipeline** `spotit`:
   - *Branch Sources → GitHub*: credencial `github-spotit`, URL del repo.
   - *Behaviours*: *Discover branches* (todas), *Discover pull requests from origin* y **ningún** *Discover pull requests from forks* (un PR de un fork correría código ajeno con permisos de docker).
   - *Filter by name (with wildcards)*: Include `develop test prod PR-*`. Así `main`, que ya no se toca, no se construye.
   - *Build Configuration*: `by Jenkinsfile`, ruta `Jenkinsfile`.
   - *Scan Multibranch Pipeline Triggers*: *Periodically if not otherwise run* (p. ej. 15 min) como respaldo por si un webhook no llega.
7. **Webhook en GitHub** (*Settings → Webhooks → Add webhook*):
   - Payload URL: `https://jenkins-xxx.duckdns.org/github-webhook/` (o `http://IP_PUBLICA:8080/github-webhook/`).
   - Content type: `application/json`.
   - Eventos: *Let me select individual events* → **Pushes** y **Pull requests**.

   El endpoint `/github-webhook/` lo atiende el plugin **GitHub** (dependencia de *GitHub Branch Source*, que viene con los sugeridos). Cada push o PR hace que Jenkins re-indexe y lance el build de esa rama.

### Qué hace el pipeline en cada rama

| Rama | Backend (ruff + `manage.py test`) | Frontend (oxlint + typecheck + vitest) | Build de imágenes | Despliegue |
|---|---|---|---|---|
| `develop` | ✔ | ✔ | ✔ (tag = commit, se borran al final) | — |
| `PR-*` (hacia `develop`, `test` o `prod`) | ✔ | ✔ | ✔ | — |
| `test` | ✔ | ✔ | en el despliegue | ✔ `spotit-test` con `spotit-env-test` |
| `prod` | ✔ | ✔ | en el despliegue | ✔ `spotit-prod` con `spotit-env-prod` |
| `main` | no se construye (filtro del job) | | | |

- Las pruebas del backend corren con `docker compose -p spotit-ci-${BUILD_NUMBER} -f docker-compose.yml` (sin el override): solo `db` y `backend`, **sin publicar puertos**, con un `.env` de CI generado en el momento (valores aleatorios, no secretos) y `down -v --rmi local` al terminar la etapa.
- **El despliegue:** el Jenkinsfile copia la credencial del entorno a `./.env` (permisos 600), corre `infra/ec2/desplegar.sh test|prod` y borra el `.env` pase lo que pase. Los contenedores conservan sus variables; el archivo no se queda en el disco.
- `desplegar.sh` se niega a desplegar si el `.env` publica fuera de `127.0.0.1`, tiene `DEBUG` activo, le faltan `HTTP_PORT` o `DOMINIO`, o la base no apunta a `basedatos`. Al final comprueba `/api/health/` por el puerto local con el `Host` del dominio.
- **Playwright no corre en Jenkins**: las pruebas e2e se ejecutan en local contra el compose (`cd frontend && npx playwright test`).

### Riesgo: `jenkins` en el grupo `docker`

Pertenecer al grupo `docker` equivale a ser **root en la instancia**: quien controle un build puede montar `/` en un contenedor. Es necesario porque el pipeline construye y levanta contenedores. Mitigaciones:

- Solo se construyen ramas del repo propio; **nunca** PR de forks (§7, paso 6).
- Usuario administrador con contraseña fuerte, sin lectura anónima, y Jenkins y sus plugins actualizados.
- Las credenciales son de solo lectura (GitHub) o están acotadas a un entorno (`.env`).
- Opcional: limitar el 8080 en el grupo de seguridad a tu IP más los rangos de webhooks de GitHub (lista `hooks` de <https://api.github.com/meta>), o cerrarlo y usar solo `https://jenkins-…`. La rúbrica lista el 8080 como accesible, así que por defecto queda abierto.

## 8. El `.env` de cada entorno

Se crea en tu equipo a partir de `.env.example` y se sube como credencial *Secret file* (§7). Un archivo por entorno, **con secretos distintos** (`SECRET_KEY`, contraseña de la base y claves VAPID):

```ini
# spotit-env-prod (para test: spotit-test-xxx, HTTP_PORT=8082 y los valores de test de §6)
SECRET_KEY=…                       # python -c "import secrets; print(secrets.token_urlsafe(50))"
DEBUG=False
ALLOWED_HOSTS=spotit-xxx.duckdns.org
CSRF_TRUSTED_ORIGINS=https://spotit-xxx.duckdns.org
AUTH_COOKIE_SECURE=True
NUM_PROXIES=2
WEB_CONCURRENCY=2
POSTGRES_USER=spotit
POSTGRES_PASSWORD=…                # larga y aleatoria; la misma dentro de DATABASE_URL
POSTGRES_DB=spotit
DATABASE_URL=postgres://spotit:…@basedatos:5432/spotit
HTTP_BIND=127.0.0.1
HTTP_PORT=8081
DOMINIO=spotit-xxx.duckdns.org
VAPID_PUBLIC_KEY=…
VAPID_PRIVATE_KEY=…
VAPID_SUBJECT=mailto:contacto@tu-dominio
DB_MEM=256m
BACKEND_MEM=320m
WORKER_MEM=160m
FRONTEND_MEM=64m
DB_SHARED_BUFFERS=64MB
DB_MAX_CONNECTIONS=30
VITE_MAPA_CENTRO=…                 # opcional
```

**Claves VAPID** (un par por entorno; cambiarlas invalida las suscripciones de ese entorno): se generan en tu equipo con el compose local levantado y se pegan en el archivo del entorno:

```sh
docker compose exec backend python manage.py generar_vapid
```

El comando solo imprime las claves; no las guarda. Nunca van al repo ni a las imágenes: llegan al contenedor desde el `.env` al arrancar.

Para cambiar un valor: edita tu copia, actualiza el archivo de la credencial en Jenkins (*Update* → *File*) y vuelve a construir la rama del entorno.

## 9. Levantar y comprobar

El despliegue lo hace Jenkins al fusionar un PR en `test` o en `prod`. Orden la primera vez:

1. `configurar-ec2.sh` (§4) y DuckDNS apuntando a la IP (§2).
2. `agregar-sitio.sh` para cada dominio (§5). Hasta el primer despliegue el sitio responde 502.
3. Jenkins con sus credenciales, el job y el webhook (§7).
4. PR `develop → test`: al fusionarlo, Jenkins despliega `spotit-test`. Comprueba `https://spotit-test-xxx.duckdns.org`.
5. PR `test → prod`: despliega `spotit-prod`.
6. **Primer superadministrador** de cada entorno (una sola vez; los administradores se crean después desde el panel):
   ```sh
   docker exec -it spotit-prod-backend-1 python manage.py createsuperuser   # y spotit-test-backend-1
   ```

Comprobaciones en el servidor:

```sh
docker compose ls                                         # spotit-test y spotit-prod en running
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'   # solo 127.0.0.1:8081/8082 publicados
curl -s https://spotit-xxx.duckdns.org/api/health/        # {"status": "ok", …}
free -m && docker stats --no-stream                       # memoria (§6)
```

En el navegador: candado válido, inicio de sesión, crear un reporte **con foto** (prueba el tamaño de subida y las URL firmadas de las fotos), instalar la PWA y, en un celular, activar los avisos y cambiar el estado del reporte desde el panel (prueba el push detrás del proxy).

**Sin Compose** (didáctico, para local): `infra/docker-manual.sh subir | estado | bajar | limpiar` levanta la misma arquitectura con `docker network create --internal`, `docker run` y `docker network connect --alias`. En la EC2 se usa siempre el compose con `-p`.

## 10. Respaldo y restauración

Desde el servidor (el ejemplo es prod; para test cambia `spotit-prod` por `spotit-test`). Se usan los contenedores por nombre porque el `.env` no se queda en el disco:

```sh
# Base de datos
docker exec spotit-prod-db-1 sh -c 'pg_dump -U "$POSTGRES_USER" -Fc "$POSTGRES_DB"' > spotit-prod-$(date +%F).dump
# Fotos
docker run --rm -v spotit-prod_media:/datos:ro -v "$PWD":/respaldo alpine \
  tar czf /respaldo/media-prod-$(date +%F).tar.gz -C /datos .
```

Copia los respaldos **fuera de la instancia** (tu equipo con `scp`, o un bucket S3). Restaurar la base:

```sh
docker exec -i spotit-prod-db-1 sh -c 'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists' < spotit-prod-AAAA-MM-DD.dump
```

## 11. Revertir a una versión anterior

- **Lo normal (gestión de cambios):** revertir el cambio en `develop` con un PR (`git revert`) y promoverlo `develop → test → prod`. Jenkins despliega la versión corregida.
- **Urgente:** en Jenkins, abre el último build **correcto** de la rama `prod` y usa *Replay* (o *Rebuild*): vuelve a desplegar ese commit. *(No verificado: comprobar en el primer despliegue que Replay construye el mismo commit y no la punta de la rama.)* Después, corrige con el flujo normal.
- **Cuidado con las migraciones:** si la versión nueva migró la base, restaura el respaldo previo (§10) antes de volver a una versión más vieja.

## 12. Flujo de ramas

`main` (subida inicial; ya no se toca) → `develop` →PR→ `test` →PR→ `prod`.

- Las ramas de trabajo (`feat/…`, `fix/…`, `docs/…`) salen de `develop` y vuelven a `develop` con PR.
- La promoción `develop → test → prod` se hace siempre con PR y solo la hace el responsable del proyecto. Nunca se fusiona ni se hace push directo a `main`, `test` ni `prod`.
- `main` contiene la base inicial (Fases 1 a 5), fusionada antes de adoptar este flujo. Desde la Fase 6 no recibe merges y no se reescribe.
- Jenkins valida cada push y cada PR; `test` y `prod` además despliegan su entorno.

## 13. El segundo proyecto en la misma instancia

El otro proyecto del equipo vive en su propio repositorio y sigue [`infra/segundo-proyecto/GUIA.md`](../infra/segundo-proyecto/GUIA.md): reglas de la instancia, valores fijos, plantillas (`docker-compose.yml`, `.env.example`, `Jenkinsfile`, `infra/desplegar.sh`) y los requisitos de la rúbrica como criterios de aceptación. Resumen del contrato:

- Docker Compose con un proyecto por entorno: `docker compose -p <proyecto>-test` / `-p <proyecto>-prod`.
- **Un solo puerto publicado y solo en `127.0.0.1`: 8091 (prod) y 8092 (test).** Su `desplegar.sh` lo comprueba sobre el compose resuelto y no despliega si hay otro puerto, `container_name`, `network_mode: host` o redes `external`.
- Base de datos en una red `internal`, ruta de salud que responde 200, contenedores sin root y topes de memoria (~400 MB de uso real entre los dos entornos, §6).
- Credenciales en su carpeta de Jenkins: `github-<proyecto>`, `<proyecto>-env-test` y `<proyecto>-env-prod`.

Lo que hace quien administra la instancia cuando recibe el formulario lleno (`infra/segundo-proyecto/DATOS-PARA-LA-INSTANCIA.md`):

1. **Revisar su `Jenkinsfile`** antes del primer build: corre con acceso a Docker en la instancia compartida (§7, riesgo del grupo `docker`).
2. **Publicar sus dominios** en el proxy y añadirlos al certificado compartido, con el tamaño de subida y los WebSockets del formulario:
   ```sh
   sudo -E bash infra/proxy/agregar-sitio.sh <subdominio-prod> 8091 <tamaño> [ws]
   sudo -E bash infra/proxy/agregar-sitio.sh <subdominio-test> 8092 <tamaño> [ws]
   ```
3. **Jenkins:** crear la carpeta `<proyecto>` y un usuario para su responsable. En la carpeta, *Configure → Enable project-based security*: a ese usuario *Job* (Build, Cancel, Configure, Create, Read, Workspace), *Credentials* (Create, Update, View) y *Run* (Replay). Él crea ahí sus credenciales y su job Multibranch con las mismas reglas del §7 (filtro `develop test prod PR-*`, sin PR de forks).
4. Darle la *Payload URL* del webhook (la misma de SpotIt) y la IP pública para sus subdominios.
5. Tras su primer despliegue: `sudo bash infra/ec2/revisar-instancia.sh` debe terminar en «Sin problemas».

## 14. Lista de verificación

- [ ] Instancia Ubuntu 24.04, `t3.small` (o mayor), **30 GB**; llave `.pem`/`.ppk` fuera del repo.
- [ ] Grupo de seguridad: 22 (tu IP), 80, 443, 8080 y nada más.
- [ ] `configurar-ec2.sh` terminó: versiones, `certbot.timer` activo, swap de 4 GB, IP y contraseña de Jenkins; sesión SSH reabierta.
- [ ] Subdominios de DuckDNS (de cada integrante) apuntando a la IP.
- [ ] `agregar-sitio.sh` para cada dominio; `sudo certbot certificates` muestra **un** certificado (`equipo`) con todos; `sudo certbot renew --dry-run` sin errores.
- [ ] Jenkins: plugins sugeridos + GitHub Integration, admin con contraseña fuerte, sin lectura anónima, Jenkins URL correcta, un ejecutor.
- [ ] Autorización por proyecto; carpeta `spotit` con las credenciales `github-spotit`, `spotit-env-test` y `spotit-env-prod` dentro (no en *System*).
- [ ] Job Multibranch con el filtro `develop test prod PR-*` y sin PR de forks; webhook (push + pull request) entregado (✔ verde en GitHub).
- [ ] Un push a `develop` corre CI sin desplegar; fusionar en `test` despliega `spotit-test`; fusionar en `prod` despliega `spotit-prod`.
- [ ] `https://` de cada entorno abre la app con candado; `/api/health/` responde `ok`; foto subida y visible; aviso push recibido en un celular.
- [ ] `docker ps` solo muestra puertos en `127.0.0.1`; `free -m` y `docker stats` dentro del presupuesto.
- [ ] Respaldo de `pgdata` y `media` probado y copiado fuera de la instancia.
- [ ] Segundo proyecto: carpeta y usuario en Jenkins, sus dos dominios en el certificado `equipo`, desplegado en 8091/8092.
- [ ] `sudo bash infra/ec2/revisar-instancia.sh` termina en «Sin problemas» (guardar la salida como evidencia).
