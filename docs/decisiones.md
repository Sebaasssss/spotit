# Decisiones técnicas

Registro breve de decisiones de arquitectura: qué se decidió, por qué y qué alternativas se descartaron.

## 2026-11-23 — Docker y Docker Compose para todo el proyecto

**Decisión:** todos los servicios (`db`, `backend`, `frontend`/nginx) corren en contenedores orquestados con Docker Compose, tanto en desarrollo como en el despliegue futuro (EC2).

**Por qué:**
- **Paridad entre entornos:** el mismo `docker-compose.yml` base se usa en local y en AWS; solo `docker-compose.override.yml` añade lo propio del desarrollo. Así se reducen los "en mi máquina sí funciona".
- **Sin instalaciones nativas:** PostgreSQL 16, Python y nginx vienen en las imágenes; no hay que instalar Postgres en Windows ni alinear versiones a mano.
- **Mismo origen y un solo HTTPS:** nginx sirve el build de la PWA y hace proxy de `/api` al backend. El service worker, la cámara y el GPS exigen contexto seguro, y con un único origen basta un solo certificado (o un solo túnel), sin CORS.
- **Despliegue simple:** una instancia EC2 con Docker Compose es suficiente para el MVP y no ata el proyecto a un PaaS concreto.
- **Configuración por entorno:** todo lo configurable entra por variables de entorno (`.env`, no versionado); `.env.example` documenta todas las claves.

**Alternativas descartadas:**
- *Postgres nativo + Django/Vite en el host:* más rápido de arrancar, pero diverge de producción y complica la instalación en cada máquina.
- *Solo Postgres en Docker:* resuelve la base de datos, pero deja nginx y el build fuera, que es justo lo que más importa probar en una PWA (caché del service worker, cabeceras).

## 2026-11-23 — Pruebas en celular real con túnel cloudflared

**Decisión:** para probar en un celular se abre un *Quick Tunnel* de cloudflared contra el puerto de nginx del compose (`cloudflared tunnel --url http://localhost:8080`).

**Por qué:** el teléfono necesita HTTPS válido para registrar el service worker e instalar la PWA. Un certificado autofirmado en la LAN no sirve en iOS sin instalar un perfil de CA. El túnel da HTTPS válido en iOS y Android sin cuenta y prueba el build real servido por nginx.

**Precaución:** la URL del túnel es pública mientras está abierto; se abre solo para probar y se cierra al terminar.

## 2026-11-23 — Desarrollo del frontend fuera de Docker

**Decisión:** el contenedor `frontend` siempre sirve el **build de producción** con nginx. Para iterar con recarga en caliente se usa `npm run dev` en el host; Vite hace proxy de `/api` al backend, expuesto solo en `127.0.0.1` por el override.

**Por qué:** el service worker solo existe en el build, así que nginx debe servir lo mismo que en producción. Correr Vite con HMR dentro de Docker en Windows es lento (vigilancia de archivos sobre volúmenes) y no aporta nada para la PWA.

## 2026-11-24 — Reportes: visibilidad, fotos y ubicación

**Visibilidad:** cualquier persona con sesión ve todos los reportes (lista y detalle), pero la API nunca expone nombre ni email de quien reportó; solo un indicador `es_mio`. El autor edita su reporte únicamente mientras está en `recibido`; el administrador solo cambia el estado (`recibido → en_proceso → resuelto`, y `resuelto → en_proceso` para reabrir).

**Fotos obligatorias y saneadas en el servidor:** el tipo se decide abriendo la imagen (JPEG, PNG o WebP), con límite de 10 MB y de 40 Mpx (bombas de descompresión). Se aplica la orientación EXIF, se recodifica a JPEG sin metadatos (se pierde el GPS de la cámara) y se guarda con nombre aleatorio. HEIC se rechaza con un mensaje claro; el cliente también lo detecta antes de subir.

**Entrega de fotos sin rutas internas:** la API devuelve URLs firmadas de 6 h hacia `/api/reportes/<id>/foto/` (las etiquetas `<img>` no pueden enviar el token). En Docker, Django responde con `X-Accel-Redirect` y nginx sirve el archivo desde una ubicación `internal`, con el volumen `media` montado en **solo lectura**. Para migrar a S3 basta con que `foto_url` devuelva una URL prefirmada.

**Ubicación:** el mapa usa Leaflet + teselas de OpenStreetMap con atribución. El centro sin GPS se configura con `VITE_MAPA_CENTRO` (por defecto la Ciudad de México). Si la persona mueve el punto a mano, `origen_ubicacion = manual` y se descarta la precisión del GPS. La política de uso de las teselas de OSM es suficiente para el MVP; con tráfico real habrá que usar un proveedor de teselas propio o de pago.

## 2026-11-24 — Tipografía de los títulos

**Decisión:** por ahora los títulos (voz display) siguen usando la tipografía del sistema, igual que el cuerpo y los controles.

**Por qué:** carga al instante, no añade peso ni dependencias externas y funciona sin conexión desde el primer arranque. Cambiarla afecta todas las pantallas (Fases 1 a 3), así que no se hace pantalla por pantalla.

## 2026-11-24 — El 401 del arranque en frío

**Qué se vio:** en la Fase 2 un 401 que no se pudo explicar al verificar con Playwright; en la Fase 3, una corrida de la prueba de estados falló porque la respuesta interceptada de "Mis reportes" no traía `results`.

**Causa (reproducida 3 de 3 veces):** no era intermitente ni un access caducado. Con el perfil guardado en `localStorage`, la app entra de inmediato como `authenticated`, pero el access token vive solo en memoria y al abrir es `null`. React ejecuta los efectos de los hijos antes que los del padre, así que la pantalla pedía sus datos antes de que `AuthProvider` lanzara el refresh: la primera petición salía **sin** `Authorization`, recibía 401, el cliente renovaba y repetía. Pasaba en cada apertura de una pantalla que carga datos; solo se notaba en la red y en el log, y la prueba de la Fase 3 interceptó justo ese primer 401. En el log del backend, la mayoría de los 401 de una hora de pruebas eran esto (`/api/categorias/`, `/api/reportes/mios/`), y tapaban los 401 reales.

**Fase 2:** probable que fuera el mismo mecanismo (la portada también pide datos al montarse), **sin evidencia**: no se guardó traza ni log de ese momento.

**Arreglo:**
- Si una petición autenticada va a salir sin token, el cliente (`apiFetch` y la subida de fotos) espera primero la renovación que ya está en curso, en lugar de mandar una petición que seguro recibe 401. Varias pantallas comparten la misma renovación.
- **Sin conexión:** la espera falla como `NetworkError`, igual que antes fallaba la petición: la sesión guardada sigue abierta, el aviso de la portada dice que sigue guardada y cada pantalla muestra su estado sin conexión con "Reintentar". No se da la sesión por caducada.
- **Red lenta:** la espera tiene un límite de 8 s. Pasado ese tiempo la petición se rinde con `SlowNetworkError` (subclase de `NetworkError`, las pantallas la tratan como sin conexión); la renovación sigue en segundo plano y deja el token listo para "Reintentar".
- Si renovó antes de enviar y aun así recibe 401, no vuelve a renovar: ese 401 es real.

