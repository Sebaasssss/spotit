# Guía de integración: segundo proyecto en la instancia compartida

Este repositorio es **SpotIt**, el primer proyecto del equipo, ya construido y preparado para desplegarse. El segundo proyecto es **otra aplicación, en su propio repositorio**, que se desplegará en **la misma instancia EC2**: comparte con SpotIt el nginx del host (proxy inverso con HTTPS), el certificado de Let's Encrypt y Jenkins.

Este documento es la especificación para construir ese segundo proyecto de forma que cumpla la rúbrica de la materia y conviva con SpotIt sin romper nada. Se usa junto con el archivo de la rúbrica.

- **Prioridades:** la rúbrica decide **qué** debe tener la aplicación; esta guía decide **cómo** se integra con la instancia (puertos, nombres, Docker, Jenkins, ramas). Si algo de esta guía parece contradecir la rúbrica, se sigue esta guía en lo de infraestructura y se avisa a quien administra la instancia.
- **Lenguaje:** «debe» y «nunca» son obligatorios; «recomendado» es una sugerencia con motivo. Los valores de la tabla de §2 son fijos: no se eligen otros.
- **SpotIt es referencia, no punto de partida.** La rúbrica prohíbe reciclar proyectos: el segundo proyecto debe ser una aplicación distinta, con su propio tema, código e historial. Lo que sí se reutiliza son los **patrones de infraestructura** (Docker, compose, nginx, Jenkins, despliegue) y la forma de resolver requisitos comunes (roles, tokens, panel de superadmin). §7 dice dónde ver cada cosa en este repositorio.
- **Archivos de esta carpeta:** `GUIA.md` (este documento), `plantillas/` (archivos para copiar al repo del proyecto) y `DATOS-PARA-LA-INSTANCIA.md` (formulario que se devuelve lleno a quien administra la instancia).

---

## 1. Qué hay en la instancia

```
Internet ──443/80──▶ nginx del host + certbot (un bloque server por dominio, un solo certificado)
                       ├─▶ 127.0.0.1:8081  SpotIt prod      (docker compose -p spotit-prod)
                       ├─▶ 127.0.0.1:8082  SpotIt test      (docker compose -p spotit-test)
                       ├─▶ 127.0.0.1:8091  <proyecto> prod  (docker compose -p <proyecto>-prod)
                       └─▶ 127.0.0.1:8092  <proyecto> test  (docker compose -p <proyecto>-test)
Internet ──8080─────▶ Jenkins (apt, systemd), un ejecutor, una carpeta por proyecto
```

- Grupo de seguridad de la instancia: **solo 22 (SSH), 80, 443 y 8080 (Jenkins)**. Nada más se abre, tampoco el puerto de la base de datos.
- Instancia `t3.small` con **2 GB de RAM** y swap, compartida por Jenkins, los dos entornos de SpotIt y los dos del segundo proyecto. Por eso hay topes de memoria (§3).
- Ubuntu 24.04 con Docker y Compose v2. **No hay** Node, Python, Java ni bases de datos instaladas en el host: todo corre en contenedores, también las pruebas del pipeline.
- La instancia, el nginx del host, certbot, DuckDNS de SpotIt y la configuración global de Jenkins los administra el responsable de SpotIt (§10).

## 2. Valores fijos

Elige **una vez** el nombre corto del proyecto (`<proyecto>`): minúsculas, números y guiones, empieza con letra, máximo 31 caracteres, distinto de `spotit` (p. ej. `biblioteca`). Todo lo demás se deriva de él:

| Qué | Valor |
|---|---|
| Nombre corto | `<proyecto>` |
| Proyecto de Compose, prod | `<proyecto>-prod` |
| Proyecto de Compose, test | `<proyecto>-test` |
| Proyecto de Compose del CI | `<proyecto>-ci-<número de build>` |
| Puerto local, prod | **8091** (solo `127.0.0.1`) |
| Puerto local, test | **8092** (solo `127.0.0.1`) |
| Subdominio, prod | `<algo>.duckdns.org` en tu propia cuenta de DuckDNS |
| Subdominio, test | `<algo>-test.duckdns.org` en tu propia cuenta de DuckDNS |
| Carpeta en Jenkins | `<proyecto>` |
| Job en Jenkins | `<proyecto>` (Multibranch Pipeline dentro de su carpeta) |
| Credencial: lectura del repo | `github-<proyecto>` (Username with password) |
| Credencial: `.env` de test | `<proyecto>-env-test` (Secret file) |
| Credencial: `.env` de prod | `<proyecto>-env-prod` (Secret file) |
| Ramas permanentes | `main`, `develop`, `test`, `prod` |
| Presupuesto de memoria | ~400 MB de uso real sumando test y prod (topes en `.env.example`) |

