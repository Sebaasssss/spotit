# Gestión del proceso de desarrollo en SpotIt

Cómo el proyecto aplica los marcos vistos en las exposiciones de la materia. Todo lo que se menciona existe en el repositorio; lo que solo está documentado (aún no automatizado) se indica así.

## Scrum y Agile Alliance: incrementos pequeños

- **Fases como incrementos.** El producto se construyó en fases cortas, cada una con un objetivo entregable: base, autenticación, reportes, mapa y votos, modo sin conexión, panel de administración, avisos push e infraestructura.
- **Planeación antes de construir.** Al inicio de cada fase se propone un plan y no se escribe código hasta que el responsable lo aprueba (regla de `CLAUDE.md`). Es el equivalente a la planeación del *sprint*.
- **Definición de terminado.** Una fase termina con linters y pruebas en verde (backend, vitest y Playwright), una revisión de diseño y un resumen de lo hecho y lo pendiente. Es la revisión del *sprint*.
- **Pendientes visibles.** `docs/decisiones.md` registra decisiones y pendientes (*backlog* técnico) con su motivo, para retomarlos en fases siguientes.

## ITIL e ISO/IEC 20000: gestión de cambios y servicio

- **Cada cambio pasa por una rama y un pull request.** El trabajo sale de `develop` y vuelve a `develop` con PR; los commits son pequeños y con mensaje convencional (`feat:`, `fix:`, `docs:`).
- **Promoción controlada.** `main` (subida inicial) → `develop` →PR→ `test` →PR→ `prod`, y solo la hace el responsable. Nunca hay fusiones directas a `main`, `test` ni `prod` (`CLAUDE.md`, sección "Flujo de ramas"). `main` conserva la base inicial (Fases 1 a 5), fusionada antes de adoptar el flujo; desde la Fase 6 no se toca.
- **Validación automática.** El `Jenkinsfile` corre linters y pruebas en cada rama, y solo despliega desde `prod`.
- **Despliegue repetible y reversible.** `infra/ec2/desplegar.sh` despliega siempre igual, espera a que los healthchecks estén sanos, falla si algo no arranca y permite volver a un commit anterior (`docs/despliegue.md`, §10).
- **Disponibilidad.** Los healthchecks de `db`, `backend` y `frontend` y `depends_on: service_healthy` evitan arrancar un servicio antes que sus dependencias. Además, `restart: unless-stopped`.
- **Registro de decisiones.** `docs/decisiones.md` documenta cada cambio importante y su porqué.

## ISO/IEC 27001 y NIST: seguridad de la información

**Proteger los secretos**
- Los secretos (`SECRET_KEY`, contraseña de la base, claves VAPID) viven en un `.env` que nunca se versiona; `.env.example` solo lleva los nombres.
- En el servidor, el `.env` tiene permisos `600`; la alternativa es una credencial de Jenkins.
- Las imágenes no llevan secretos: se comprobó que la del backend no contiene variables `VAPID_*` ni `.env`.

**Mínimo privilegio**
- Los contenedores corren sin root (`nginx-unprivileged` y el usuario `app` en el backend).
- La base está en una red `internal`, sin salida a internet ni puertos publicados.
- El grupo de seguridad abre solo 22 (tu IP), 8080, 80 y 443.
- La *deploy key* es de solo lectura.
- El panel de administración exige el rol, y la API responde 401 o 403.
- El administrador ve del autor solo nombre y email, y solo en el detalle.

**Proteger los datos en tránsito y las sesiones**
- HTTPS obligatorio con Caddy y Let's Encrypt.
- Cookie de refresh `httpOnly`, `SameSite=Strict` y `Secure`, con rotación y detección de reutilización.
- Límites de intentos en login, registro y envío de reportes.
- Fotos con URL firmadas, sin rutas del servidor.

**Detectar**
- Cada 401 deja una línea con la ruta, el motivo y el prefijo del `jti`, sin datos personales.
- El worker de push registra envíos, reintentos y suscripciones caducadas.

**Responder y recuperar**
- Volver a un commit anterior con `desplegar.sh <commit>`.
- Respaldo y restauración de `pgdata` y `media` con `pg_dump`, `pg_restore` y `tar`. **Por ahora está documentado, no automatizado** (`docs/despliegue.md`, §9).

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