**Registro de 401 (`accounts/auditoria.py`):** un middleware escribe una línea por cada 401 en el logger `spotit.auth`, solo con la ruta (sin query string, donde van los tokens de las fotos), el motivo y los 8 primeros caracteres del `jti`; nunca el token, el email, el nombre ni el id del usuario:

```
auth.401 ruta=/api/auth/refresh/ motivo=gracia_ya_usada jti=3f9a1c07
```

Motivos en recursos: `sin_token`, `cabecera_invalida`, `access_caducado`, `access_invalido`. En el refresh: `sin_cookie`, `refresh_ilegible`, `refresh_caducado`, `refresh_revocado` (logout o gracia vencida), `gracia_ya_usada`, `gracia_sucesor_invalidado`, `usuario_inactivo`. Para distinguir "gracia ya usada", la marca del periodo de gracia ya no se borra al usarse: se sustituye por una marca de "usada" con el mismo vencimiento.

**Cómo se verifica:** pruebas de Vitest del arranque en frío (sin token, sin red, red lenta, sesión inválida) y una prueba de Playwright (`e2e/sesion.spec.ts`) que abre cada pantalla en una pestaña nueva con la sesión guardada y exige **cero** respuestas 401. Esa prueba falló contra el build anterior y pasa con el nuevo. Además, la prueba de fotos de e2e usaba el fixture `request`, con su propio almacén de cookies: rotaba la sesión compartida sin guardarla y la prueba siguiente dependía del único uso del periodo de gracia. Ahora usa `page.request`.

## 2026-11-24 — Votos

**Un voto por persona y reporte, y se puede quitar.** Lo garantiza una restricción única en la base de datos; votar dos veces o quitar un voto que no existe no da error (operaciones idempotentes), así un doble toque o un reintento no rompen nada.

**No se puede votar el propio reporte.** Quien reporta ya expresó su prioridad al crearlo; si pudiera votarlo, cada reporte empezaría con +1 sin que nadie más lo respalde y el conteo dejaría de medir el apoyo de otras personas. En el propio reporte se ve el conteo y "Tu reporte", sin botón; la API responde 403.

**En `resuelto` los votos se congelan:** se ve el conteo, pero no se puede votar ni quitar el voto, porque votar sirve para priorizar trabajo pendiente. Si el administrador lo reabre (`resuelto → en_proceso`), los votos vuelven a estar disponibles y se conservan los que ya tenía.

**Solo votan los ciudadanos.** El administrador decide la prioridad desde su panel; si votara, su voto se confundiría con el apoyo de los vecinos. Ve el conteo sin botón.

**El conteo se calcula, no se guarda.** Las listas y el detalle traen `votos`, `votado` y `puede_votar` con una anotación (`Count` + `Exists`) en la misma consulta. Un contador guardado en el reporte se desincroniza con votos simultáneos; con el índice de la restricción única el cálculo es barato. La API nunca dice quién votó. Hay orden `?orden=votos` (desempate por fecha) además de `recientes`.

**Concurrencia:** el voto se crea dentro de un punto de guardado; si dos peticiones del mismo usuario llegan a la vez, la restricción única rechaza la segunda y se responde como "ya votado" (200). Hay pruebas con hilos reales contra PostgreSQL.

**En la interfaz:** el botón "Votar" tiene `aria-pressed` y nombre fijo; el conteo ("5 votos, incluido el tuyo") se anuncia con `aria-live`. Cambia al instante y, si el servidor no lo guarda, vuelve a su estado anterior con un mensaje que dice qué pasó. Un segundo toque mientras se guarda se ignora.

## 2026-11-25 — Mapa general

**Endpoint propio (`/api/reportes/mapa/`):** devuelve solo `id`, `lat`, `lng`, `categoria`, `estado` y `votos`, en una sola consulta y sin fotos, descripción ni datos del autor. Filtra en el servidor por categoría y estado (acepta varios valores separados por coma). Tiene un tope de 2000 puntos (los más recientes) con un indicador `truncado`; con más volumen habrá que filtrar por la zona visible (`bbox`).

**Agrupación en el cliente con `supercluster`:** es ligero y deja dibujar las chapas como botones propios, en lugar de los marcadores por defecto de Leaflet. Tocar una mancha acerca el mapa hasta separarla. Si los reportes comparten el lugar exacto (el mismo bache reportado varias veces), ningún zoom los separa: la mancha abre una lista de los reportes de ese lugar.

**Diseño:** cada reporte es una chapa redonda con el icono de su estado (forma, icono y color; nunca solo color) y su número de votos; el ámbar solo marca la chapa elegida, como anillo. En móvil el mapa ocupa todo el alto restante y el reporte se abre en una hoja inferior con el voto al alcance del pulgar; en escritorio, la hoja es una columna junto al mapa y, sin selección, muestra la leyenda. Filtros y vista (mapa o lista) viven en la URL, así que volver desde el detalle conserva el contexto. La vista de lista, ordenada por más votados, es la alternativa accesible al mapa.

**Ningún punto medio tapado:** en móvil la hoja del reporte comparte el alto con el mapa (el mapa se encoge encima) en vez de flotar sobre él, y no se dibujan chapas cortadas por el borde ni escondidas bajo un control (zoom, "Leyenda", avisos): serían blancos de pocos píxeles que parecen rotos, y reaparecen al mover el mapa un poco. La chapa elegida es la excepción: nunca se omite y el mapa se centra en ella; si comparte lugar con otros, se marca la mancha que la contiene. Lo detectó axe (`target-size`) y lo cubre la suite e2e.

## 2026-11-25 — Modo sin conexión y cola de reportes

**Idempotencia en el servidor:** el teléfono genera un UUID al guardar cada reporte y lo envía en la cabecera `Idempotency-Key` en todos los intentos. Se guarda en `Reporte.clave_idempotencia`, única **por autor** (la de otra persona no choca ni revela nada). Si la clave ya existe, el servidor responde **200** con el reporte ya creado (cabecera `Idempotent-Replayed: true`) sin volver a procesar la foto. Si dos envíos con la misma clave llegan a la vez, la restricción única decide: el perdedor borra las fotos que ya había escrito y devuelve el reporte ganador. Va en cabecera y no en el formulario para poder leerla antes de procesar el cuerpo y antes del límite de envíos.

**Límite de 20 por hora:** reintentar un reporte que ya se creó no gasta cupo ni recibe 429. Si la cola se topa con el límite, el reporte **sigue pendiente, no falla**: se respeta `Retry-After` y se muestra a qué hora se enviará. El tope de la cola es de 20 pendientes por persona, el mismo que el límite.

**Qué errores reintentan y cuáles no:**