## 3. Reglas de la instancia

**Debe:**
1. Correr completo con **Docker Compose** desde un `docker-compose.yml` en la raíz del repo (plantilla en `plantillas/docker-compose.yml`), igual en local y en la instancia.
2. Tener **exactamente un puerto publicado**, en el servicio que sirve la aplicación (el frontend con su servidor web), y en la instancia **solo en `127.0.0.1`**: `"${HTTP_BIND}:${HTTP_PORT}:<puerto interno>"`.
3. Servir todo desde **un solo origen**: el servidor web del frontend sirve la interfaz y hace proxy de `/api` al backend por la red de Docker (alias `api`). Así hay un solo dominio, un solo HTTPS y no hace falta CORS. Referencia: `frontend/nginx/default.conf` de SpotIt.
4. Poner la base de datos en una red con `internal: true` (sin salida a internet ni puertos), alcanzable solo por el backend con el alias `basedatos`.
5. Tener una **ruta de salud** (p. ej. `/api/salud`) que responda `200` solo cuando la app y su base funcionan. La usan el healthcheck del backend y `infra/desplegar.sh`.
6. Tener **healthcheck** en cada servicio y `depends_on` con `condition: service_healthy`.
7. Poner **topes de memoria** (`mem_limit`) a cada contenedor, ajustables por variables del `.env` (valores en `plantillas/.env.example`).
8. Correr cada contenedor **sin usuario root** (imagen sin privilegios o `USER` en el Dockerfile). Por eso el servidor web escucha en un puerto alto (8080) dentro del contenedor.
9. Aplicar las migraciones o el esquema de la base **al arrancar el backend** (entrypoint), sin pasos manuales.
10. Tomar **toda** la configuración de variables de entorno (`.env`), con un `.env.example` versionado que tenga todas las claves y ningún valor secreto.
11. Funcionar **detrás de dos proxies** (nginx del host con TLS → servidor web del contenedor → backend):
    - confiar en `X-Forwarded-Proto` para saber que la petición fue HTTPS (cookies `Secure`, redirecciones y URLs absolutas con `https`);
    - aceptar como host permitido el `DOMINIO` del entorno (y, si el framework revisa el origen, `https://DOMINIO` como origen de confianza);
    - para la IP real del cliente (límites de intentos), tomar la **penúltima** entrada de `X-Forwarded-For`: el nginx del host la sobrescribe con la IP real y el del contenedor añade la suya. Nunca la primera, que un cliente podría falsear. Referencia: `NUM_PROXIES` en `backend/config/settings.py` de SpotIt.
12. Aceptar subidas de hasta el tamaño que se declare en el formulario (por defecto 12 MB); el nginx del host corta lo que pase de ese tamaño con un `413`.

**Nunca:**
1. `container_name`, ni `name:` fijo en redes o volúmenes (Compose ya les antepone `<proyecto>-<entorno>`; un nombre fijo chocaría entre entornos o con SpotIt).
2. `network_mode: host`, `privileged: true` ni redes `external`.
3. Publicar puertos de la base de datos, del backend ni ninguno distinto del que le toca (8091 prod, 8092 test). Nunca usar 80, 443, 8080, 8081 ni 8082.
4. Instalar paquetes, servicios o configuraciones en el host, ni tocar el nginx del host, certbot o el grupo de seguridad.
5. Versionar secretos: `.env`, llaves, tokens, contraseñas, ni ponerlos en imágenes, en el compose o en el Jenkinsfile. Las variables que se incrustan en el build del frontend (p. ej. `VITE_*`) son públicas: nunca secretos ahí.
6. Usar `docker system prune`, `docker volume prune`, `docker rm`/`stop` sobre contenedores que no sean del proyecto, ni `docker compose down -v` sobre `<proyecto>-prod` (borra la base de producción).
7. Hacer `push` directo a `main`, `test` o `prod`, ni reescribir historial ya subido (`push --force`).

