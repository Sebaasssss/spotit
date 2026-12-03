# Despliegue en AWS (EC2 + Docker + Jenkins + proxy con certbot)

Guía paso a paso para llevar SpotIt (y el segundo proyecto del equipo) a **una sola** instancia EC2 con Ubuntu, siguiendo el método de la materia (Notion, unidades 1 a 3): SSH (`.pem`) o PuTTY (`.ppk`), Docker desde el repositorio oficial, Jenkins LTS con apt, IP elástica, **un solo dominio** de DuckDNS, dos pipelines por repositorio con un webhook, y nginx con certbot. **Todavía no se ha desplegado nada**: este documento y los archivos de `infra/` describen cómo se hará.

Archivos:

| Archivo | Para qué |
|---|---|
| [`infra/ec2/configurar-ec2.sh`](../infra/ec2/configurar-ec2.sh) | Prepara la instancia: Git, Docker, Jenkins (con `/tmp` de 2 GB, un ejecutor y memoria acotada), swap y Docker con logs y caché acotados. Idempotente; sirve como *user data* o por SSH. |
| [`infra/proxy/`](../infra/proxy/proxy.sh) | El proxy del equipo en Docker: `docker-compose.yml` (nginx + certbot), `rutas.txt` (una ruta por proyecto y entorno) y `proxy.sh` (`iniciar`, `certificado`, `recargar`, `estado`). |
| [`infra/ec2/desplegar.sh`](../infra/ec2/desplegar.sh) | Levanta un entorno (`test` o `prod`) con su propio `docker compose -p`, espera a que esté sano y comprueba `/api/health/`. Lo usa Jenkins. |
| [`Jenkinsfile`](../Jenkinsfile) | Lo usan los dos pipelines de SpotIt (`spotit-test` y `spotit-prod`): pruebas y despliegue del entorno de su rama. |
| [`docker-compose.yml`](../docker-compose.yml) | Servicios, redes con alias, volúmenes y topes de memoria. |
| [`infra/ec2/revisar-instancia.sh`](../infra/ec2/revisar-instancia.sh) | Solo lee: proyectos, puertos publicados (solo `127.0.0.1`), puertos del host, memoria, disco, proxy, certificado y HTTPS de cada nombre. Evidencia para la rúbrica. |
| [`infra/segundo-proyecto/`](../infra/segundo-proyecto/GUIA.md) | Guía, plantillas y formulario para integrar el segundo proyecto del equipo en esta instancia (§13). |
| [`infra/docker-manual.sh`](../infra/docker-manual.sh) | La misma arquitectura sin Compose, con los comandos de clase (didáctico, para local). |
| [`infra/proxy/prueba-local/`](../infra/proxy/prueba-local/probar.sh) | Prueba en local la cadena de la EC2 (el bloque de ruta de `proxy.sh` con HTTPS → nginx del contenedor → Django) para correr el e2e detrás de ella. |

## 1. Arquitectura

```mermaid
flowchart TB
  usuario(["Navegador / PWA"])
  github(["GitHub<br/>1 webhook por repo"])

  subgraph ec2["EC2 Ubuntu con IP elástica — grupo de seguridad: 22 (tu IP), 80, 443, 8080"]
    subgraph px["proyecto proxy (Docker)"]
      proxy["nginx<br/>:80 y :443, un solo certificado"]
      certbot["certbot<br/>renew cada 12 h"]
    end
    jenkins["Jenkins LTS (apt) :8080<br/>spotit-test · spotit-prod<br/>(y los 2 del segundo proyecto)"]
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

  usuario -- "https://spotit.DOMINIO" --> proxy
  usuario -- "https://spotit-test.DOMINIO" --> proxy
  usuario -- "https://DOMINIO (portada)" --> proxy
  proxy --> webp
  proxy --> webt
  proxy --> otro
  github -- "http://IP:8080/github-webhook/" --> jenkins
  jenkins -- "push a prod: desplegar.sh prod" --> prod
  jenkins -- "push a test: desplegar.sh test" --> test
  webp --> apip --> dbp
  wp --> dbp
  webt --> apit --> dbt
  wt --> dbt
  wp --> push
  wt --> push
```