| Respuesta | Qué pasa con el pendiente |
|---|---|
| Sin red, tiempo agotado, 408, 429, 5xx | Sigue pendiente; se reintenta solo (5 s, 30 s, 2 min y luego cada 10 min) o a la hora de `Retry-After` |
| 401 por red al renovar | Espera sin contar el intento; al volver la señal se renueva la sesión y se envía |
| 401 con sesión inválida | Se queda guardado hasta que esa persona vuelva a entrar |
| 400 (foto inválida, categoría retirada…), 413, 403 | Queda en "No se envió" con el motivo del servidor; la persona decide: Reintentar o Descartar. Nunca se borra solo |

Desde el formulario, un rechazo por los datos no deja nada en la cola: el reporte se quita y los errores se marcan en sus campos para corregirlos ahí.

**Cola en IndexedDB (`idb`):** cada pendiente guarda su clave, la persona, los datos, la foto ya reducida (1600 px, como bytes más su tipo, más robusto que un `Blob` en Safari) y su estado (`pendiente`, `enviando`, `error`). El formulario siempre pasa por la cola: guarda y luego intenta enviar ese mismo reporte con su progreso; si la señal falla, se queda guardado. Un envío solo a la vez, también entre pestañas (Web Locks); un `enviando` que quedó de una app cerrada a mitad vuelve a `pendiente` al abrir.

**Almacenamiento:** antes de guardar se comprueba el espacio (`navigator.storage.estimate()`) y un `QuotaExceededError` muestra un mensaje claro. Al guardar el primer pendiente (en contexto, no al abrir) se pide almacenamiento persistente; Chrome lo concede sin preguntar a la PWA instalada, Firefox pregunta, y en Safari la PWA de la pantalla de inicio no sufre el borrado de 7 días. Si se niega, la cola funciona igual. La caché de teselas se vacía primero si falta espacio (`purgeOnQuotaError`).

**Cuándo se envía:** al abrir la app, al volver la conexión (`online`), al volver a primer plano, con un temporizador mientras la app está abierta y con "Enviar ahora". Sin red no se intenta nada.

**Background Sync queda fuera (mejora futura):** el service worker no renueva la sesión ni envía reportes por su cuenta. Para enviar desde el service worker con la app cerrada tendría que renovar la sesión, y el refresh rota en cada uso: una renovación del service worker y otra de la página a la vez se pisarían y podrían cerrar la sesión, justo el caso que la gracia de 60 s solo cubre una vez. Además solo existe en Android con Chrome; en iOS no. Los otros disparadores cubren el caso real (la persona abre la app). Se podría retomar con un candado compartido entre página y service worker alrededor del refresh.

**Al cerrar sesión con pendientes:** un diálogo ofrece "Guardarlos y salir" (por defecto: se envían cuando esa persona vuelva a entrar) o "Borrarlos y salir" (teléfono compartido). En /entrar se avisa si hay reportes guardados. Otra cuenta en el mismo teléfono no los ve ni los envía.

**Caché de lectura (service worker):** se pasó a `injectManifest` (`src/sw.ts`) solo para poder usar plugins de Workbox en la caché; el service worker no hace nada más.
- **API, stale-while-revalidate:** categorías, listas, mapa y detalle (solo GET, solo 200; nunca `/api/auth/` ni `/api/health/`). 150 respuestas, 7 días. La copia lleva la fecha en que se guardó y la pantalla la muestra sin conexión ("Sin conexión: datos guardados el 25 nov, 10:40"). Si la revalidación trae algo distinto, el service worker avisa y la pantalla abierta vuelve a pedirlo.
- **Arranque sin conexión:** si no hay red ni para renovar la sesión, la app lee la copia guardada directamente desde Cache Storage, sin enviar ninguna petición sin token.
- **Privacidad:** las respuestas dependen de quién pregunta (`es_mio`, `votado`), así que la caché se borra al cerrar sesión, al caducar la sesión y antes de usar la sesión de una persona distinta. Tras votar o enviar un reporte se borran las entradas afectadas.
- **Teselas de OpenStreetMap:** solo las que la persona ya vio (nada por adelantado, como pide su política de uso), 500 teselas y 7 días como máximo; con conexión se respeta el `Cache-Control` del servidor de teselas y sin conexión se usa la guardada. Se piden con CORS (`crossOrigin` en Leaflet) para no guardar respuestas opacas, que Chrome cuenta como varios MB cada una. La atribución se mantiene. Las fotos de los reportes no se guardan (sus URL firmadas cambian cada 6 h).

**Accesibilidad:** una sola región viva anuncia los cambios ("Sin conexión…", "Conexión recuperada.", "Se envió 1 reporte pendiente.", "Reporte descartado."); la franja de estado no es región viva para no repetirlos. Descartar pide confirmación en la propia fila y lleva el foco a "Cancelar"; el diálogo de salida es un `<dialog>` modal nativo con el foco en la opción segura. Estados con icono y texto, nunca solo color.

**Dos fallos de sesión encontrados con las pruebas de esta fase:**
- **Gracia borrada por la caché de Django:** la caché en base de datos tenía el tope por defecto (300 entradas) y, al pasarlo, Django borra un tercio en orden de clave; las de gracia del refresh (`auth:rotated:…`) caían primero y la sesión se cerraba como `refresh_revocado`. Se subió el tope a 100 000 (todas las entradas caducan solas) y hay una prueba que lo demuestra.
- **Cerrar sesión con una renovación en curso:** la respuesta de la renovación llegaba después del cierre con una cookie nueva y reabría la sesión. Ahora el cierre espera la renovación en curso y toma el mismo candado.

## 2026-11-25 — Gracia del refresh con reintentos

**El problema:** la gracia aceptaba el token anterior una sola vez. Si se perdían dos respuestas seguidas (recargar justo cuando vuelve la señal, la app cerrada a mitad de una renovación), la sesión se cerraba aunque nadie más hubiera usado el token. Las pruebas de la Fase 5 lo reprodujeron (`gracia_ya_usada`, `gracia_sucesor_invalidado`).

**La regla ahora** (`accounts/rotation.py`):
- **Ventana fija:** 60 s desde la **primera** rotación del token; los reintentos no la alargan.
- **Reintentos:** dentro de la ventana, el token anterior se acepta otra vez **solo mientras su sucesor nunca se haya presentado**. Cada reintento emite un sucesor nuevo e invalida el anterior, así que nunca hay más de uno válido.
- **Tope de 3 reintentos** (`AUTH_REFRESH_GRACE_RETRIES`): cubre tres respuestas perdidas seguidas además de la rotación original, y limita cuántas veces un token robado puede canjearse en esa ventana. Pasado el tope: `gracia_ya_usada`, sin emitir nada y sin tocar el sucesor vigente.
- **Detección de reutilización** (`reutilizacion_detectada`): si el sucesor ya se usó y alguien presenta el anterior, se invalida **toda la cadena** (los sucesores que salieron de él). También si se presenta un sucesor que un reintento ya había descartado: si el teléfono lo tenía, su respuesta no se perdió y el reintento lo hizo alguien más.
- **Logout:** cierra la gracia del token que se cierra y del que sustituyó; si se cierra con una cookie vieja, también se invalida su sucesor.
- **Concurrencia:** las decisiones se toman con la fila de la persona bloqueada (`select_for_update`). Dos renovaciones simultáneas del mismo token cuentan como rotación más reintento y nunca dejan dos válidos.