`infra/desplegar.sh` (plantilla) comprueba automáticamente las reglas 2 de «Debe» y 1 a 3 de «Nunca» sobre el compose resuelto, y se niega a desplegar si no se cumplen.

## 4. Estructura del repositorio del proyecto

Archivos obligatorios (pueden existir más):

| Ruta en el repo del proyecto | Qué es | Origen |
|---|---|---|
| `README.md` | Qué es la app, cómo levantarla en local, roles, cómo crear el primer superadministrador | Propio (referencia: `README.md` de SpotIt) |
| `.gitignore` | Debe ignorar `.env`, `.env.*` (excepto `!.env.example`), dependencias y builds | Referencia: `.gitignore` de SpotIt |
| `.env.example` | Todas las variables, sin valores secretos | `plantillas/.env.example` |
| `docker-compose.yml` | Servicios `db`, `backend`, `frontend`; redes y volúmenes | `plantillas/docker-compose.yml` |
| `backend/Dockerfile` y `backend/.dockerignore` | Imagen del backend, sin root, sin `.env` dentro | Referencia: `backend/Dockerfile` de SpotIt |
| `frontend/Dockerfile` y `frontend/.dockerignore` | Multi-stage: build y servidor web sin root en el puerto 8080 | Referencia: `frontend/Dockerfile` de SpotIt |
| `frontend/nginx/default.conf` (o equivalente) | Sirve la interfaz y hace proxy de `/api` a `api` | Referencia: `frontend/nginx/default.conf` de SpotIt |
| `Jenkinsfile` | CI en `develop` y PR; despliegue en `test` y `prod` | `plantillas/Jenkinsfile` |
| `infra/desplegar.sh` | Despliegue de un entorno en la instancia | `plantillas/desplegar.sh` |
| `docs/decisiones.md` | Registro breve de decisiones técnicas y pendientes | Referencia: `docs/decisiones.md` de SpotIt |

En `plantillas/` todo lo que hay que adaptar está marcado con `CAMBIAR`. Al resolver cada marca, se borra la palabra `CAMBIAR` de su comentario (y las líneas de cabecera que empiezan con `PLANTILLA`), así que antes del primer despliegue `grep -rn -e CAMBIAR -e PLANTILLA docker-compose.yml .env.example Jenkinsfile infra/` no debe devolver nada.

## 5. Ramas, commits y forma de trabajo

La rúbrica califica que se respete el flujo de despliegue y que el historial sea creíble.

1. **Flujo:** `main` (subida inicial; después ya no se toca) → `develop` →PR→ `test` →PR→ `prod`.
2. **Primer día:** crear el repo, subir a `main` una base mínima (README, `.gitignore`, estructura de carpetas) y crear desde ella `develop`, `test` y `prod`. Desde ese momento `main` no recibe más cambios.
3. **Trabajo diario:** cada cambio en una rama `feat/…`, `fix/…` o `docs/…` que sale de `develop` actualizado y vuelve a `develop` con pull request.
4. **Promoción:** `develop → test` y `test → prod`, siempre con pull request; la hace el responsable del proyecto. Fusionar en `test` despliega el entorno de pruebas y fusionar en `prod` despliega producción (§10).
5. **Commits pequeños** y con mensaje convencional en español: `feat:`, `fix:`, `docs:`, `test:`, `chore:`, `ci:`, uno por unidad lógica. Nunca un solo commit con todo el proyecto.
6. **Por fases:** antes de cada fase, un plan; después, linters y pruebas en verde, la verificación de §9 y un resumen de lo hecho. No adelantar funcionalidades de fases futuras.
7. Escribir pruebas para la lógica de negocio del backend (permisos por rol incluidos).

## 6. Requisitos de la rúbrica como criterios de aceptación

Cada punto se da por cumplido solo si se puede demostrar como se indica.

