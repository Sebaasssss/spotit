/**
 * Sesión de SpotIt.
 *
 * - access token: en memoria (accessTokenStore), dura minutos.
 * - refresh token: cookie httpOnly que JS no puede leer; la renueva el servidor.
 * - perfil público (sin tokens): en localStorage, para abrir la app sin conexión.
 */

import {
  ApiError,
  accessTokenStore,
  apiFetch,
  NetworkError,
  postJson,
  setRefreshHandler,
} from '../api/client'
import { olvidarCacheApi, prepararCacheParaUsuario } from '../offline/cacheApi'

export type Rol = 'ciudadano' | 'administrador' | 'superadmin'

const ROLES: readonly Rol[] = ['ciudadano', 'administrador', 'superadmin']

/** Acceso al panel: administrador o superadmin (el superadmin puede todo lo del administrador). */
export function esAdministrador(user: Pick<User, 'rol'> | null | undefined): boolean {
  return user?.rol === 'administrador' || user?.rol === 'superadmin'
}

/** Catálogo de categorías y gestión de usuarios. */
export function esSuperadmin(user: Pick<User, 'rol'> | null | undefined): boolean {
  return user?.rol === 'superadmin'
}

export const ROL_LABEL: Record<Rol, string> = {
  ciudadano: 'Ciudadano',
  administrador: 'Administrador',
  superadmin: 'Superadministrador',
}

export type User = {
  id: number
  email: string
  nombre: string
  rol: Rol
  date_joined: string
}

type SessionPayload = { access: string; user: User }

// --- Perfil en caché ---

export const PROFILE_KEY = 'spotit:perfil'

function isUser(value: unknown): value is User {
  if (!value || typeof value !== 'object') return false
  const u = value as Record<string, unknown>
  return (
    typeof u.id === 'number' &&
    typeof u.email === 'string' &&
    typeof u.nombre === 'string' &&
    ROLES.includes(u.rol as Rol)
  )
}

export const profileCache = {
  load(): User | null {
    try {
      const parsed: unknown = JSON.parse(localStorage.getItem(PROFILE_KEY) ?? 'null')
      return isUser(parsed) ? parsed : null
    } catch {
      return null
    }
  },
  save(user: User) {
    try {
      localStorage.setItem(PROFILE_KEY, JSON.stringify(user))
    } catch {
      // almacenamiento lleno o bloqueado: la sesión sigue en memoria
    }
  },
  clear() {
    try {
      localStorage.removeItem(PROFILE_KEY)
    } catch {
      // ignorar
    }
  },
}

// --- Suscriptores (AuthContext) ---

export type EndReason = 'logout' | 'expired'

type Listener = (user: User | null, reason?: EndReason) => void
const listeners = new Set<Listener>()

export function onSessionChange(listener: Listener) {
  listeners.add(listener)
  return () => {
    listeners.delete(listener)
  }
}

function emit(user: User | null, reason?: EndReason) {
  for (const listener of listeners) listener(user, reason)
}

/** Antes de usar la sesión: si la caché de la API es de otra persona, se borra. */
async function applySession({ access, user }: SessionPayload) {
  await prepararCacheParaUsuario(user.id)
  accessTokenStore.set(access)
  profileCache.save(user)
  emit(user)
}

export function clearLocalSession(reason?: EndReason) {
  accessTokenStore.set(null)
  profileCache.clear()
  void olvidarCacheApi()
  emit(null, reason)
}

// --- Operaciones ---

export async function login(email: string, password: string): Promise<User> {
  const session = await apiFetch<SessionPayload>(
    '/api/auth/login/',
    postJson({ email, password }),
    { auth: false },
  )
  await applySession(session)
  return session.user
}

export async function register(data: {
  email: string
  nombre: string
  password: string
}): Promise<User> {
  const session = await apiFetch<SessionPayload>('/api/auth/register/', postJson(data), {
    auth: false,
  })
  await applySession(session)
  return session.user
}

/**
 * Cambia la contraseña propia. El servidor cierra las demás sesiones y entrega un refresh
 * nuevo (cookie) y un access nuevo para esta: se aplican como en un login. Con el candado de
 * la renovación, para que una renovación en curso no pise la cookie nueva.
 */
export async function cambiarContrasena(actual: string, nueva: string): Promise<User> {
  await inflight?.catch(() => undefined)
  const session = await withRefreshLock(() =>
    apiFetch<SessionPayload>('/api/me/contrasena/', postJson({ actual, nueva })),
  )
  await applySession(session)
  return session.user
}

/** Serializa la renovación entre pestañas: el refresh rota, dos a la vez se pisarían. */
function withRefreshLock<T>(task: () => Promise<T>): Promise<T> {
  if (typeof navigator !== 'undefined' && navigator.locks?.request) {
    return navigator.locks.request('spotit-auth-refresh', task)
  }
  return task()
}

let inflight: Promise<SessionPayload | null> | null = null

/**
 * Renueva la sesión con la cookie. Una sola petición a la vez aunque la pidan varios sitios.
 * Devuelve null si la sesión ya no es válida (y la limpia). Lanza NetworkError sin conexión.
 */
export function refreshSession(): Promise<SessionPayload | null> {
  inflight ??= withRefreshLock(async () => {
    try {
      const session = await apiFetch<SessionPayload>(
        '/api/auth/refresh/',
        { method: 'POST' },
        { auth: false },
      )
      await applySession(session)
      return session
    } catch (error) {
      if (error instanceof ApiError && error.status === 401) {
        // Solo es "expiró" si había una sesión guardada; si no, es una visita nueva.
        clearLocalSession(profileCache.load() ? 'expired' : undefined)
        return null
      }
      throw error
    }
  }).finally(() => {
    inflight = null
  })
  return inflight
}

/** Quita los avisos de este dispositivo antes de cerrar (teléfono compartido). */
async function quitarAvisos() {
  try {
    const { desactivar } = await import('../push/push')
    // Con límite: sin red no debe colgar el cierre de sesión.
    await Promise.race([desactivar(), new Promise((r) => setTimeout(r, 4_000))])
  } catch {
    // sin soporte o sin red: el servidor la borrará con el primer 410
  }
}

export async function logout(): Promise<void> {
  await quitarAvisos()
  // Una renovación en curso respondería después del cierre con una cookie nueva y volvería a
  // abrir la sesión: se espera a que termine y el cierre toma el mismo candado.
  await inflight?.catch(() => undefined)
  try {
    await withRefreshLock(() =>
      apiFetch<void>('/api/auth/logout/', { method: 'POST' }, { auth: false }),
    )
  } catch (error) {
    // Sin conexión no se puede invalidar el refresh en el servidor; la sesión local se cierra igual.
    if (!(error instanceof NetworkError) && !(error instanceof ApiError)) throw error
  } finally {
    clearLocalSession('logout')
  }
}

setRefreshHandler(async () => (await refreshSession())?.access ?? null)