**El compromiso de seguridad:** durante esos 60 s, quien tenga una copia del token anterior (robada de la cookie o del tráfico) puede canjearlo mientras el teléfono legítimo no haya usado aún su sucesor; antes podía hacerlo una vez, ahora hasta tres. Lo acotan:
- la ventana fija y corta, y el tope de reintentos;
- un solo sucesor válido a la vez, así que el canje del atacante deja inválido el del teléfono;
- la detección de reutilización: en cuanto el teléfono legítimo presente su token (ya descartado) o el sucesor ya usado, se invalida toda la cadena y el atacante pierde la sesión (el legítimo también tiene que volver a entrar);
- la cookie es httpOnly, `SameSite=Strict`, limitada a `/api/auth/` y solo viaja por HTTPS fuera de desarrollo.

Se aceptó a cambio de no cerrar la sesión de alguien que reporta con mala señal, que es el caso de uso principal. Cada rechazo deja su motivo en el registro (`gracia_ya_usada`, `gracia_sucesor_invalidado`, `reutilizacion_detectada`, `refresh_revocado`).

## 2026-11-25 — Panel de administración

**Dónde:** dentro de la PWA, en `/admin-panel` (resumen, lista y detalle), con su API en `/api/admin/`. Solo administradores: sin sesión la API responde 401 y a un ciudadano 403; en la app, un ciudadano que entra por la URL vuelve a Inicio. La barrera real es la API. El admin de Django queda para gestionar categorías y cuentas, y muestra los reportes **solo para consulta**: cambiar un estado ahí se saltaría el historial.

**Cambio de estado con historial:** mismas transiciones de siempre. Cada cambio guarda un `EventoReporte` (tipo, estado anterior y nuevo, nota pública opcional de hasta 500 caracteres, administrador y fecha). El cliente envía el estado que estaba viendo (`desde`); si otra persona lo cambió mientras tanto, la API responde **409** y no pisa el cambio (la fila se bloquea con `select_for_update`). El endpoint anterior `POST /api/reportes/<id>/estado/` se eliminó: no dejaba historial.

**Ocultar (moderación suave y reversible):** exige un motivo (5 a 500 caracteres, validado por la API) y admite una nota pública. Un reporte oculto:
- no sale en la lista general, en el mapa ni en el detalle para otros ciudadanos (404), y no se puede votar;
- su autor lo sigue viendo en Mis reportes, marcado "Oculto: no aparece en el mapa ni en las listas", sin foto y **sin el motivo** (si el administrador quiere explicarle algo, usa la nota pública);
- su foto solo la sirve un enlace firmado con **alcance de administrador**, que solo se entrega en respuestas del panel; un enlace emitido antes de ocultarlo deja de servir al momento;
- no pierde ningún archivo; "Volver a mostrar" lo deja como estaba y el historial conserva el motivo.

Con esto se resuelven los pendientes "Ocultar o eliminar reportes desde el admin" y, en su versión manual, "Moderación de fotos" (la difuminación automática sigue pendiente).

**Línea de tiempo del ciudadano:** en el detalle de un reporte se ven todos los cambios de estado con su fecha y su nota pública, nunca quién los hizo ni el motivo interno. Ocultar y volver a mostrar solo aparecen para el autor.

**Datos del autor que ve el administrador (privacidad):** solo **nombre y email, y solo en el detalle** de un reporte, para poder contactarlo cuando falta información. La lista, el resumen y el historial no llevan datos del autor; nunca se exponen su id, rol ni fechas de cuenta. Del administrador, el historial muestra solo su nombre y únicamente a otros administradores. Ninguna respuesta del panel lleva rutas de archivo del servidor: las fotos son URL firmadas hacia `/api/reportes/<id>/foto/` (hay una prueba que lo comprueba).

**Sin conexión:** `/api/admin/` queda fuera de la caché del service worker (lleva emails); está en la lista de rutas que nunca se guardan y hay una prueba de ello. El panel necesita conexión.

**Limitación conocida (caché de lectura):** lo que el service worker ya guardó en un teléfono puede seguir mostrando sin conexión, **durante un máximo de 7 días**, un reporte que después se ocultó: su descripción en la lista general y en el detalle que se hubiera abierto, y su punto en el mapa. Se corrige solo en cuanto el teléfono vuelve a tener conexión y revalida, o al caducar la copia. Las fotos no se cachean, así que la foto de un reporte oculto nunca se ve desde esa copia.

## 2026-11-26 — Notificaciones push

**Qué se avisa:** al ciudadano, cuando un administrador cambia el estado de su reporte, le deja una nota pública (acción nueva del panel «Dejar una nota», evento `nota`) o lo oculta o vuelve a mostrar. Solo los ciudadanos tienen avisos. No se avisa a quien hizo el cambio si es el autor del reporte (hoy no ocurre: los administradores no crean reportes, pero está cubierto).

**Claves VAPID:** `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY` y `VAPID_SUBJECT` solo en el `.env` del servidor; `.env.example` lleva los nombres y la forma de generarlas (`python manage.py generar_vapid`, que imprime y no guarda nada). La imagen no las contiene: el contexto de build del backend no incluye el `.env` y llegan por `env_file` al arrancar. La pública llega al frontend en tiempo de ejecución (`GET /api/push/clave/`), no como `VITE_*`, así que cambiarlas no exige reconstruir. Sin las tres, el push queda apagado: la app no ofrece avisos y no se encola nada. Cambiarlas invalida todas las suscripciones.

**Suscripción por dispositivo:** la preferencia es por dispositivo (el interruptor suscribe o desuscribe este navegador; no hay preferencia global). Se guarda solo el `endpoint` y sus claves, sin user-agent ni datos del dispositivo. Si un endpoint ya registrado lo envía otra cuenta (teléfono compartido), pasa a la nueva y queda en el registro `push.suscripcion_reasignada` con el id de la suscripción, sin datos personales.

**Envío sin bloquear el panel (bandeja de salida):**
- Cada evento del historial crea sus `AvisoPush` (uno por dispositivo del autor) **en la misma transacción**: si el cambio no se guarda, no sale ningún aviso. El panel responde sin esperar al servicio de push.
- El servicio `push-worker` del compose (misma imagen, `manage.py enviar_push --loop`, no migra: espera al backend) toma los pendientes con `SKIP LOCKED`, así que varios workers nunca envían el mismo aviso dos veces.
- **Errores:** sin red, 429 o 5xx se reintenta (30 s, 2 min, 10 min, 30 min; respeta `Retry-After`) hasta 5 intentos; **404 y 410 borran la suscripción** (caducó o se quitó en el navegador); otro 4xx descarta ese aviso. Cada aviso caduca a las 24 h de crearse y los reintentos envían como TTL **lo que queda** de esas 24 h, nunca 24 h nuevas.
- **Purga:** los avisos enviados o descartados con más de 7 días se borran (una vez por hora en el worker y en cada pasada manual).