- **Un solo dominio para todo el equipo** (una sola instancia): `DOMINIO`, p. ej. `equipo.duckdns.org`. DuckDNS resuelve también sus subnombres, así que cada proyecto y entorno tiene el suyo **dentro de ese mismo dominio**:

  | Dirección | Destino | Qué es |
  |---|---|---|
  | `https://DOMINIO` | portada del proxy | Enlaces a todos los proyectos y entornos |
  | `https://spotit.DOMINIO` | `127.0.0.1:8081` | SpotIt, producción (rama `prod`) |
  | `https://spotit-test.DOMINIO` | `127.0.0.1:8082` | SpotIt, pruebas (rama `test`) |
  | `https://<proyecto>.DOMINIO` | `127.0.0.1:8091` | Segundo proyecto, producción |
  | `https://<proyecto>-test.DOMINIO` | `127.0.0.1:8092` | Segundo proyecto, pruebas |

  Se usan subnombres y no rutas (`DOMINIO/spotit`, `DOMINIO/spotit-test`) porque con rutas test y prod serían el mismo origen: compartirían cookies de sesión, almacenamiento sin conexión y service worker, y la PWA de un entorno pisaría la del otro.
- **Una sola configuración HTTPS para todos los proyectos:** el nginx del proxy termina el TLS de todos los nombres con **un solo certificado** de Let's Encrypt que los incluye a todos y reenvía a `127.0.0.1:<puerto>` de cada proyecto. Ningún contenedor de un proyecto publica puertos hacia fuera.
- **Un proyecto de Compose por entorno:** `docker compose -p spotit-test` y `-p spotit-prod`. Compose antepone el proyecto a redes, volúmenes y contenedores (`spotit-prod_pgdata`, `spotit-prod-db-1`), así que los entornos no comparten nada.
- **Redes de cada entorno:** `spotit-publica` (frontend `web`, backend `api`, push-worker; con salida a internet, que el worker necesita para los avisos) y `spotit-datos` con `internal: true` (db `basedatos`, backend, push-worker): la base no tiene salida a internet ni puertos publicables.
- **Cadena de un request:** navegador → nginx del proxy (TLS; fija `X-Forwarded-Proto: https` y **sobrescribe** `X-Forwarded-For` con la IP real) → nginx del contenedor (sirve la PWA, añade su IP a `X-Forwarded-For`) → gunicorn. Django confía en `X-Forwarded-Proto` (`SECURE_PROXY_SSL_HEADER`) y toma la IP del cliente de la penúltima entrada (`NUM_PROXIES=2`) para los límites de intentos.

### Puertos

**Grupo de seguridad** (lo único accesible desde fuera):

| Puerto | Qué | Origen |
|---|---|---|
| 22 | SSH | **Solo tu IP** |
| 80 | nginx del proxy: reto de Let's Encrypt y redirección a HTTPS | 0.0.0.0/0 |
| 443 | nginx del proxy: todos los proyectos por HTTPS | 0.0.0.0/0 |
| 8080 | Jenkins (y el webhook de GitHub) | 0.0.0.0/0 (lo pide la rúbrica) |

Nada más: ni 3306, ni 5432, ni 8000, ni los puertos locales de abajo.

**Puertos locales** (solo `127.0.0.1`, **no** van en el grupo de seguridad; los usa el proxy, que corre con la red del host):

| Puerto | Proyecto |
|---|---|
| 8081 | spotit-prod |
| 8082 | spotit-test |
| 8091 | segundo proyecto, prod |
| 8092 | segundo proyecto, test |

## 2. Crear la instancia

