# Datos para la instancia

Formulario del segundo proyecto. Se llena cuando el proyecto ya pasa la verificación de `GUIA.md` §9.2 y se entrega a quien administra la instancia. Con estos datos publica los dominios en el proxy compartido, los añade al certificado y prepara Jenkins.

No incluir aquí contraseñas, tokens ni el contenido del `.env`: esos van solo en las credenciales de Jenkins.

| Dato | Valor | Notas |
|---|---|---|
| Nombre corto del proyecto | | El mismo `<proyecto>` del `Jenkinsfile` y de `infra/desplegar.sh` |
| Nombre visible de la app | | Cómo se llama para los usuarios |
| URL del repositorio en GitHub | | Para revisar el `Jenkinsfile` antes del primer build |
| Subdominio de prod | | `….duckdns.org`, en tu cuenta de DuckDNS, ya apuntando a la IP de la instancia |
| Subdominio de test | | Igual que el de prod |
| Puerto de prod | 8091 | Fijo |
| Puerto de test | 8092 | Fijo |
| Ruta de salud | | P. ej. `/api/salud`; debe responder 200 |
| Tamaño máximo de subida | 12m | Formato de nginx (`12m`, `25m`); el mayor archivo que acepte la app más el formulario |
| ¿Usa WebSockets? | No | `Sí` si la app abre conexiones WebSocket |
| ¿Necesita salida a internet desde el backend? | No | `Sí` si llama a servicios externos (correo, APIs) |
| Usuario de GitHub del responsable | | Para el usuario de Jenkins con permisos en su carpeta |
| Memoria esperada (test + prod) | | Uso real medido con `docker stats --no-stream`; presupuesto ~400 MB |

## Comprobaciones hechas antes de entregar

Marcar cada una:

- [ ] `grep -rn -e CAMBIAR -e PLANTILLA docker-compose.yml .env.example Jenkinsfile infra/` no devuelve nada.
- [ ] `docker compose config --quiet` sin errores.
- [ ] `PROYECTO=<proyecto> bash infra/desplegar.sh test` en local termina en «Desplegado <proyecto>-test», con «correcto: un solo puerto, 127.0.0.1:8092» y `HTTP 200`.
- [ ] Linters y pruebas del backend y del frontend en verde, incluidas las de accesos denegados (`401`/`403`).
- [ ] Las etapas de pruebas del `Jenkinsfile` ya no son el `exit 1` de la plantilla.
- [ ] Ramas `main`, `develop`, `test` y `prod` creadas; todo el trabajo entró a `develop` por pull request.
- [ ] Los dos subdominios responden al `ping` con la IP de la instancia.