**Texto (pantalla de bloqueo):** sobrio y sin datos del reporte. «Tu reporte cambió a «En proceso».»; si hay nota, «… Tiene una nota nueva.»; una nota sola, «Tienes una nota nueva en tu reporte.». **La nota nunca va en el aviso**, ni la categoría ni la descripción. Un reporte oculto (y ocultar o mostrar) genera solo «Hay novedades en tu reporte.». La etiqueta por reporte junta sus avisos y `renotify` hace que el segundo vuelva a sonar en lugar de reemplazar al primero en silencio. Al tocarlo abre `/reportes/<id>` (solo rutas propias).

**Permiso en contexto:** nunca al abrir la app. Se ofrece una sola vez tras enviar un reporte («¿Te avisamos cuando cambie de estado?», «Ahora no» no vuelve a preguntar) y siempre está el ajuste «Avisos en este teléfono» en la portada. Si el permiso está bloqueado no se vuelve a pedir: se explica cómo cambiarlo en el navegador.

**iOS:** Web Push solo existe con la app instalada en la pantalla de inicio (iOS 16.4+). En Safari sin instalar, el ajuste lo explica y enlaza a la guía `/instalar` (también cubre el requisito de pantalla guiada de instalación del CLAUDE.md); con iOS anterior a 16.4 lo dice. No se asume `beforeinstallprompt`.

**Service worker:** ahora también muestra los avisos (`push`) y abre el reporte al tocarlos (`notificationclick`). Sigue sin renovar la sesión ni enviar nada por su cuenta. Si el navegador renueva la suscripción, la app la vuelve a registrar al abrirse.

**Cerrar sesión y teléfono compartido:** al salir se quita la suscripción del servidor y del navegador (con límite de 4 s; sin red se quita al menos del navegador y el servidor la borra con el primer 410). Si la sesión caduca y entra otra cuenta, la suscripción de la anterior se quita al abrir la app.

**Pruebas:** el backend simula el servicio de push. En e2e, el Chromium sin cabeza de Playwright no llega a un servicio de push real y deja el permiso de notificaciones siempre en `denied`, así que se simulan el permiso y `PushManager` en la página (servidor e interfaz reales). Lo que muestra el service worker se prueba como lógica pura (`src/push/avisoSW.ts`) y en un celular real con el túnel.

## 2026-11-30 — Infraestructura y CI/CD (EC2, Docker, Jenkins)

**Documentado, no desplegado.** El repositorio incluye todo lo necesario para desplegar en una EC2 con Ubuntu siguiendo el método de la materia; la guía está en [`docs/despliegue.md`](despliegue.md) y la relación con ITIL, ISO 20000, ISO 27001, NIST, Scrum y PCI DSS en [`docs/gestion-del-proceso.md`](gestion-del-proceso.md).

