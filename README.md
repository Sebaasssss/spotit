# SpotIt

PWA para reportar incidencias en un campus o colonia (baches, luminarias, fugas…). Ver [CLAUDE.md](CLAUDE.md) para el alcance y [docs/decisiones.md](docs/decisiones.md) para las decisiones técnicas.

- **Despliegue en AWS (EC2 + Docker + Jenkins):** [docs/despliegue.md](docs/despliegue.md)
- **Gestión del proceso (Scrum, ITIL/ISO 20000, ISO 27001/NIST, PCI DSS):** [docs/gestion-del-proceso.md](docs/gestion-del-proceso.md)
- **Segundo proyecto del equipo en la misma instancia (guía, plantillas y formulario):** [infra/segundo-proyecto/GUIA.md](infra/segundo-proyecto/GUIA.md)

## Requisitos

- Docker Desktop (o Docker Engine + Compose v2)
- Node 22 (solo para desarrollo del frontend con recarga en caliente y para `npm test`)

## Arranque

```sh
cp .env.example .env    # y rellena SECRET_KEY y POSTGRES_PASSWORD (también dentro de DATABASE_URL)
docker compose up --build
```

La app queda en <http://localhost:8080> (o el puerto de `HTTP_PORT`). nginx sirve el build de la PWA y hace proxy de `/api` al backend; es el único servicio expuesto.

**El primer superadministrador** se crea desde el servidor; los demás administradores, después, desde el panel:

```sh
docker compose exec backend python manage.py createsuperuser
```

Roles: **ciudadano** (se registra en la app: reporta, vota y sigue sus reportes), **administrador** (panel de reportes: estados, notas y moderación) y **superadministrador** (todo lo del administrador, más el catálogo de categorías y la gestión de usuarios). Cualquiera cambia su contraseña desde la portada («Cambiar contraseña»).

| Servicio   | Qué es                                   | Puerto en desarrollo |
|------------|------------------------------------------|----------------------|
| `frontend` | nginx con el build de Vite + proxy `/api` | `HTTP_PORT` (8080)   |
| `backend`  | Django REST (gunicorn; `runserver` en dev) | `127.0.0.1:8000`     |
| `db`       | PostgreSQL 16 con volumen `pgdata`        | `127.0.0.1:5433`     |
| `push-worker` | Envía los avisos push encolados         | —                    |

Redes: `spotit-publica` (frontend `web` ↔ backend `api`, push-worker) y `spotit-datos`, interna (backend y push-worker ↔ db `basedatos`). En desarrollo la base se une además a `spotit-dev` para publicar el 5433. En la EC2 hay un proyecto de Compose por entorno (`spotit-test` y `spotit-prod`), cada uno publicado solo en `127.0.0.1`, y el proxy del equipo (nginx y certbot en Docker, `infra/proxy/`) pone el HTTPS delante con un solo dominio: `https://spotit.DOMINIO` y `https://spotit-test.DOMINIO`. Jenkins tiene dos pipelines (`spotit-test` y `spotit-prod`) y el repo un solo webhook; ver [docs/despliegue.md](docs/despliegue.md).

Sin Compose, con los comandos vistos en clase: `infra/docker-manual.sh subir | estado | bajar | limpiar` (en Git Bash, con `MSYS_NO_PATHCONV=1`).

Los puertos de `backend` y `db` solo existen en `docker-compose.override.yml`, que Compose aplica automáticamente en local. Para levantar únicamente la configuración base: `docker compose -f docker-compose.yml up -d --build`.

## Comandos

```sh
docker compose down                                   # detener (añade -v para borrar la base de datos)
docker compose exec backend python manage.py test     # pruebas del backend
docker compose logs -f backend                        # logs
cd frontend && npm install && npm test                # pruebas del frontend
cd frontend && npm run lint                           # linter del frontend (oxlint)
```

### Pruebas de extremo a extremo y accesibilidad (Playwright + axe)

Con el compose levantado (nginx en `:8080`):

```sh
cd frontend && npx playwright install chromium         # solo la primera vez
cd frontend && npm run test:e2e                        # flujos y WCAG 2.2 AA en 390×844 y 1440×900
CAPTURAS=1 npm run test:e2e                            # además guarda capturas en docs/capturas/
```

La suite crea un ciudadano de prueba por tamaño de pantalla, simula la geolocalización (campus de la UTEZ) y el permiso negado, y pasa axe por cada pantalla.

Detrás del mismo proxy HTTPS que en la EC2 (compose base, cookies `Secure` y certificado autofirmado):

```sh
bash infra/proxy/prueba-local/probar.sh subir          # https://localhost:8443
cd frontend && E2E_BASE_URL=https://localhost:8443 E2E_IGNORAR_HTTPS=1 npx playwright test
bash infra/proxy/prueba-local/probar.sh bajar
```

Playwright se ejecuta **solo en local**: el pipeline de Jenkins (`Jenkinsfile`) corre linters, pruebas del backend, vitest y el build de imágenes, pero no las pruebas e2e.

### Mapa

El centro del mapa sin GPS se define con `VITE_MAPA_CENTRO=latitud,longitud,zoom` en `.env` (ver `.env.example`). Se incrusta al construir el frontend: tras cambiarlo, `docker compose up --build`.

### Frontend con recarga en caliente

Con el compose levantado (expone el backend en `127.0.0.1:8000`):

```sh
cd frontend && npm run dev    # http://localhost:5173, /api va al backend por el proxy de Vite
```

El service worker solo existe en el build, así que la PWA se prueba siempre contra nginx (puerto 8080).

## Probar en un celular real

El celular necesita HTTPS para registrar el service worker e instalar la PWA. Con el compose levantado:

```sh
cloudflared tunnel --url http://localhost:8080
```

Abre en el celular la URL `https://….trycloudflare.com` que imprime el comando:

- **iOS (Safari):** Compartir → Añadir a pantalla de inicio.
- **Android (Chrome):** menú → Instalar app.

Comprueba que se vea "Servidor en línea", que abra en pantalla completa con su icono y que, en modo avión, el shell siga cargando. La URL es pública mientras el túnel está abierto: ciérralo (Ctrl+C) al terminar.

Para depurar en Android: conecta por USB, abre `chrome://inspect` en la PC y usa *Port forwarding* `8080 → localhost:8080`.
