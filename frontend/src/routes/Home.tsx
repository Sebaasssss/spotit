import { useState } from 'react'
import { useAuth } from '../auth/context'
import { esAdministrador, esSuperadmin, ROL_LABEL } from '../auth/session'
import { BackendStatus } from '../components/BackendStatus'
import { Link } from 'react-router'
import {
  ChevronRightIcon,
  KeyIcon,
  ListIcon,
  LogOutIcon,
  MapIcon,
  PlusIcon,
  Spinner,
} from '../components/Icons'
import { MapBand } from '../components/MapBand'
import { useOnline } from '../lib/useOnline'
import { DialogoSalir } from '../components/offline/DialogoSalir'
import { EstadoConexion } from '../components/offline/EstadoConexion'
import { sincronizador } from '../offline/sincronizador'
import { useCola } from '../offline/useCola'
import { AjusteAvisos } from '../components/avisos/AjusteAvisos'


export function Home() {
  const { user, offline, logout } = useAuth()
  const [leaving, setLeaving] = useState(false)
  const [preguntar, setPreguntar] = useState(false)
  const [saliendo, setSaliendo] = useState<'guardar' | 'borrar' | null>(null)
  const { pendientes } = useCola()
  const online = useOnline()
  const showOffline = offline || !online

  if (!user) return null
  const firstName = user.nombre.split(' ')[0] || user.nombre

  const onLogout = async () => {
    // Con reportes sin enviar, primero se pregunta qué hacer con ellos.
    if (pendientes.length) {
      setPreguntar(true)
      return
    }
    setLeaving(true)
    // Al cerrar la sesión, <RequireAuth> lleva a /entrar, que muestra el motivo.
    await logout()
  }

  const salir = async (modo: 'guardar' | 'borrar') => {
    setSaliendo(modo)
    setLeaving(true)
    if (modo === 'borrar') await sincronizador.borrarTodos(user.id)
    await logout()
  }

  return (
    <div className="home">
      <header className="home__field">
        <MapBand className="map-band--compact" />
        <div className="home__bar">
          <div className="auth__brand">
            <img src="/logo.svg" alt="" width="32" height="32" />
            <span>SpotIt</span>
          </div>
          <button
            type="button"
            className="btn btn--on-field"
            onClick={() => void onLogout()}
            disabled={leaving}
          >
            {leaving ? <Spinner size={18} /> : <LogOutIcon size={18} />}
            <span>{leaving ? 'Saliendo…' : 'Salir'}</span>
          </button>
        </div>
        <div className="home__greeting">
          <h1>Hola, {firstName}</h1>
          <p className="home__role">{ROL_LABEL[user.rol]}</p>
        </div>
      </header>

      <EstadoConexion />

      <main className="home__main">

        <nav className="home__actions" aria-label="Acciones principales">
          {user.rol === 'ciudadano' && (
            <Link to="/reportes/nuevo" className="action action--primary">
              <span className="action__icon">
                <PlusIcon size={26} />
              </span>
              <span className="action__text">
                <span className="action__title">Nuevo reporte</span>
                <span className="action__desc">Foto, tipo de problema y lugar.</span>
              </span>
              <ChevronRightIcon size={22} className="action__chevron" />
            </Link>
          )}
          {esAdministrador(user) && (
            <Link to="/admin-panel" className="action action--primary">
              <span className="action__icon">
                <ListIcon size={26} />
              </span>
              <span className="action__text">
                <span className="action__title">Panel de reportes</span>
                <span className="action__desc">
                  {esSuperadmin(user)
                    ? 'Estados y notas, categorías y usuarios.'
                    : 'Cambia estados, deja notas y modera.'}
                </span>
              </span>
              <ChevronRightIcon size={22} className="action__chevron" />
            </Link>
          )}
          <Link to="/mapa" className="action">
            <span className="action__icon">
              <MapIcon size={24} />
            </span>
            <span className="action__text">
              <span className="action__title">Mapa de reportes</span>
              <span className="action__desc">Mira qué se reportó y vota lo que te afecta.</span>
            </span>
            <ChevronRightIcon size={22} className="action__chevron" />
          </Link>
          <Link to="/reportes" className="action">
            <span className="action__icon">
              <ListIcon size={24} />
            </span>
            <span className="action__text">
              <span className="action__title">Mis reportes</span>
              <span className="action__desc">Sigue en qué estado están.</span>
            </span>
            <ChevronRightIcon size={22} className="action__chevron" />
          </Link>
        </nav>

        <dl className="account">
          <div>
            <dt>Cuenta</dt>
            <dd>{user.email}</dd>
          </div>
          <div>
            <dt>Nombre</dt>
            <dd>{user.nombre}</dd>
          </div>
        </dl>
        <Link to="/cuenta/contrasena" className="link-button home__contrasena">
          <KeyIcon size={18} />
          Cambiar contraseña
        </Link>

        {user.rol === 'ciudadano' && <AjusteAvisos />}

        {/* Sin red el aviso de arriba ya lo explica; no repetirlo en rojo. */}
        {/* Diagnóstico técnico: solo en desarrollo o para administradores. */}
        {!showOffline && (import.meta.env.DEV || esAdministrador(user)) && <BackendStatus />}
      </main>

      <DialogoSalir
        abierto={preguntar}
        pendientes={pendientes.length}
        saliendo={saliendo}
        onGuardar={() => void salir('guardar')}
        onBorrar={() => void salir('borrar')}
        onCancelar={() => setPreguntar(false)}
      />
    </div>
  )
}