**Puertos:** Jenkins (apt, no contenedor) ocupa el 8080 de la instancia. nginx sigue escuchando en el 8080 dentro de su contenedor, pero en producción se publica en `HTTP_BIND=127.0.0.1` y `HTTP_PORT=8081`, y la app sale por 80/443 con **Caddy** (servicio con perfil `https`, certificado de Let's Encrypt automático para `DOMINIO`). Se eligió Caddy frente a certbot porque no requiere tocar nginx ni programar renovaciones. En desarrollo nada cambia.

**Redes explícitas con alias:** `spotit-publica` (frontend `web`, backend `api`, push-worker, caddy) y `spotit-datos` con `internal: true` (db `basedatos`, backend, push-worker). El push-worker va en las dos porque necesita salida a internet para los servicios de push, que una red interna no da. Docker no publica puertos desde una red interna, así que en desarrollo la base se une además a `spotit-dev` para conservar `127.0.0.1:5433`. nginx apunta a `api:8000` y `DATABASE_URL` a `basedatos`, los mismos alias que usa `infra/docker-manual.sh`. Las redes no llevan `name:` fijo: Compose antepone el proyecto y el CI (`-p spotit-ci-N`) queda aislado de producción.

**Jenkins Multibranch:** CI (ruff + `manage.py test` en contenedores, oxlint + typecheck + vitest en `node:22-slim`, build de imágenes con el commit como etiqueta) en todas las ramas; despliegue con `infra/ec2/desplegar.sh` solo en `prod`. El compose de CI no usa el override ni publica puertos (Jenkins está en el 8080) y se borra con `down -v` en `post { always }`. Playwright queda como prueba local. Se dispara con el webhook `/github-webhook/` (plugin GitHub Integration, como en clase).

**Permisos en la EC2:** `/opt/spotit` y su `.env` (600) son de `jenkins`, que es quien ejecuta `desplegar.sh` y el compose; el repo se clona con una *deploy key* de solo lectura generada en el servidor. La alternativa documentada es guardar el `.env` como credencial *Secret file* de Jenkins.

**AWS Academy:** la IP pública cambia al reiniciar el laboratorio. Con IP elástica basta configurar DuckDNS una vez; si no se permite, hay que actualizar DuckDNS, la *Jenkins URL* y el webhook tras cada reinicio (pasos en `docs/despliegue.md`). Instancia recomendada `t3.small`; con `t2.micro` el script añade swap y hay que evitar builds en paralelo.

## 2026-12-01 — Flujo de ramas según la rúbrica

**Decisión:** el flujo es `main` (subida inicial; ya no se toca) → `develop` →PR→ `test` →PR→ `prod`, como pide la rúbrica del proyecto integrador. El que se usaba hasta ahora (`develop → test → main → prod`) era un error.

**`main` no se reescribe.** Contiene la base inicial (Fases 1 a 5), que se fusionó con el flujo anterior antes de adoptar este. Reescribirla exigiría un `push --force` sobre una rama compartida y borraría historial real. Desde la Fase 6 `main` no recibe merges.

**Entornos:** `test` se despliega en el entorno de pruebas y `prod` en producción; `develop` solo corre integración continua.

## 2026-12-01 — Proxy con certbot, entornos de test y prod, y credenciales de Jenkins

Sustituye, para la EC2, lo decidido el 2026-11-30 sobre Caddy, `/opt/spotit` y la *deploy key*. Motivo: la rúbrica pide certbot, un proxy inverso con una sola configuración HTTPS para **todos** los proyectos del equipo (SpotIt y un segundo proyecto en la misma instancia), pipelines de test y prod, y el `.env` y las credenciales de GitHub como credenciales de Jenkins.

**nginx + certbot en el host, no en un contenedor.** Caddy vivía dentro del compose de SpotIt y no podía servir al otro proyecto. nginx se instala con apt (`configurar-ec2.sh`), con un bloque `server` por dominio que genera `infra/proxy/agregar-sitio.sh` y un certificado por dominio con `certbot --nginx`; la renovación es la de `certbot.timer`. Un certificado por dominio, y no uno para todos, porque cada integrante administra sus subdominios en su propia cuenta de DuckDNS: si uno deja de apuntar a la instancia, solo falla su renovación. Los proyectos publican su puerto solo en `127.0.0.1` (8081 y 8082 SpotIt prod y test, 8091 y 8092 el segundo proyecto).

**IP real del cliente detrás de dos proxies.** DRF, sin `NUM_PROXIES`, identificaba al cliente por el `X-Forwarded-For` **completo**, y nginx añade a lo que manda el navegador: cambiando esa cabecera en cada intento se evadía el límite de intentos de login y registro. Ahora el proxy del host sobrescribe `X-Forwarded-For` con la IP de la conexión, nginx del contenedor añade la del host y Django usa `NUM_PROXIES=2` (1 en desarrollo, donde no hay proxy en el host). Pruebas en `ThrottleDetrasDeProxiesTests`. Las URL firmadas de las fotos son relativas y no dependen del `Host`, y los avisos push salen del worker hacia internet sin pasar por el proxy, así que ninguno de los dos cambia.

**Un proyecto de Compose por entorno.** `test` y `prod` se despliegan desde el workspace de Jenkins con `docker compose -p spotit-test` y `-p spotit-prod`: redes, volúmenes y contenedores separados por el prefijo del proyecto. El `.env` llega de una credencial *Secret file* (`spotit-env-test`, `spotit-env-prod`), se escribe con permisos 600 solo durante el despliegue y se borra después; los contenedores conservan sus variables. `desplegar.sh` se niega a desplegar si el `.env` publica fuera de `127.0.0.1` o tiene `DEBUG` activo. La lectura del repo usa la credencial `github-spotit` (token *fine-grained* de solo lectura), así que ya no hacen falta la *deploy key* ni el clon en `/opt/spotit`. `main` no se construye.

**Memoria en 2 GB (t3.small).** Topes por contenedor con `mem_limit` (variables por entorno, holgadas por defecto en local), Postgres con `shared_buffers` y `max_connections` bajos, Jenkins con `-Xmx512m` y un solo ejecutor, 4 GB de swap con `swappiness=10`, logs y caché de build de Docker acotados, y en `test`/`prod` las imágenes se construyen una sola vez. El presupuesto estimado (~1.9 GB en reposo con el segundo proyecto) queda al límite: se medirá en el despliegue. Disco recomendado: 30 GB.

**Riesgo aceptado:** el usuario `jenkins` está en el grupo `docker`, que equivale a root en la instancia. Se mitiga sin PR de forks, con un administrador con contraseña fuerte, sin lectura anónima y con credenciales de solo lectura o acotadas a un entorno.

**Revertir:** sin el clon en el servidor, `desplegar.sh <commit>` deja de existir. Lo normal es un PR con `git revert`; lo urgente, *Replay* del último build correcto en Jenkins (pendiente de comprobar en el primer despliegue que construye el mismo commit).

## 2026-12-01 — Un solo certificado para todos los dominios

Corrige la decisión anterior de un certificado por dominio. La cláusula [5] de la rúbrica pide «una sola configuración HTTPS para todas las apps»: ahora todos los dominios de la instancia (los dos proyectos, sus entornos y Jenkins si se publica) van en **un solo certificado** de Let's Encrypt (`--cert-name equipo`). `agregar-sitio.sh` lo vuelve a emitir con la lista completa cada vez que se añade un dominio, y `quitar-sitio.sh` lo emite sin el que se quita.

**Riesgo aceptado:** Let's Encrypt valida todos los dominios en cada emisión y renovación, así que uno que deje de apuntar a la instancia impide renovar el de todos. Se mitiga comprobando el DNS de cada dominio antes de pedirlo y con `quitar-sitio.sh` para sacar el que falle. El grupo de seguridad queda en 22, 80, 443 y 8080, sin la fila opcional del 3306.

## 2026-12-02 — SuperAdmin, catálogo de categorías, gestión de usuarios y cambio de contraseña

Responde a la rúbrica: «al menos un usuario SuperAdmin con CRUDs de catálogos principales» y el contexto de seguridad (cláusula [1]).

**Tercer rol, `superadmin`.** Puede todo lo del administrador (el panel de reportes acepta los dos roles; `ROLES_ADMIN`) y además el catálogo de categorías y la gestión de usuarios (`IsSuperadmin`). `createsuperuser` crea un superadmin. La migración `accounts.0003` convierte en superadmins a los administradores que tenían `is_superuser` (los de `createsuperuser` de antes). **Si tras migrar no hay ningún superadmin, el primero se crea con `createsuperuser`** (README y `docs/despliegue.md` §9). El acceso al admin de Django (`is_staff`, `is_superuser`) ya no se fija a mano: se deriva del rol al guardar, así que solo los superadmins entran ahí, y en él el rol y el estado de una cuenta son de solo lectura (no se crean ni se borran cuentas por esa vía). Todo cambio de cuentas pasa por el panel, que aplica las reglas y deja la bitácora.

**Catálogo de categorías** (`/api/admin/categorias/`): crear, editar nombre, icono y orden, desactivar y borrar. **Borrar solo si no tiene reportes** (si no, 409 con «desactívala»); desactivarla la quita del formulario y los reportes la conservan. El **slug no cambia nunca**: lo usan los reportes guardados sin conexión y los enlaces de los filtros. Se genera del nombre sin acentos ni símbolos y sin chocar («Baño» → `bano`, «Bano» → `bano-2`); dos altas simultáneas con el mismo slug se resuelven reintentando con el siguiente sufijo. El nombre es único sin importar mayúsculas.

**Iconos: una sola fuente de verdad.** La lista de claves válidas vive en `backend/reports/iconos_categorias.json`. El backend valida con ella y la entrega en `/api/admin/categorias/iconos/`, de donde el panel arma el selector; los dibujos están en `frontend/src/components/iconosCategoria.tsx` y una prueba de vitest lee el mismo JSON y falla si falta o sobra uno. Por eso la etapa de frontend del `Jenkinsfile` monta el repo completo y no solo `frontend/`. Para añadir un icono: entrada en el JSON y dibujo, en el mismo PR.

**Reportes sin conexión con una categoría desactivada.** La cola manda `creado_en` (cuándo se guardó en el teléfono). El servidor acepta una categoría inactiva si el reporte se guardó **antes** de `Categoria.desactivada_en`; una fecha de más de 30 días atrás o del futuro no cuenta. Un reporte nuevo con una categoría inactiva se rechaza con «La categoría «X» ya no está disponible. Elige otra.», y si la categoría se borró, «Esa categoría ya no existe.». En ambos casos el pendiente queda en «No se envió» con ese motivo y el aviso «Revísalo en Mis reportes»: nunca se pierde sin avisar. Editar un reporte conserva su categoría aunque se haya desactivado.

**Gestión de usuarios** (`/api/admin/usuarios/`): lista con búsqueda y filtros, crear **administradores** (nombre, email y contraseña inicial con los validadores del registro; el rol no se elige al crear), cambiar el rol y activar o desactivar. **No hay borrado físico.** Reglas: nadie cambia su propio rol ni se desactiva a sí mismo, y solo un superadmin activo puede hacer cambios; juntas garantizan que el sistema nunca se queda sin superadmin activo. La comprobación del «último superadmin» (409) queda como defensa adicional. Las decisiones se toman con las filas de los superadmins activos bloqueadas: dos superadmins que se degradan el uno al otro a la vez no se quedan los dos fuera (prueba con hilos contra PostgreSQL). **Al desactivar** una cuenta se cierran todas sus sesiones y se borran sus suscripciones a avisos; sus reportes se conservan.

**Bitácora de solo lectura** (`EventoUsuario`): cuenta creada, cambio de rol, activada, desactivada y cambio de contraseña, con quién lo hizo y cuándo; nunca contraseñas. No se edita ni se borra: el modelo lo impide (`save` sobre un registro existente y `delete` lanzan error), la API no tiene métodos de escritura y en el admin de Django no hay permiso de alta, cambio ni borrado. Se ve en el detalle de cada cuenta.

**Privacidad:** el superadmin ve nombre y email de todas las cuentas, porque los necesita para gestionarlas. El administrador sigue igual: del autor de un reporte, solo nombre y email en el detalle, y no ve la lista de usuarios.

**Cambio de contraseña propia** (`POST /api/me/contrasena/`, pantalla «Cambiar contraseña» desde la portada, para cualquier rol): pide la actual y la nueva, con los validadores del registro y distinta de la actual; tiene el mismo límite de intentos que el login y comprueba el origen. **Cierra las demás sesiones** y esta sigue abierta con un refresh y un access nuevos; la pantalla lo avisa antes y después.

**Cómo se cierran las sesiones (`accounts/sesiones.py`).** Cada token lleva el claim `sv` con `User.sesiones_version`; cambiar la contraseña o desactivar la cuenta sube la versión y los tokens con otra versión se rechazan al usarse: los access de 10 minutos que ya circulan (autenticación propia, `JWTAuthenticationConCorte`), los refresh y los reintentos del periodo de gracia. Además, todos sus refresh pendientes van a la blacklist. Primero se probó comparando el `iat` (en segundos) con la hora del cambio, pero un token emitido en el mismo segundo sobrevivía; la versión no depende del reloj. Los tokens anteriores a esta fase no tienen el claim y cuentan como versión 0.

**Interfaz (cláusula [2], pocos pasos):** todo se hace desde la lista. «Nueva categoría» y «Nuevo administrador» abren un diálogo en la misma pantalla; el rol se cambia con un selector en la fila; activar, desactivar y borrar son botones de la fila. Lo destructivo o de rol (desactivar una categoría o una cuenta, borrar una categoría, cambiar un rol) pide confirmación en un diálogo que dice exactamente qué pasará, con el foco en «Cancelar» para que un Enter accidental no confirme. Reactivar no pide confirmación. El resultado se anuncia en una línea con `role="status"`. En la fila del propio superadmin el rol está deshabilitado y no hay «Desactivar».

**Pruebas:** backend (accesos 401 y 403 para anónimo, ciudadano y administrador en cada endpoint nuevo; CRUD y slug; reglas de usuarios con concurrencia; bitácora de solo lectura en el modelo, la API y el admin de Django; cambio de contraseña con cierre de sesiones; cola con categoría desactivada; migración de datos), vitest (envío de `creado_en`, pendiente con categoría no disponible, lista de iconos) y Playwright con axe en 390×844 y 1440×900 (`e2e/superadmin.spec.ts`).

## 2026-12-02 — Guía para integrar el segundo proyecto

La rúbrica pide que todos los proyectos del equipo estén en la misma EC2, con su IaC, sus pipelines de test y prod y HTTPS por dominio a través de un solo proxy. El segundo proyecto vive en otro repositorio y se construye siguiendo [`infra/segundo-proyecto/GUIA.md`](../infra/segundo-proyecto/GUIA.md), escrita como especificación: valores fijos (nombre corto, puertos 8091 y 8092, nombres de proyecto de Compose, IDs de credenciales), reglas con «debe» y «nunca», los requisitos de la rúbrica como criterios de aceptación comprobables, un plan por fases y las comprobaciones antes de dar algo por terminado. Usa SpotIt como referencia de patrones de infraestructura, no como base de la app (la rúbrica prohíbe reciclar proyectos).

**Plantillas** (`infra/segundo-proyecto/plantillas/`): `docker-compose.yml` (frontend con el único puerto, backend y base en red `internal`, healthchecks y topes de memoria), `.env.example`, `Jenkinsfile` (las etapas de pruebas fallan con `exit 1` hasta que se escriben las reales, para que ningún pipeline pase sin probar nada) y `desplegar.sh`. Este último **revisa el compose resuelto** (`docker compose config --format json`) y no despliega si hay más de un puerto publicado, un puerto fuera de `127.0.0.1` o distinto del asignado, `container_name`, `network_mode: host`, `privileged` o redes `external`; además valida el `.env` (permisos 600, `HTTP_BIND`, `HTTP_PORT` del entorno, `DOMINIO`, sin `DEBUG`) y comprueba la ruta de salud con el `Host` del dominio. Se probó en local con un proyecto de muestra levantado como `proyecto2-test` junto a SpotIt: desplegó sano en `127.0.0.1:8092`, sin chocar en nombres, redes ni puertos, y se negó a desplegar con un `container_name`, un puerto de más y un puerto equivocado.

**Jenkins compartido:** una carpeta por proyecto con las **credenciales dentro de la carpeta** (no en *System*), para que el pipeline de un proyecto no lea los `.env` del otro, y autorización por proyecto: el responsable del segundo proyecto tiene un usuario con permisos solo en su carpeta. Quien administra la instancia revisa su `Jenkinsfile` antes del primer build, porque corre con acceso a Docker (el riesgo del grupo `docker` ya documentado).

**`infra/ec2/revisar-instancia.sh`:** solo lee y deja evidencia para la rúbrica: proyectos de Compose, puertos publicados por contenedores (alerta si alguno no está en `127.0.0.1`), puertos que escucha el host (solo 22, 80, 443 y 8080), memoria, disco, el certificado compartido con su caducidad, `certbot.timer` y el HTTPS de cada dominio. Sale con 1 si encuentra un problema.

## 2026-12-03 — Unidad 3 y aclaraciones del profe: un dominio, proxy en Docker y dos pipelines por repo

Sustituye, donde se contradicen, las decisiones del 2026-12-01 sobre el proxy, los dominios y Jenkins. En clase se aclaró: **un solo dominio** (es una sola EC2), proxy con dos enrutamientos por proyecto (test y prod, ambos accesibles), **un repo independiente por integrante** en la misma EC2, **dos pipelines por repo** (uno a `test` y otro a `prod`) y **un solo webhook por repo**. El Notion de la unidad 3 añade la IP elástica, el `/tmp` de Jenkins y certbot en contenedor.

**Un solo dominio, con un subnombre por proyecto y entorno.** `DOMINIO` (p. ej. `equipo.duckdns.org`) es el único dominio de DuckDNS del equipo; DuckDNS también resuelve sus subnombres, así que cada entorno tiene el suyo dentro de ese dominio: `spotit.DOMINIO`, `spotit-test.DOMINIO`, `<proyecto>.DOMINIO` y `<proyecto>-test.DOMINIO`, y la raíz muestra una portada con los enlaces. Se descartaron las rutas (`DOMINIO/spotit-test`): test y prod serían el mismo origen y compartirían cookies de sesión, almacenamiento sin conexión y service worker, y habría que reescribir la app para vivir bajo una subruta.

**Proxy en Docker (`infra/proxy/`), como en el Notion.** nginx y certbot pasan del host a un compose propio (`-p proxy`): nginx con la red del host (escucha 80 y 443 y alcanza los proyectos en `127.0.0.1`), certbot con `certonly --webroot` para la emisión y un bucle de `certbot renew` cada 12 h; nginx recarga cada 6 h para tomar el certificado renovado. Las rutas viven en `rutas.txt` y `proxy.sh` genera la configuración (un bloque por nombre, portada, rechazo del TLS para nombres ajenos) y emite **un solo certificado con todos los nombres**. Se probó en local con un certificado autofirmado: rutas y portada por HTTP y HTTPS, redirección 301, `502` para un proyecto sin levantar, TLS rechazado para un nombre ajeno, cabecera `X-Forwarded-For` sobrescrita y el servicio de renovación corriendo. `configurar-ec2.sh` ya no instala nginx ni certbot en el host; `agregar-sitio.sh` y `quitar-sitio.sh` se retiraron.

**Dos pipelines por repo y un webhook.** En lugar del job Multibranch, dos jobs de tipo *Pipeline* (`spotit-test` con `*/test` y `spotit-prod` con `*/prod`), «Pipeline script from SCM» con Git y el trigger «GitHub hook trigger for GITScm polling». Los dos usan el mismo `Jenkinsfile`, que toma el entorno de la rama que trajo el job y falla con cualquier otra; cada uno corre todas las pruebas y, si pasan, despliega su entorno. Un solo webhook por repo (`http://IP:8080/github-webhook/`, solo push, sin verificación SSL porque Jenkins va por HTTP) dispara el job cuya rama recibió el push. `develop` ya no tiene pipeline: se prueba en local antes de cada PR, y el pipeline de `test` repite todas las pruebas antes de desplegar.

**EC2:** la IP elástica pasa a ser obligatoria (antes de DuckDNS) y `configurar-ec2.sh` monta `/tmp` como `tmpfs` de 2 GB con `/etc/systemd/system/tmp.mount` («configuración importante» del Notion: sin eso los ejecutores de Jenkins quedan offline).

**`main` solo con la subida inicial.** La cláusula [7] pide que `main` tenga la subida inicial y ya no se toque, y `main` había recibido las Fases 1 a 5 con el flujo anterior. Se regresó con un push forzado al primer commit del repo (`44f3f3d chore: init con CLAUDE.md`) y la rama por defecto de GitHub pasó a `develop`. No se perdió nada: todo el historial sigue en `develop`, `test` y `prod`, y los PR de esas fases siguen registrados en GitHub.

**Segundo proyecto:** la guía y sus plantillas pasan al mismo esquema (sus dos subnombres del dominio del equipo, sin DuckDNS propio; dos pipelines y un webhook en su repo).

## Pendientes

- **Difuminar caras y placas automáticamente:** la moderación ya es posible a mano (ocultar desde el panel); falta detectar o difuminar caras y placas antes de mostrar las fotos.
- **Tipografía display propia (fase final de pulido de diseño):** sustituir la tipografía del sistema en los títulos por una fuente propia, **alojada localmente** (sin CDN de terceros) y **precacheada por el service worker** para que la PWA la tenga sin conexión. Aplicarla solo al rol display mediante una variable (`--font-display`); cuerpo y controles siguen con la pila del sistema.
- **Background Sync:** ver "Modo sin conexión y cola de reportes".
- **Un `refresh_revocado` intermitente en e2e (2026-11-26):** en una corrida completa (1 de 99 pruebas, escritorio, «un rechazo del servidor…» de la cola sin conexión) la sesión se cerró al recargar justo después de volver la conexión, y el registro lo mostró como `refresh_revocado`. No se reprodujo en 6 repeticiones de esa prueba. Si vuelve a aparecer, revisar la secuencia de renovaciones de ese `jti` en el registro.
- **Aviso push mostrado por el navegador en e2e:** no se puede automatizar con el Chromium sin cabeza de Playwright (sin servicio de push y con el permiso bloqueado); se cubre con la prueba manual en celular.
- **Renovaciones cruzadas en el mismo navegador:** si dos renovaciones salen a la vez con la misma cookie (dos pestañas sin Web Locks, p. ej. Safari anterior a 15.4, o una recarga justo mientras la app renueva), el servidor deja un solo sucesor válido y rechaza la otra con un 401 que borra la cookie. Si ese 401 llega después que la respuesta buena, borra también la cookie válida y la sesión se cierra. Ocurriría solo cuando ambas peticiones llevan la misma cookie y la rechazada responde última. En la app, Web Locks y la renovación única por pestaña lo hacen raro. Si apareciera, el registro lo mostrará como `gracia_sucesor_invalidado` seguido de `sin_cookie`, y se valorará no borrar la cookie en ese rechazo concreto.
- **El `refresh_revocado` intermitente volvió a aparecer (2026-12-02):** en la corrida completa del e2e de la Fase 10 (107 de 110, 1 omitida), la misma prueba de la cola sin conexión («un rechazo del servidor…», móvil) cerró la sesión con `refresh_revocado`; en la misma corrida, «Oferta tras enviar un reporte» (móvil) no vio la vista previa de la foto en 10 s. Las dos pasaron 3 de 3 al repetirlas. Los 8 cortes por `sesiones_cerradas` de esa corrida coinciden, uno a uno, con un cambio de contraseña de las pruebas: el corte de sesiones nuevo no expulsa a nadie de más.
- **Portada lenta en la primera prueba con sesión (2026-12-01):** en la corrida completa del e2e detrás del proxy HTTPS local (99 de 100, 1 omitida), la primera prueba con sesión en móvil se quedó más de 10 s en «Abriendo SpotIt…» justo después de construir las imágenes; el refresh llegó 20 s tarde y respondió 200. No se reprodujo en 3 repeticiones del archivo (36 de 36). Si vuelve a pasar, revisar el arranque en frío del primer acceso tras un despliegue.
- **Editar un reporte pendiente:** hoy solo se puede reintentar o descartar. Con la Fase 10 pesa un poco más: un pendiente cuya categoría se borró, o se desactivó antes de guardarlo, solo puede descartarse y volver a crearse.
- **Contraseña inicial de un administrador:** el superadmin la escribe y se la pasa en persona; no hay correo de invitación ni cambio obligatorio en el primer acceso.
- **HEIC en un iPhone real:** el rechazo de HEIC está probado con un archivo de muestra, no con la cámara y la galería de un iPhone. Falta probarlo en un dispositivo con el túnel.