### 6.1 Generales
- **Objetivo:** el `README.md` explica en un párrafo qué problema resuelve la app y para quién.
- **Backend, frontend y base de datos:** tres servicios en el compose; el frontend consume la API del backend y el backend persiste en la base.
- **Al menos 2 roles,** más un **SuperAdmin**: cada rol con sus módulos propios (qué ve y qué puede hacer cada uno, listado en el README). El primer superadministrador se crea desde el servidor con un comando documentado en el README; los demás administradores se crean desde la app.
- **SuperAdmin con CRUDs de los catálogos principales:** el superadministrador crea, consulta, edita y elimina (o desactiva, si el registro ya se usa) los catálogos que alimentan la app, **desde la interfaz**, y gestiona usuarios (listar, crear, cambiar rol, activar o desactivar). Referencia: catálogo de categorías y gestión de usuarios de SpotIt (§7).
- **Contexto de seguridad** (cláusula [1]):
  - inicio de sesión y registro; contraseñas guardadas con hash fuerte, nunca en texto;
  - **tokens** de sesión (p. ej. JWT de acceso corto + renovación) y cierre de sesión;
  - **validación de datos de entrada en el backend** (tipos, longitudes, formatos), con mensajes de error claros; el frontend valida además para dar respuesta inmediata;
  - **roles y permisos aplicados en la API** (no solo ocultando botones): sin sesión `401`, sin permiso `403`; con pruebas automáticas de esos accesos denegados;
  - límite de intentos en login y registro;
  - cambio de contraseña propia;
  - secretos solo en variables de entorno.
- **Interfaz funcional y atractiva** (cláusula [2]): diseño consistente, accesible (contraste, etiquetas, foco visible, zonas táctiles de al menos 44 px), pensada primero para móvil, con estados de carga, vacío y error en cada pantalla, y **pocos pasos por acción** (crear, editar y desactivar desde la misma lista, con confirmación solo en lo destructivo).

### 6.2 En materia
- **Docker:** un Dockerfile por servicio propio, imágenes ligeras (multi-stage en el frontend), sin root, con `.dockerignore`; el compose levanta todo con `docker compose up --build`.
- **Redes de Docker:** red pública (frontend ↔ backend) y red `internal` (backend ↔ base), con alias.
- **IaC** (cláusula [3]): `Dockerfile`s, `docker-compose.yml`, `Jenkinsfile`, `.env.example` e `infra/desplegar.sh` en el repo.
- **Pipelines de test y prod:** el `Jenkinsfile` despliega `test` y `prod` en su propio entorno (§10) y corre linters y pruebas en `develop` y en los PR.
- **Webhook** de GitHub a Jenkins: cada push y cada PR lanza su build.
- **Sin puertos expuestos** (cláusula [4]): solo el puerto asignado, en `127.0.0.1`.
- **HTTPS por dominio** (cláusula [5]): cada entorno abre en `https://<su subdominio>` con candado válido, a través del proxy compartido.
- **Credenciales en Jenkins:** el `.env` de cada entorno y el token de GitHub son credenciales de Jenkins, nunca archivos en el repo o en el servidor.

### 6.3 No funcionales
- Todo bajo HTTPS (también test).
- Proyecto nuevo, no reciclado.
- Historial creíble y flujo de ramas respetado (§5).

### 6.4 Opcional (puntos extra): PWA
Instalable (manifest completo con iconos y `display: standalone`, service worker) y con un **indicador visible de "sin conexión"** en la interfaz. Referencia: `frontend/vite.config.ts`, `frontend/src/sw.ts` y `frontend/src/components/offline/` de SpotIt.

## 7. Dónde ver cada cosa en SpotIt

