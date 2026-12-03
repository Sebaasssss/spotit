import { useEffect, useState } from 'react'
import { Link, useParams } from 'react-router'
import { ApiError } from '../../api/client'
import { fetchUsuario, type EventoUsuario, type UsuarioAdminDetalle } from '../../api/gestion'
import { ROL_LABEL, type Rol } from '../../auth/session'
import { ArrowLeftIcon } from '../../components/Icons'
import { AvisoError } from './AdminPanel'
import { mensajeError } from './errores'

const fechaHora = new Intl.DateTimeFormat('es-MX', { dateStyle: 'medium', timeStyle: 'short' })

type Carga =
  | { kind: 'loading' }
  | { kind: 'ok'; usuario: UsuarioAdminDetalle }
  | { kind: 'no-existe' }
  | { kind: 'error'; message: string; offline: boolean }

function valor(v: string) {
  return (ROL_LABEL as Record<string, string>)[v as Rol] ?? v
}

function describir(e: EventoUsuario) {
  if (e.accion === 'rol') return `Rol: ${valor(e.antes)} → ${valor(e.despues)}`
  if (e.accion === 'creado') return `Cuenta creada como ${valor(e.despues)}`
  return e.accion_texto
}

/** Detalle de una cuenta y su bitácora (solo lectura). Los cambios se hacen desde la lista. */
export function AdminUsuario() {
  const { id = '' } = useParams()
  const [carga, setCarga] = useState<Carga>({ kind: 'loading' })
  const [intento, setIntento] = useState(0)

  useEffect(() => {
    const controller = new AbortController()
    fetchUsuario(id, controller.signal).then(
      (usuario) => setCarga({ kind: 'ok', usuario }),
      (error: unknown) => {
        if (controller.signal.aborted) return
        if (error instanceof ApiError && error.status === 404) setCarga({ kind: 'no-existe' })
        else setCarga({ kind: 'error', ...mensajeError(error, 'la cuenta') })
      },
    )
    return () => controller.abort()
  }, [id, intento])

  return (
    <main className="admin__main gestion">
      <Link to="/admin-panel/usuarios" className="link-button">
        <ArrowLeftIcon size={18} />
        Usuarios
      </Link>

      {carga.kind === 'loading' && (
        <div aria-busy="true">
          <p className="visually-hidden" role="status">
            Cargando la cuenta…
          </p>
          <span className="skeleton skeleton--line" aria-hidden="true" />
        </div>
      )}

      {carga.kind === 'no-existe' && (
        <section className="empty" aria-labelledby="no-existe">
          <h2 id="no-existe">Esa cuenta no existe</h2>
          <p>Vuelve a la lista de usuarios.</p>
        </section>
      )}

      {carga.kind === 'error' && (
        <AvisoError
          {...carga}
          onReintentar={() => {
            setCarga({ kind: 'loading' })
            setIntento((n) => n + 1)
          }}
        />
      )}

      {carga.kind === 'ok' && (
        <>
          <section className="admin-block" aria-labelledby="usuario-nombre">
            <h2 id="usuario-nombre" className="gestion-detalle__nombre">
              {carga.usuario.nombre}
            </h2>
            <dl className="account">
              <div>
                <dt>Email</dt>
                <dd>{carga.usuario.email}</dd>
              </div>
              <div>
                <dt>Rol</dt>
                <dd>{ROL_LABEL[carga.usuario.rol]}</dd>
              </div>
              <div>
                <dt>Estado</dt>
                <dd>{carga.usuario.activo ? 'Activa' : 'Desactivada'}</dd>
              </div>
              <div>
                <dt>Registro</dt>
                <dd>{fechaHora.format(new Date(carga.usuario.date_joined))}</dd>
              </div>
              <div>
                <dt>Último acceso</dt>
                <dd>
                  {carga.usuario.last_login ? fechaHora.format(new Date(carga.usuario.last_login)) : 'Nunca'}
                </dd>
              </div>
            </dl>
          </section>

          <section className="admin-block" aria-labelledby="bitacora-titulo">
            <h2 id="bitacora-titulo" className="list-head__title">
              Bitácora
            </h2>
            {carga.usuario.eventos.length === 0 ? (
              <p className="admin-block__vacio">Sin cambios registrados.</p>
            ) : (
              <ol className="bitacora">
                {carga.usuario.eventos.map((e) => (
                  <li key={e.id}>
                    <span className="bitacora__que">{describir(e)}</span>
                    <span className="bitacora__meta">
                      <time dateTime={e.creado}>{fechaHora.format(new Date(e.creado))}</time>
                      {e.actor && <> · por {e.actor}</>}
                    </span>
                  </li>
                ))}
              </ol>
            )}
            <p className="dialogo__nota">La bitácora no se puede editar ni borrar.</p>
          </section>
        </>
      )}
    </main>
  )
}
