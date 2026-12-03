/// <reference types="node" />
import fs from 'node:fs'
import path from 'node:path'
import { describe, expect, it } from 'vitest'
import { CategoriaIcons } from './iconosCategoria'

/**
 * Una sola fuente de verdad para los iconos de categoría: backend/reports/iconos_categorias.json.
 * El backend valida con esa lista y el panel arma su selector con ella (por la API); aquí se
 * comprueba que el frontend tiene un dibujo para cada clave, y ninguno de más.
 */
const JSON_ICONOS = path.resolve(import.meta.dirname, '../../../backend/reports/iconos_categorias.json')

describe('iconos de categoría', () => {
  it('hay exactamente un dibujo por cada clave de la lista compartida', () => {
    const lista = JSON.parse(fs.readFileSync(JSON_ICONOS, 'utf-8')) as { clave: string; nombre: string }[]
    const claves = lista.map((i) => i.clave).sort()
    expect(new Set(claves).size).toBe(claves.length)
    expect(Object.keys(CategoriaIcons).sort()).toEqual(claves)
    expect(claves).toContain('otro')
  })
})