| Necesito… | En este repositorio |
|---|---|
| Compose con redes, alias, healthchecks y topes de memoria | `docker-compose.yml`, `docker-compose.override.yml` (solo desarrollo) |
| Dockerfile de backend sin root con migraciones al arrancar | `backend/Dockerfile`, `backend/entrypoint.sh`, `backend/healthcheck.py` |
| Frontend multi-stage servido por nginx sin root, proxy `/api`, caché correcta | `frontend/Dockerfile`, `frontend/nginx/default.conf` |
| Ruta de salud | `backend/core/views.py` (`/api/health/`) |
| Roles, permisos por rol en la API y pruebas de acceso denegado | `backend/accounts/models.py`, `backend/accounts/permissions.py`, `backend/accounts/tests/test_gestion_usuarios.py` |
| Login con JWT (access en memoria, refresh en cookie httpOnly), límites de intentos | `backend/accounts/views.py`, `backend/accounts/cookies.py`, `backend/config/settings.py` |
| Cambio de contraseña que cierra las demás sesiones | `backend/accounts/sesiones.py`, `frontend/src/routes/CambiarContrasena.tsx` |
| CRUD de catálogo del superadmin (borrar o desactivar) | `backend/reports/categorias_api.py`, `frontend/src/routes/admin/AdminCategorias.tsx` |
| Gestión de usuarios con bitácora | `backend/accounts/gestion.py`, `backend/accounts/admin_api.py`, `frontend/src/routes/admin/AdminUsuarios.tsx` |
| Confirmación de acciones destructivas | `frontend/src/components/Dialogo.tsx` |
| Funcionar detrás del proxy (HTTPS, IP real, hosts permitidos) | `backend/config/settings.py` (`SECURE_PROXY_SSL_HEADER`, `NUM_PROXIES`, `ALLOWED_HOSTS`) |
| Jenkinsfile con CI y despliegue por rama | `Jenkinsfile` |
| Despliegue de un entorno | `infra/ec2/desplegar.sh` |
| Cómo está montada la instancia | `docs/despliegue.md` |
| Registro de decisiones | `docs/decisiones.md` |

## 8. Plan de trabajo recomendado

Entrega: **miércoles 9 de diciembre de 2026**. Cada fase termina con commits pequeños, PR a `develop` y la verificación de §9.

1. **Base:** repo, ramas (§5), compose con `db`/`backend`/`frontend`, ruta de salud, Dockerfiles sin root, `.env.example`, README. Comprobar §9.1.
2. **Autenticación y roles:** registro, login con tokens, roles, permisos en la API, primer superadministrador por comando, pruebas de accesos denegados.
3. **Módulos de la app y catálogos:** los módulos de cada rol y los CRUDs del superadministrador (catálogos y usuarios), con validación en el backend y pruebas.
4. **Interfaz:** pulido visual, móvil primero, estados de carga/vacío/error, confirmaciones, cambio de contraseña. Opcional: PWA.
5. **Pipeline y despliegue:** `Jenkinsfile` con las etapas de pruebas reales, `infra/desplegar.sh`, `grep CAMBIAR` vacío, `docs/decisiones.md`. Comprobar §9.2.
6. **Integración:** llenar `DATOS-PARA-LA-INSTANCIA.md` y entregarlo (§10); después, PR `develop → test` y `test → prod`.

## 9. Antes de dar algo por terminado

### 9.1 En local
```sh
cp .env.example .env                  # rellenar secretos de prueba; HTTP_BIND=0.0.0.0 en local
docker compose config --quiet          # sin salida = compose válido
docker compose up -d --build --wait    # todos los servicios «Healthy»
docker compose ps                      # un solo puerto publicado, el del frontend
curl -fsS http://localhost:$HTTP_PORT$RUTA_SALUD   # 200
```
Además: linters y pruebas del backend y del frontend en verde, y cada pantalla revisada en 390×844 (móvil) y en escritorio.

### 9.2 Lo que comprobará el despliegue
Simula las reglas de la instancia en local, con `HTTP_BIND=127.0.0.1` y `HTTP_PORT=8092` en el `.env` (permisos 600):
```sh
PROYECTO=<proyecto> bash infra/desplegar.sh test
```
Debe terminar en `Desplegado <proyecto>-test`, después de «correcto: un solo puerto, 127.0.0.1:8092» y `HTTP 200` en la ruta de salud. Para bajarlo: `docker compose -p <proyecto>-test down` (sin `-v` si se quieren conservar los datos).

### 9.3 Una vez desplegado
```sh
curl -sI https://<subdominio-test>/            # HTTP/1.1 200 (o 302 a la portada), certificado válido
curl -s  https://<subdominio-test>$RUTA_SALUD  # 200
```

