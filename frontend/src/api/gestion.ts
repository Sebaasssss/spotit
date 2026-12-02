/**
 * API del superadmin: catálogo de categorías (/api/admin/categorias/) y gestión de usuarios
 * (/api/admin/usuarios/). Como todo /api/admin/, nunca se guarda en la caché del service worker.
 */

import type { Rol } from '../auth/session'
import { apiFetch, postJson } from './client'
import type { Pagina } from './reportes'

// --- Categorías ---

export type CategoriaAdmin = {
  id: number
  nombre: string
  slug: string
  icono: string
  orden: number
  activa: boolean
  num_reportes: number
}

export type IconoDisponible = { clave: string; nombre: string }

export type DatosCategoria = Pick<CategoriaAdmin, 'nombre' | 'icono' | 'orden'> & { activa?: boolean }

export function fetchCategoriasAdmin(signal?: AbortSignal) {
  return apiFetch<CategoriaAdmin[]>('/api/admin/categorias/', { signal })
}

export function fetchIconos(signal?: AbortSignal) {
  return apiFetch<IconoDisponible[]>('/api/admin/categorias/iconos/', { signal })
}

export function crearCategoria(datos: DatosCategoria) {
  return apiFetch<CategoriaAdmin>('/api/admin/categorias/', postJson(datos))
}

export function editarCategoria(id: number, datos: Partial<DatosCategoria>) {
  return apiFetch<CategoriaAdmin>(`/api/admin/categorias/${id}/`, {
    ...postJson(datos),
    method: 'PATCH',
  })
}

export function borrarCategoria(id: number) {
  return apiFetch<void>(`/api/admin/categorias/${id}/`, { method: 'DELETE' })
}

// --- Usuarios ---

export type UsuarioAdmin = {
  id: number
  nombre: string
  email: string
  rol: Rol
  activo: boolean
  date_joined: string
  last_login: string | null
  es_tu_cuenta: boolean
}

export type EventoUsuario = {
  id: number
  accion: 'creado' | 'rol' | 'activado' | 'desactivado' | 'contrasena'
  accion_texto: string
  antes: string
  despues: string
  actor: string | null
  creado: string
}

export type UsuarioAdminDetalle = UsuarioAdmin & { eventos: EventoUsuario[] }

export type FiltrosUsuarios = { q: string; rol: Rol | ''; activo: 'todos' | 'si' | 'no' }

export function consultaUsuarios(f: FiltrosUsuarios, page = 1): string {
  const p = new URLSearchParams()
  if (f.q.trim()) p.set('q', f.q.trim())
  if (f.rol) p.set('rol', f.rol)
  if (f.activo !== 'todos') p.set('activo', f.activo)
  if (page > 1) p.set('page', String(page))
  return p.toString()
}

export function fetchUsuarios(f: FiltrosUsuarios, page = 1, signal?: AbortSignal) {
  const q = consultaUsuarios(f, page)
  return apiFetch<Pagina<UsuarioAdmin>>(`/api/admin/usuarios/${q ? `?${q}` : ''}`, { signal })
}

export function fetchUsuario(id: number | string, signal?: AbortSignal) {
  return apiFetch<UsuarioAdminDetalle>(`/api/admin/usuarios/${encodeURIComponent(String(id))}/`, {
    signal,
  })
}

export function crearAdministrador(datos: { nombre: string; email: string; password: string }) {
  return apiFetch<UsuarioAdmin>('/api/admin/usuarios/', postJson(datos))
}

export function cambiarRol(id: number, rol: Rol) {
  return apiFetch<UsuarioAdmin>(`/api/admin/usuarios/${id}/rol/`, postJson({ rol }))
}

export function cambiarActivo(id: number, activo: boolean) {
  return apiFetch<UsuarioAdmin>(`/api/admin/usuarios/${id}/activo/`, postJson({ activo }))
}
