# Gestión del proceso de desarrollo en SpotIt

Cómo el proyecto aplica los marcos vistos en las exposiciones de la materia. Todo lo que se menciona existe en el repositorio; lo que solo está documentado (aún no automatizado) se indica así.

## Scrum y Agile Alliance: incrementos pequeños

- **Fases como incrementos.** El producto se construyó en fases cortas, cada una con un objetivo entregable: base, autenticación, reportes, mapa y votos, modo sin conexión, panel de administración, avisos push e infraestructura.
- **Planeación antes de construir.** Al inicio de cada fase se propone un plan y no se escribe código hasta que el responsable lo aprueba (regla de `CLAUDE.md`). Es el equivalente a la planeación del *sprint*.
- **Definición de terminado.** Una fase termina con linters y pruebas en verde (backend, vitest y Playwright), una revisión de diseño y un resumen de lo hecho y lo pendiente. Es la revisión del *sprint*.
- **Pendientes visibles.** `docs/decisiones.md` registra decisiones y pendientes (*backlog* técnico) con su motivo, para retomarlos en fases siguientes.

## ITIL e ISO/IEC 20000: gestión de cambios y servicio

- **Cada cambio pasa por una rama y un pull request.** El trabajo sale de `develop` y vuelve a `develop` con PR; los commits son pequeños y con mensaje convencional (`feat:`, `fix:`, `docs:`).
- **Promoción controlada.** `main` (subida inicial) → `develop` →PR→ `test` →PR→ `prod`, y solo la hace el responsable. Nunca hay fusiones directas a `main`, `test` ni `prod` (`CLAUDE.md`, sección "Flujo de ramas"). `main` solo tiene la subida inicial.
- **Validación automática.** Dos pipelines en Jenkins, `spotit-test` y `spotit-prod`, disparados por un solo webhook: cada push a su rama corre linters y pruebas y, solo si pasan, despliega su entorno. Un cambio se prueba en `test` antes de llegar a producción.
- **Despliegue repetible y reversible.** `infra/ec2/desplegar.sh` despliega siempre igual, valida el `.env` del entorno, espera a que los healthchecks estén sanos, comprueba `/api/health/` y falla si algo no arranca. Para revertir: un PR con `git revert`, o *Replay* del último build correcto en Jenkins (`docs/despliegue.md`, §11).
- **Disponibilidad.** Los healthchecks de `db`, `backend` y `frontend` y `depends_on: service_healthy` evitan arrancar un servicio antes que sus dependencias. Además, `restart: unless-stopped`.
- **Registro de decisiones.** `docs/decisiones.md` documenta cada cambio importante y su porqué.

## ISO/IEC 27001 y NIST: seguridad de la información

**Proteger los secretos**
- Los secretos (`SECRET_KEY`, contraseña de la base, claves VAPID) viven en un `.env` que nunca se versiona; `.env.example` solo lleva los nombres.
- En la EC2, el `.env` de cada entorno es una credencial *Secret file* de Jenkins (`spotit-env-test`, `spotit-env-prod`): existe en disco, con permisos `600`, solo mientras dura el despliegue. La lectura del repo usa una credencial de GitHub con un token de solo lectura.
- Las imágenes no llevan secretos: se comprobó que la del backend no contiene variables `VAPID_*` ni `.env`.

**Mínimo privilegio**
- Los contenedores corren sin root (`nginx-unprivileged` y el usuario `app` en el backend).
- La base está en una red `internal`, sin salida a internet ni puertos publicados.
- El grupo de seguridad abre solo 22 (tu IP), 8080, 80 y 443.
- El token de GitHub de Jenkins es *fine-grained*, de un solo repo y de solo lectura.
- Jenkins tiene un solo ejecutor y sus pipelines solo construyen las ramas `test` y `prod` del repo propio, que solo cambian por PR. Su usuario está en el grupo `docker`, que equivale a root en la instancia: es un riesgo aceptado y mitigado (`docs/despliegue.md`, §7).
- Los proyectos publican su puerto solo en `127.0.0.1`; `desplegar.sh` se niega a desplegar si el `.env` dice otra cosa.
- El panel de administración exige el rol, y la API responde 401 o 403.
- El administrador ve del autor solo nombre y email, y solo en el detalle.

**Proteger los datos en tránsito y las sesiones**
- HTTPS obligatorio: un solo proxy inverso para todos los proyectos (nginx en Docker, `infra/proxy/`), con un solo dominio y un solo certificado de Let's Encrypt, emitido con `certbot certonly --webroot` y renovado por el servicio `certbot` cada 12 h.
- Cookie de refresh `httpOnly`, `SameSite=Strict` y `Secure`, con rotación y detección de reutilización.
- Límites de intentos en login, registro y envío de reportes, por la IP real del cliente: el proxy del equipo sobrescribe `X-Forwarded-For` y Django solo confía en sus 2 proxies (`NUM_PROXIES`), así que falsear esa cabecera no evade el límite.
- Fotos con URL firmadas, sin rutas del servidor.

**Detectar**
- Cada 401 deja una línea con la ruta, el motivo y el prefijo del `jti`, sin datos personales.
- El worker de push registra envíos, reintentos y suscripciones caducadas.

**Responder y recuperar**
- Volver a una versión anterior con un PR de `git revert` o con *Replay* del último build correcto en Jenkins.
- Respaldo y restauración de `pgdata` y `media` con `pg_dump`, `pg_restore` y `tar`. **Por ahora está documentado, no automatizado** (`docs/despliegue.md`, §10).

**Funciones del NIST CSF**

| Función | Cómo se cumple |
|---|---|
| Identificar | Tabla de puertos y diagrama de arquitectura en `docs/despliegue.md` |
| Proteger | Secretos fuera del repo, mínimo privilegio y HTTPS |
| Detectar | Registro de 401 y del worker de push |
| Responder | Revertir el despliegue |
| Recuperar | Respaldos |

## PCI DSS

**No aplica.** SpotIt no procesa, almacena ni transmite datos de tarjetas: no hay pagos, y "pagos" está fuera del alcance del MVP en `CLAUDE.md`. Si algún día se cobrara, habría que delegar el pago en un proveedor certificado para no manejar datos de tarjeta en este sistema.