## 10. Integración con la instancia

**Lo hace el responsable del proyecto:**
1. Crear en **su** cuenta de DuckDNS los dos subdominios (prod y test), apuntando a la IP pública de la instancia que le den.
2. Llenar `DATOS-PARA-LA-INSTANCIA.md` y entregarlo a quien administra la instancia.
3. Crear en GitHub un **token fine-grained** solo para su repo, con permisos de solo lectura: *Contents: Read*, *Metadata: Read* y *Pull requests: Read*.
4. Con el usuario de Jenkins que le den (con permisos solo en su carpeta), dentro de la carpeta `<proyecto>`:
   - crear las credenciales `github-<proyecto>` (usuario de GitHub + el token), `<proyecto>-env-test` y `<proyecto>-env-prod` (*Secret file*, cada una con su `.env` lleno: `HTTP_BIND=127.0.0.1`, `HTTP_PORT` 8092 o 8091, `DOMINIO`, `DEBUG=False`, secretos distintos por entorno);
   - crear el job **Multibranch Pipeline** `<proyecto>`: fuente GitHub con `github-<proyecto>`, *Discover branches*, *Discover pull requests from origin* y **ninguno** *from forks*, filtro por nombre `develop test prod PR-*`, *Build Configuration* `by Jenkinsfile`, escaneo periódico de respaldo (15 min).
5. En su repo de GitHub, el **webhook**: *Payload URL* la que le den (`https://<dominio de Jenkins>/github-webhook/` o `http://<IP>:8080/github-webhook/`), `application/json`, eventos *Pushes* y *Pull requests*.
6. PR `develop → test`: al fusionar, Jenkins despliega `<proyecto>-test`. Comprobar §9.3. Después, PR `test → prod`.
7. Crear el primer superadministrador de cada entorno con el comando del README, ejecutado en el contenedor del backend (`docker exec -it <proyecto>-prod-backend-1 …`); si no tiene acceso a la instancia, se lo pide a quien la administra.

**Lo hace quien administra la instancia** (con los datos del formulario):
- publicar los dos subdominios en el nginx del host y añadirlos al certificado compartido (`infra/proxy/agregar-sitio.sh` de SpotIt);
- crear la carpeta `<proyecto>` en Jenkins y el usuario con permisos solo en ella;
- revisar el `Jenkinsfile` del proyecto antes del primer build (el pipeline corre con acceso a Docker en una instancia compartida);
- comprobar con `infra/ec2/revisar-instancia.sh` que los puertos, la memoria y el certificado siguen bien.

## 11. Fuera del alcance del proyecto

La instancia EC2 y su grupo de seguridad, el nginx del host, certbot y el certificado, la configuración global de Jenkins (plugins, ejecutores, memoria), el DuckDNS de SpotIt y todo lo que esté en el repositorio de SpotIt. Si algo de eso hace falta cambiarlo, se pide a quien administra la instancia; nunca se cambia desde el proyecto.

## 12. Problemas comunes

| Síntoma | Causa probable |
|---|---|
| `502 Bad Gateway` en el dominio | Nada escucha en `127.0.0.1:8091/8092`: el entorno no está levantado o publica en otro puerto |
| `400 Bad Request` o «host no permitido» | `DOMINIO` no está en los hosts permitidos del framework |
| Login funciona en local pero no en el dominio (403/CSRF) | Falta `https://DOMINIO` como origen de confianza o no se confía en `X-Forwarded-Proto` |
| La cookie de sesión no se guarda | Cookie `Secure` sin que la app sepa que va por HTTPS (`X-Forwarded-Proto`) |
| `413 Request Entity Too Large` | Subida mayor que el tamaño declarado en el formulario |
| Un contenedor se reinicia solo | Llegó a su tope de memoria (`docker inspect` muestra `OOMKilled: true`) |
| El build de Jenkins tarda mucho | Normal en 2 GB: un solo ejecutor y swap; no lanzar builds en paralelo |
| `desplegar.sh` dice que el compose no cumple las reglas | Hay más de un puerto publicado, un `container_name`, red `external` o el puerto no es el del entorno |
