"""Iconos de categoría: UNA sola fuente de verdad, `iconos_categorias.json`.

- El backend la usa para validar el campo `icono` y la entrega en
  GET /api/admin/categorias/iconos/ (el selector del panel se arma con esa respuesta).
- El frontend dibuja cada icono en `CategoriaIcons` (src/components/Icons.tsx); una prueba de
  vitest (src/components/iconos.test.ts) lee este mismo JSON y falla si falta o sobra un dibujo.

Para añadir un icono: una entrada aquí y su dibujo en Icons.tsx, en el mismo PR.
"""

import json
from functools import cache
from pathlib import Path

ARCHIVO = Path(__file__).with_name("iconos_categorias.json")
POR_DEFECTO = "otro"


@cache
def iconos() -> tuple[dict, ...]:
    with ARCHIVO.open(encoding="utf-8") as f:
        return tuple(json.load(f))


def claves() -> frozenset[str]:
    return frozenset(i["clave"] for i in iconos())