1. **AMI:** Ubuntu Server 24.04 LTS (64 bits, x86).
2. **Tipo:** `t3.small` (2 vCPU, 2 GB). Si el laboratorio permite `t3.medium` (4 GB), úsala: con dos proyectos en dos entornos más Jenkins, 2 GB obliga a usar swap (ver §6).
3. **Disco: 30 GB gp3.** Los 8 GB por defecto no alcanzan: Jenkins, las imágenes de dos proyectos, la caché de build y 4 GB de swap.
4. **Par de llaves:** crea uno nuevo. `.pem` para SSH (Linux, macOS, PowerShell) o `.ppk` para PuTTY. Guárdalo fuera del repo; no se puede volver a descargar.
5. **Grupo de seguridad:** las reglas de la tabla de §1. **Nunca** abras 5432, 8000 ni los 808x locales.
6. **User data** (opcional): en *Advanced details → User data* pega el contenido de `infra/ec2/configurar-ec2.sh`. Corre como root al primer arranque; la salida queda en `/var/log/cloud-init-output.log`.

### IP elástica (obligatoria)

Como en el Notion: *EC2 → Red y seguridad → Direcciones IP elásticas → Asignar dirección IP elástica → Asignar*. Después, con la IP seleccionada, *Acciones → Asociar dirección IP elástica*: tipo de recurso **Instancia**, la instancia de la EC2, IP privada y reasociación en blanco. Así la IP no cambia al reiniciar el laboratorio, y DuckDNS, el certificado y el webhook siguen valiendo.

### DuckDNS: un solo dominio para el equipo

1. Entra a <https://www.duckdns.org> con tu cuenta de GitHub.
2. En *domains* crea **un** subdominio (p. ej. `equipo` → `equipo.duckdns.org`). Es el `DOMINIO` de todo el equipo; el segundo proyecto no crea otro.
3. Cambia su IP por la **IP elástica** y pulsa *update ip*.
4. Comprueba que el dominio y sus subnombres resuelven a la IP elástica (DuckDNS responde por cualquier subnombre del dominio):
   ```sh
   nslookup equipo.duckdns.org
   nslookup spotit-test.equipo.duckdns.org
   ```

El **token** de DuckDNS es secreto: no va al repo.

## 3. Conectarse

```sh
chmod 400 spotit.pem
ssh -i spotit.pem ubuntu@IP_ELASTICA
```

Con PuTTY: *Session → Host* `ubuntu@IP_ELASTICA`, *Connection → SSH → Auth → Credentials* el `.ppk`.

## 4. Configurar la EC2 (`configurar-ec2.sh`)

Si no lo pusiste como *user data*, clona el repo en el servidor (hace falta para `infra/`; Jenkins clona su propia copia) y córrelo:

```sh
git clone -b develop https://github.com/TU_USUARIO/spotit.git ~/spotit   # repo privado: usuario + token de solo lectura como contraseña
sudo bash ~/spotit/infra/ec2/configurar-ec2.sh
exit    # vuelve a entrar para que ubuntu use docker sin sudo
```

Qué hace, en el orden de la clase y con lo que necesita una instancia compartida:

1. `apt update` + Git.
2. Docker desde el repo oficial (llave en `/etc/apt/keyrings/docker.asc`, `docker.list`, `docker-ce … docker-compose-plugin`).
3. `usermod -aG docker` para `ubuntu`.
4. Jenkins LTS (`fontconfig openjdk-21-jre`, llave `jenkins.io-2026.key`, repo `debian-stable`, `systemctl`), `jenkins` en el grupo `docker`, **máximo de Java 512 MB** (override de systemd) y **un solo ejecutor** (`init.groovy.d/un-ejecutor.groovy`).
   - **«Configuración importante» del Notion:** `/tmp` como `tmpfs` de **2 GB**, permanente con `/etc/systemd/system/tmp.mount` (`daemon-reload`, `enable`). Sin eso, Jenkins marca sus ejecutores como *offline* porque `/tmp` tiene menos de 1 GB libre. El script lo comprueba con `df -h /tmp` y reinicia Jenkins.
5. Swap de 4 GB con `swappiness=10`; logs de Docker rotados (10 MB × 3) y caché de build con tope de 3 GB (`/etc/docker/daemon.json`).

Al final imprime versiones, el tamaño de `/tmp`, swap, disco libre, IP pública y la contraseña inicial de Jenkins.

## 5. Proxy inverso y certificado (`infra/proxy/`)

