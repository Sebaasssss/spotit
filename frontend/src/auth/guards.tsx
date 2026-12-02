import { Navigate, Outlet, useLocation } from 'react-router'
import { Spinner } from '../components/Icons'
import { useAuth } from './context'
import { esAdministrador, esSuperadmin } from './session'

type FromState = { from?: string } | null

/** Pantalla mientras se comprueba la sesión (solo cuando no hay perfil guardado). */
export function Splash() {
  return (
    <div className="splash" role="status" aria-live="polite">
      <img src="/logo.svg" alt="" width="64" height="64" />
      <p>
        <Spinner size={18} /> Abriendo SpotIt…
      </p>
    </div>
  )
}

/** Rutas que exigen sesión. Sin sesión, manda a /entrar recordando a dónde ibas. */
export function RequireAuth() {
  const { status } = useAuth()
  const location = useLocation()

  if (status === 'checking') return <Splash />
  if (status === 'anonymous') {
    return <Navigate to="/entrar" replace state={{ from: location.pathname + location.search }} />
  }
  return <Outlet />
}

/**
 * Panel de administración (administrador o superadmin): un ciudadano no lo ve ni entrando
 * por la URL (vuelve a Inicio). La barrera real es la API, que responde 403.
 */
export function RequireAdmin() {
  const { status, user } = useAuth()
  if (status === 'checking') return <Splash />
  if (status === 'anonymous') return <Navigate to="/entrar" replace />
  if (!esAdministrador(user)) return <Navigate to="/" replace />
  return <Outlet />
}

/** Categorías y usuarios: solo superadmin. Un administrador vuelve al panel. */
export function RequireSuperadmin() {
  const { status, user } = useAuth()
  if (status === 'checking') return <Splash />
  if (status === 'anonymous') return <Navigate to="/entrar" replace />
  if (!esSuperadmin(user)) return <Navigate to={esAdministrador(user) ? '/admin-panel' : '/'} replace />
  return <Outlet />
}

/** /entrar y /registro: con sesión iniciada no tienen sentido; vuelve a donde ibas. */
export function PublicOnly() {
  const { status } = useAuth()
  const location = useLocation()

  if (status === 'checking') return <Splash />
  if (status === 'authenticated') {
    const from = (location.state as FromState)?.from
    return <Navigate to={from && from.startsWith('/') ? from : '/'} replace />
  }
  return <Outlet />
}