El proxy del equipo corre en Docker, igual que los proyectos: un servicio **nginx** (proxy inverso, red del host, puertos 80 y 443) y un servicio **certbot** (emisión con `certonly --webroot` y renovación en bucle cada 12 h, como en el Notion). Las rutas están en [`infra/proxy/rutas.txt`](../infra/proxy/rutas.txt): un subnombre, su puerto local, el tamaño máximo de subida y si usa WebSockets.

```sh
cd ~/spotit
cp infra/proxy/.env.example infra/proxy/.env
nano infra/proxy/.env            # DOMINIO=equipo.duckdns.org y CERTBOT_EMAIL=tu@correo
bash infra/proxy/proxy.sh iniciar        # genera la configuración y levanta nginx (solo HTTP)
bash infra/proxy/proxy.sh certificado    # un certificado con todos los nombres y pasa a HTTPS
```

Qué hace:

1. **`iniciar`:** genera `infra/proxy/generado/` (no se versiona): un bloque `server` por nombre de `rutas.txt` más la portada (`https://DOMINIO`). Cada bloque reenvía a `127.0.0.1:<puerto>` con `Host`, `X-Real-IP`, `X-Forwarded-Proto`, `X-Forwarded-Host`, `X-Forwarded-Port` y `X-Forwarded-For` **sobrescrito**, y su `client_max_body_size` (SpotIt: `12m`, fotos de hasta 10 MB más el formulario). Levanta nginx y valida con `nginx -t`. Sin certificado todo responde por HTTP y `/.well-known/acme-challenge/` queda listo para el reto.
2. **`certificado`:** comprueba con el servicio de metadatos que **todos** los nombres resuelven a la IP de la instancia (si alguno no, se detiene antes de gastar intentos de Let's Encrypt: límite de 5 fallos por hora). Después corre `certbot certonly --webroot -w /var/www/certbot --cert-name DOMINIO -d DOMINIO -d spotit.DOMINIO -d spotit-test.DOMINIO …`, regenera la configuración con HTTPS (http → https con 301; un nombre que no es del equipo recibe el TLS rechazado), recarga nginx y levanta el servicio `certbot` de renovación.
3. **Renovación:** el servicio `certbot` corre `certbot renew --webroot` cada 12 h y renueva cuando faltan menos de 30 días; nginx recarga su configuración cada 6 h para tomar el certificado nuevo.
4. **`recargar`:** tras cambiar el puerto o el tamaño de una ruta. Si se **agrega un nombre** (el segundo proyecto), se usa `certificado`, que vuelve a emitir el certificado con todos.

Comprobaciones:

```sh
bash infra/proxy/proxy.sh estado     # contenedores, certificado (nombres y caducidad) y respuesta de cada nombre
docker compose -p proxy logs nginx --tail 20
```

**Riesgo del certificado único:** Let's Encrypt valida todos los nombres en cada emisión y renovación. Con un solo dominio de DuckDNS y la IP elástica, todos apuntan siempre a la misma IP; el riesgo queda en que alguien borre el dominio o cambie su IP en DuckDNS.

## 6. Memoria en 2 GB

Jenkins, el proxy, los dos entornos de SpotIt y el segundo proyecto comparten la instancia. Medidas:

- **Topes por contenedor** (`mem_limit` en el compose, ajustables por entorno en el `.env`) y Postgres con `shared_buffers` y `max_connections` bajos.
- **Jenkins** con `-Xmx512m` y **un solo ejecutor**: nunca corren dos pipelines a la vez.
- Las imágenes se construyen una sola vez por pipeline (en el despliegue).
- **4 GB de swap** para los picos de los builds (Vite, TypeScript, `npm ci`), que serán lentos pero no mueren. El `/tmp` en memoria solo ocupa lo que de verdad se usa.

Presupuesto estimado (se mide en el despliegue con `free -m` y `docker stats --no-stream`):

| Qué | Tope | Uso esperado en reposo |
|---|---|---|
| Ubuntu, Docker | — | ~300 MB |
| Proxy: nginx / certbot | 64m / 128m | ~30 MB |
| Jenkins (`-Xmx512m`) | — | ~600 MB |
| spotit-prod: db / backend (2 workers) / push-worker / frontend | 256m / 320m / 160m / 64m | ~330 MB |
| spotit-test: db / backend (1 worker) / push-worker / frontend | 192m / 224m / 128m / 64m | ~230 MB |
| Segundo proyecto (prod + test) | ~320m por entorno | ~400 MB |
| **Total** | | **~1.9 GB** (al límite: el swap absorbe los builds) |

Valores en el `.env` de cada entorno:

| Variable | prod | test |
|---|---|---|
| `WEB_CONCURRENCY` | 2 | 1 |
| `DB_MEM` / `BACKEND_MEM` / `WORKER_MEM` / `FRONTEND_MEM` | `256m` / `320m` / `160m` / `64m` | `192m` / `224m` / `128m` / `64m` |
| `DB_SHARED_BUFFERS` / `DB_MAX_CONNECTIONS` | `64MB` / `30` | `32MB` / `20` |

Si un contenedor llega a su tope, Docker lo reinicia (`restart: unless-stopped`) y `docker inspect` muestra `OOMKilled: true`: sube ese tope y baja otro.

## 7. Jenkins: dos pipelines y un webhook

1. Abre `http://IP_ELASTICA:8080` y pega la contraseña inicial (`sudo cat /var/lib/jenkins/secrets/initialAdminPassword`).
2. *Install suggested plugins*. Después, en *Manage Jenkins → Plugins*, instala **GitHub Integration** (*GitHub Integration Plugin for Jenkins*), como en clase.
3. Crea el **usuario administrador** con contraseña fuerte. En *Manage Jenkins → Security*: sin acceso anónimo de lectura y, en *Authorization*, **Project-based Matrix Authorization Strategy** (plugin *Matrix Authorization Strategy*): tu usuario con todos los permisos y *Authenticated Users* solo con *Overall/Read*. Así cada proyecto da permisos dentro de su carpeta (paso 5).
4. En el dashboard, los ejecutores deben verse **en línea**. Si salen *offline*, falta el `/tmp` de 2 GB (§4): `df -h /tmp`.
5. **Una carpeta por proyecto.** *New Item → Folder* `spotit`. El segundo proyecto tendrá su carpeta `<proyecto>` (§13). Las credenciales se crean **dentro de la carpeta** (*spotit → Credentials → Folder → Global credentials → Add credentials*), no en *System*: así los pipelines de un proyecto no pueden leer los `.env` del otro. Nada de esto va al repo ni a un archivo del servidor:

   | ID | Tipo | Contenido |
   |---|---|---|
   | `github-spotit` | *Username with password* | Usuario de GitHub y, como contraseña, un token de solo lectura del repo (*fine-grained* con *Contents: Read* y *Metadata: Read*). |
   | `spotit-env-test` | *Secret file* | El `.env` del entorno de pruebas (§8). |
   | `spotit-env-prod` | *Secret file* | El `.env` de producción (§8). |

6. **Dos pipelines**, dentro de la carpeta `spotit` (*New Item → Pipeline*), como en el Notion («Crear un pipeline» y «GitHub Hook Trigger»). Son iguales salvo la rama:

   | Campo | `spotit-test` | `spotit-prod` |
   |---|---|---|
   | *Triggers* | **GitHub hook trigger for GITScm polling** | igual |
   | *Pipeline → Definition* | **Pipeline script from SCM** | igual |
   | *SCM* | **Git**: URL del repo y credencial `github-spotit` | igual |
   | *Branches to build* | `*/test` | `*/prod` |
   | *Script Path* | `Jenkinsfile` | igual |

7. **Un solo webhook en el repo** (*Settings → Webhooks → Add webhook*), como en el Notion:
   - *Payload URL*: `http://IP_ELASTICA:8080/github-webhook/`
   - *Content type*: `application/json`; *Secret*: en blanco.
   - *SSL verification*: **Disable** (Jenkins va por HTTP en el 8080).
   - *Which events*: **Just the push event**; *Active*: marcado.

   Tras guardarlo, *Recent Deliveries* debe mostrar respuesta `200`. Con un push a `test`, Jenkins lanza **solo** `spotit-test` (el trigger compara la rama del push con *Branches to build* de cada job); con un push a `prod`, solo `spotit-prod`.

### Qué hace cada pipeline

Los dos usan el mismo `Jenkinsfile`, que toma el entorno de la rama que trajo el job (y falla si no es `test` o `prod`):

| Etapa | `spotit-test` | `spotit-prod` |
|---|---|---|
| Checkout | rama `test` | rama `prod` |
| Backend: ruff + `manage.py test` | ✔ | ✔ |
| Frontend: oxlint + typecheck + vitest | ✔ | ✔ |
| Despliegue (`desplegar.sh`) | `spotit-test` con `spotit-env-test`, en `127.0.0.1:8082` | `spotit-prod` con `spotit-env-prod`, en `127.0.0.1:8081` |

- Las pruebas del backend corren con `docker compose -p spotit-ci-<entorno>-<build> -f docker-compose.yml` (sin el override): solo `db` y `backend`, **sin publicar puertos**, con un `.env` de CI generado en el momento (valores aleatorios, no secretos) y `down -v --rmi local` al terminar la etapa.
- **El despliegue** solo llega si todas las pruebas pasaron: el Jenkinsfile copia la credencial del entorno a `./.env` (permisos 600), corre `infra/ec2/desplegar.sh test|prod` y borra el `.env` pase lo que pase. Los contenedores conservan sus variables; el archivo no se queda en el disco.
- `desplegar.sh` se niega a desplegar si el `.env` publica fuera de `127.0.0.1`, tiene `DEBUG` activo, le faltan `HTTP_PORT` o `DOMINIO`, o la base no apunta a `basedatos`. Al final comprueba `/api/health/` por el puerto local con el `Host` del dominio.
- `develop` y las ramas de trabajo no tienen pipeline en Jenkins: se prueban en local (linters, pruebas y e2e) antes de cada PR, y el pipeline de `test` vuelve a correr todas las pruebas antes de desplegar.
- **Playwright no corre en Jenkins**: las pruebas e2e se ejecutan en local contra el compose (`cd frontend && npx playwright test`).

### Riesgo: `jenkins` en el grupo `docker`

Pertenecer al grupo `docker` equivale a ser **root en la instancia**: quien controle un build puede montar `/` en un contenedor. Es necesario porque el pipeline construye y levanta contenedores (el Notion también lo indica). Mitigaciones:

- Los pipelines solo construyen las ramas `test` y `prod` del repo propio, que solo cambian por PR.
- Usuario administrador con contraseña fuerte, sin lectura anónima, y Jenkins y sus plugins actualizados.
- Las credenciales son de solo lectura (GitHub) o están acotadas a un entorno (`.env`), y cada proyecto tiene las suyas en su carpeta.
- Opcional: limitar el 8080 en el grupo de seguridad a tu IP más los rangos de webhooks de GitHub (lista `hooks` de <https://api.github.com/meta>). La rúbrica lista el 8080 como accesible, así que por defecto queda abierto.

## 8. El `.env` de cada entorno

Se crea en tu equipo a partir de `.env.example` y se sube como credencial *Secret file* (§7). Un archivo por entorno, **con secretos distintos** (`SECRET_KEY`, contraseña de la base y claves VAPID):

```ini
# spotit-env-prod (para test: spotit-test.DOMINIO, HTTP_PORT=8082 y los valores de test de §6)
SECRET_KEY=…                       # python -c "import secrets; print(secrets.token_urlsafe(50))"
DEBUG=False
ALLOWED_HOSTS=spotit.equipo.duckdns.org
CSRF_TRUSTED_ORIGINS=https://spotit.equipo.duckdns.org
AUTH_COOKIE_SECURE=True
NUM_PROXIES=2
WEB_CONCURRENCY=2
POSTGRES_USER=spotit
POSTGRES_PASSWORD=…                # larga y aleatoria; la misma dentro de DATABASE_URL
POSTGRES_DB=spotit
DATABASE_URL=postgres://spotit:…@basedatos:5432/spotit
HTTP_BIND=127.0.0.1
HTTP_PORT=8081
DOMINIO=spotit.equipo.duckdns.org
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

Para cambiar un valor: edita tu copia, actualiza el archivo de la credencial en Jenkins (*Update* → *File*) y lanza otra vez el pipeline del entorno (*Build Now*).

## 9. Levantar y comprobar

El despliegue lo hace Jenkins con cada push a `test` o a `prod` (al fusionar un PR). Orden la primera vez:

1. Instancia, **IP elástica** y **DuckDNS** (§2); `configurar-ec2.sh` (§4).
2. Proxy: `proxy.sh iniciar` y `proxy.sh certificado` (§5). Hasta el primer despliegue, cada nombre responde `502`.
3. Jenkins: carpeta, credenciales, los dos pipelines y el webhook (§7).
4. PR `develop → test`: al fusionarlo, el push a `test` dispara `spotit-test`. Comprueba `https://spotit-test.DOMINIO`.
5. PR `test → prod`: dispara `spotit-prod`. Comprueba `https://spotit.DOMINIO`.
6. **Primer superadministrador** de cada entorno (una sola vez; los administradores se crean después desde el panel):
   ```sh
   docker exec -it spotit-prod-backend-1 python manage.py createsuperuser   # y spotit-test-backend-1
   ```

Comprobaciones en el servidor:

```sh
docker compose ls                                         # proxy, spotit-test y spotit-prod en running
docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'   # solo 127.0.0.1:8081/8082 publicados
curl -s https://spotit.equipo.duckdns.org/api/health/     # {"status": "ok", …}
bash infra/ec2/revisar-instancia.sh                       # termina en «Sin problemas»
```

En el navegador: la portada `https://DOMINIO` con los enlaces, candado válido, inicio de sesión, crear un reporte **con foto** (prueba el tamaño de subida y las URL firmadas de las fotos), instalar la PWA y, en un celular, activar los avisos y cambiar el estado del reporte desde el panel (prueba el push detrás del proxy).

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
- **Urgente:** en el pipeline `spotit-prod`, abre el último build **correcto** y usa *Replay*: vuelve a correr ese build con el mismo commit. *(Comprobarlo en el primer despliegue.)* Después, corrige con el flujo normal.
- **Cuidado con las migraciones:** si la versión nueva migró la base, restaura el respaldo previo (§10) antes de volver a una versión más vieja.

## 12. Flujo de ramas

`main` (subida inicial; ya no se toca) → `develop` →PR→ `test` →PR→ `prod`.

- `main` solo tiene la subida inicial (el primer commit del repo). La rama por defecto de GitHub es `develop`.
- Las ramas de trabajo (`feat/…`, `fix/…`, `docs/…`) salen de `develop` y vuelven a `develop` con PR.
- La promoción `develop → test → prod` se hace siempre con PR y solo la hace el responsable del proyecto. Nunca se fusiona ni se hace push directo a `main`, `test` ni `prod`.
- Cada push a `test` o a `prod` dispara su pipeline, que prueba y despliega su entorno.

## 13. El segundo proyecto en la misma instancia

El otro proyecto del equipo vive en su propio repositorio, independiente, y sigue [`infra/segundo-proyecto/GUIA.md`](../infra/segundo-proyecto/GUIA.md): reglas de la instancia, valores fijos, plantillas (`docker-compose.yml`, `.env.example`, `Jenkinsfile`, `infra/desplegar.sh`) y los requisitos de la rúbrica como criterios de aceptación. Resumen del contrato:

- Docker Compose con un proyecto por entorno: `docker compose -p <proyecto>-test` / `-p <proyecto>-prod`.
- **Un solo puerto publicado y solo en `127.0.0.1`: 8091 (prod) y 8092 (test).** Su `desplegar.sh` lo comprueba sobre el compose resuelto y no despliega si hay otro puerto, `container_name`, `network_mode: host` o redes `external`.
- Base de datos en una red `internal`, ruta de salud que responde 200, contenedores sin root y topes de memoria (~400 MB de uso real entre los dos entornos, §6).
- Sus direcciones son subnombres del dominio del equipo: `https://<proyecto>.DOMINIO` y `https://<proyecto>-test.DOMINIO`.
- Dos pipelines (`<proyecto>-test`, `<proyecto>-prod`) y un webhook en su repo, igual que §7; credenciales en su carpeta: `github-<proyecto>`, `<proyecto>-env-test` y `<proyecto>-env-prod`.

Lo que hace quien administra la instancia cuando recibe el formulario lleno (`infra/segundo-proyecto/DATOS-PARA-LA-INSTANCIA.md`):

1. **Revisar su `Jenkinsfile`** antes del primer build: corre con acceso a Docker en la instancia compartida (§7, riesgo del grupo `docker`).
2. **Agregar sus rutas** en `infra/proxy/rutas.txt` (quitar el `#` de sus dos líneas y poner su nombre corto, su tamaño de subida y `ws` si lo usa) y volver a emitir el certificado con todos los nombres:
   ```sh
   bash infra/proxy/proxy.sh certificado
   ```
3. **Jenkins:** crear la carpeta `<proyecto>` y un usuario para su responsable. En la carpeta, *Configure → Enable project-based security*: a ese usuario *Job* (Build, Cancel, Configure, Create, Read, Workspace), *Credentials* (Create, Update, View) y *Run* (Replay). Él crea ahí sus credenciales y sus dos pipelines como en §7.
4. Darle el `DOMINIO`, la IP elástica (para la *Payload URL* de su webhook) y su usuario de Jenkins.
5. Tras su primer despliegue: `bash infra/ec2/revisar-instancia.sh` debe terminar en «Sin problemas».

## 14. Lista de verificación

- [ ] Instancia Ubuntu 24.04, `t3.small` (o mayor), **30 GB**; llave `.pem`/`.ppk` fuera del repo.
- [ ] **IP elástica** asociada a la instancia.
- [ ] Grupo de seguridad: 22 (tu IP), 80, 443, 8080 y nada más.
- [ ] **Un** dominio de DuckDNS apuntando a la IP elástica; `nslookup` del dominio y de `spotit-test.DOMINIO` devuelve esa IP.
- [ ] `configurar-ec2.sh` terminó: versiones, `/tmp` de 2 GB, swap de 4 GB, IP y contraseña de Jenkins; sesión SSH reabierta.
- [ ] Proxy: `proxy.sh estado` muestra nginx y certbot corriendo y **un** certificado con todos los nombres; `https://DOMINIO` abre la portada.
- [ ] Jenkins: plugins sugeridos + GitHub Integration, admin con contraseña fuerte, sin lectura anónima, **ejecutores en línea**, un ejecutor.
- [ ] Carpeta `spotit` con las credenciales `github-spotit`, `spotit-env-test` y `spotit-env-prod` dentro (no en *System*).
- [ ] Pipelines `spotit-test` (`*/test`) y `spotit-prod` (`*/prod`) con «GitHub hook trigger for GITScm polling»; un solo webhook con entrega `200` en GitHub.
- [ ] Un push a `test` dispara solo `spotit-test` y despliega; un push a `prod` dispara solo `spotit-prod` y despliega.
- [ ] `https://spotit.DOMINIO` y `https://spotit-test.DOMINIO` abren la app con candado; `/api/health/` responde `ok`; foto subida y visible; aviso push recibido en un celular.
- [ ] `docker ps` solo muestra puertos en `127.0.0.1`; `free -m` y `docker stats` dentro del presupuesto.
- [ ] Respaldo de `pgdata` y `media` probado y copiado fuera de la instancia.
- [ ] Segundo proyecto: carpeta y usuario en Jenkins, sus dos rutas en `rutas.txt` y en el certificado, desplegado en 8091/8092 con sus dos pipelines.
- [ ] `bash infra/ec2/revisar-instancia.sh` termina en «Sin problemas» (guardar la salida como evidencia).
