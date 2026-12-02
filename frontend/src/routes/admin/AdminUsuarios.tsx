import { useEffect, useState, type FormEvent } from 'react'
import { Link } from 'react-router'
import { ApiError, NetworkError } from '../../api/client'
import {
  cambiarActivo,
  cambiarRol,
  crearAdministrador,
  fetchUsuarios,
  type FiltrosUsuarios,
  type UsuarioAdmin,
} from '../../api/gestion'
import type { Pagina } from '../../api/reportes'
import { ROL_LABEL, type Rol } from '../../auth/session'
import { Dialogo, DialogoConfirmar } from '../../components/Dialogo'
import {
  FormAlert,
  PasswordField,
  Requirements,
  SubmitButton,
  TextField,
} from '../../components/form/fields'
import { useForm } from '../../components/form/useForm'
import { PlusIcon, Spinner } from '../../components/Icons'
import { passwordChecks, validateEmail, validateNewPassword, validateNombre } from '../../lib/validation'
import { AvisoError } from './AdminPanel'
import { mensajeError } from './errores'

const ROLES: Rol[] = ['ciudadano', 'administrador', 'superadmin']
const POR_PAGINA = 25
const fecha = new Intl.DateTimeFormat('es-MX', { day: 'numeric', month: 'short', year: 'numeric' })

type Carga =
  | { kind: 'loading' }
  | { kind: 'ok'; pagina: Pagina<UsuarioAdmin> }
  | { kind: 'error'; message: string; offline: boolean }

type Confirmacion =
  | { tipo: 'rol'; usuario: UsuarioAdmin; rol: Rol }
  | { tipo: 'desactivar'; usuario: UsuarioAdmin }
  | null

function errorDeAccion(error: unknown): string {
  if (error instanceof NetworkError) return 'Sin conexión: no se guardó. Inténtalo cuando vuelva la señal.'
  if (error instanceof ApiError) return error.message
  return 'Algo salió mal. Inténtalo de nuevo.'
}

const VACIOS: FiltrosUsuarios = { q: '', rol: '', activo: 'todos' }

/** Gestión de usuarios (solo superadmin): todo desde la lista, con confirmación en lo delicado. */
export function AdminUsuarios() {
  const [filtros, setFiltros] = useState<FiltrosUsuarios>(VACIOS)
  const [busqueda, setBusqueda] = useState('')
  const [pagina, setPagina] = useState(1)
  const [carga, setCarga] = useState<Carga>({ kind: 'loading' })
  const [intento, setIntento] = useState(0)
  const [creando, setCreando] = useState(false)
  const [confirmacion, setConfirmacion] = useState<Confirmacion>(null)
  const [pendiente, setPendiente] = useState(false)
  const [errorConfirmacion, setErrorConfirmacion] = useState<string | null>(null)
  const [aviso, setAviso] = useState('')
  const [activando, setActivando] = useState<number | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    fetchUsuarios(filtros, pagina, controller.signal).then(
      (p) => setCarga({ kind: 'ok', pagina: p }),
      (error: unknown) => {
        if (!controller.signal.aborted) setCarga({ kind: 'error', ...mensajeError(error, 'los usuarios') })
      },
    )
    return () => controller.abort()
  }, [filtros, pagina, intento])

  const cambiarFiltros = (cambio: Partial<FiltrosUsuarios>) => {
    setFiltros((f) => ({ ...f, ...cambio }))
    setPagina(1)
  }

  const buscar = (e: FormEvent) => {
    e.preventDefault()
    cambiarFiltros({ q: busqueda })
  }

  const reemplazar = (cambiado: UsuarioAdmin) =>
    setCarga((c) =>
      c.kind === 'ok'
        ? {
            ...c,
            pagina: {
              ...c.pagina,
              results: c.pagina.results.map((u) => (u.id === cambiado.id ? cambiado : u)),
            },
          }
        : c,
    )

  const activar = async (u: UsuarioAdmin) => {
    setActivando(u.id)
    try {
      reemplazar(await cambiarActivo(u.id, true))
      setAviso(`La cuenta de ${u.nombre} está activa otra vez.`)
    } catch (error) {
      setAviso(errorDeAccion(error))
    } finally {
      setActivando(null)
    }
  }

  const confirmar = async () => {
    if (!confirmacion) return
    setPendiente(true)
    setErrorConfirmacion(null)
    try {
      if (confirmacion.tipo === 'rol') {
        reemplazar(await cambiarRol(confirmacion.usuario.id, confirmacion.rol))
        setAviso(`${confirmacion.usuario.nombre} ahora es ${ROL_LABEL[confirmacion.rol]}.`)
      } else {
        reemplazar(await cambiarActivo(confirmacion.usuario.id, false))
        setAviso(`Se desactivó la cuenta de ${confirmacion.usuario.nombre} y se cerraron sus sesiones.`)
      }
      setConfirmacion(null)
    } catch (error) {
      setErrorConfirmacion(errorDeAccion(error))
    } finally {
      setPendiente(false)
    }
  }

  const total = carga.kind === 'ok' ? carga.pagina.count : null
  const usuarios = carga.kind === 'ok' ? carga.pagina.results : []
  const paginas = total ? Math.ceil(total / POR_PAGINA) : 1
  const hayFiltros = filtros.q || filtros.rol || filtros.activo !== 'todos'

  return (
    <main className="admin__main gestion">
      <div className="gestion__bar">
        <h2 className="list-head__title">
          Usuarios {total !== null && <span className="list-head__num">{total.toLocaleString('es-MX')}</span>}
        </h2>
        <button type="button" className="btn btn--primary gestion__nuevo" onClick={() => setCreando(true)}>
          <PlusIcon size={20} />
          Nuevo administrador
        </button>
      </div>

      <div className="gestion-filtros">
        <form className="admin-buscar" role="search" onSubmit={buscar}>
          <label htmlFor="usuarios-q" className="visually-hidden">
            Buscar por nombre o email
          </label>
          <input
            id="usuarios-q"
            type="search"
            className="field__input"
            placeholder="Nombre o email"
            value={busqueda}
            maxLength={100}
            onChange={(e) => setBusqueda(e.target.value)}
          />
          <button type="submit" className="btn btn--secondary">
            Buscar
          </button>
        </form>
        <div className="field">
          <label className="field__label" htmlFor="usuarios-rol">
            Rol
          </label>
          <select
            id="usuarios-rol"
            className="field__input"
            value={filtros.rol}
            onChange={(e) => cambiarFiltros({ rol: e.target.value as Rol | '' })}
          >
            <option value="">Todos</option>
            {ROLES.map((r) => (
              <option key={r} value={r}>
                {ROL_LABEL[r]}
              </option>
            ))}
          </select>
        </div>
        <div className="field">
          <label className="field__label" htmlFor="usuarios-activo">
            Estado
          </label>
          <select
            id="usuarios-activo"
            className="field__input"
            value={filtros.activo}
            onChange={(e) => cambiarFiltros({ activo: e.target.value as FiltrosUsuarios['activo'] })}
          >
            <option value="todos">Todas</option>
            <option value="si">Activas</option>
            <option value="no">Desactivadas</option>
          </select>
        </div>
      </div>

      <p className="gestion__aviso" role="status">
        {aviso}
      </p>

      {carga.kind === 'loading' && (
        <div aria-busy="true">
          <p className="visually-hidden" role="status">
            Cargando los usuarios…
          </p>
          <ul className="gestion-lista" aria-hidden="true">
            {[0, 1, 2].map((i) => (
              <li key={i} className="gestion-fila">
                <span className="gestion-fila__cuerpo">
                  <span className="skeleton skeleton--line" />
                  <span className="skeleton skeleton--line skeleton--short" />
                </span>
              </li>
            ))}
          </ul>
        </div>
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

      {carga.kind === 'ok' && usuarios.length === 0 && (
        <section className="empty" aria-labelledby="sin-usuarios">
          <h2 id="sin-usuarios">Nadie coincide</h2>
          <p>Prueba con otra búsqueda u otros filtros.</p>
          {hayFiltros && (
            <button
              type="button"
              className="link-button"
              onClick={() => {
                setBusqueda('')
                cambiarFiltros(VACIOS)
              }}
            >
              Quitar filtros
            </button>
          )}
        </section>
      )}

      {carga.kind === 'ok' && usuarios.length > 0 && (
        <ul className="gestion-lista">
          {usuarios.map((u) => (
            <li key={u.id} className={`gestion-fila gestion-fila--usuario ${u.activo ? '' : 'is-inactiva'}`}>
              <div className="gestion-fila__cuerpo">
                <Link to={`/admin-panel/usuarios/${u.id}`} className="gestion-fila__titulo gestion-fila__link">
                  {u.nombre}
                </Link>
                <span className="gestion-fila__email">{u.email}</span>
                <span className="gestion-fila__meta">
                  {u.es_tu_cuenta && <span className="gestion-pill gestion-pill--ok">Tu cuenta</span>}
                  {!u.activo && <span className="gestion-pill">Desactivada</span>}
                  <span>Desde {fecha.format(new Date(u.date_joined))}</span>
                </span>
              </div>
              <div className="gestion-fila__acciones">
                <div className="field gestion-rol">
                  <label className="visually-hidden" htmlFor={`rol-${u.id}`}>
                    Rol de {u.nombre}
                  </label>
                  <select
                    id={`rol-${u.id}`}
                    className="field__input"
                    value={u.rol}
                    disabled={u.es_tu_cuenta}
                    aria-describedby={u.es_tu_cuenta ? `rol-${u.id}-nota` : undefined}
                    onChange={(e) => {
                      setErrorConfirmacion(null)
                      setConfirmacion({ tipo: 'rol', usuario: u, rol: e.target.value as Rol })
                    }}
                  >
                    {ROLES.map((r) => (
                      <option key={r} value={r}>
                        {ROL_LABEL[r]}
                      </option>
                    ))}
                  </select>
                  {u.es_tu_cuenta && (
                    <span className="visually-hidden" id={`rol-${u.id}-nota`}>
                      No puedes cambiar tu propio rol.
                    </span>
                  )}
                </div>
                {!u.es_tu_cuenta &&
                  (u.activo ? (
                    <button
                      type="button"
                      className="btn btn--danger gestion-btn"
                      onClick={() => {
                        setErrorConfirmacion(null)
                        setConfirmacion({ tipo: 'desactivar', usuario: u })
                      }}
                    >
                      Desactivar<span className="visually-hidden"> a {u.nombre}</span>
                    </button>
                  ) : (
                    <button
                      type="button"
                      className="btn btn--secondary gestion-btn"
                      onClick={() => void activar(u)}
                      disabled={activando === u.id}
                    >
                      {activando === u.id ? <Spinner size={18} /> : null}
                      {activando === u.id ? 'Activando…' : 'Activar'}
                      <span className="visually-hidden"> a {u.nombre}</span>
                    </button>
                  ))}
              </div>
            </li>
          ))}
        </ul>
      )}

      {carga.kind === 'ok' && paginas > 1 && (
        <nav className="admin-paginas" aria-label="Páginas">
          <button
            type="button"
            className="btn btn--secondary"
            disabled={pagina <= 1}
            onClick={() => setPagina((p) => p - 1)}
          >
            Anterior
          </button>
          <span>
            Página {pagina} de {paginas}
          </span>
          <button
            type="button"
            className="btn btn--secondary"
            disabled={pagina >= paginas}
            onClick={() => setPagina((p) => p + 1)}
          >
            Siguiente
          </button>
        </nav>
      )}

      <Dialogo abierto={creando} titulo="Nuevo administrador" onCerrar={() => setCreando(false)}>
        <FormularioAdministrador
          onCreado={(u) => {
            setCreando(false)
            setAviso(`Se creó la cuenta de ${u.nombre}. Pásale su contraseña en persona; podrá cambiarla al entrar.`)
            setBusqueda('')
            setFiltros(VACIOS)
            setPagina(1)
            setIntento((n) => n + 1)
          }}
          onCancelar={() => setCreando(false)}
        />
      </Dialogo>

      <DialogoConfirmar
        abierto={confirmacion !== null}
        titulo={
          confirmacion?.tipo === 'rol'
            ? `¿Cambiar el rol de ${confirmacion.usuario.nombre}?`
            : `¿Desactivar la cuenta de ${confirmacion?.usuario.nombre ?? ''}?`
        }
        texto={
          confirmacion?.tipo === 'rol' ? (
            <p>
              Pasa de <strong>{ROL_LABEL[confirmacion.usuario.rol]}</strong> a{' '}
              <strong>{ROL_LABEL[confirmacion.rol]}</strong>. {DESCRIPCION_ROL[confirmacion.rol]}
            </p>
          ) : (
            <p>
              No podrá entrar y se cerrarán sus sesiones en todos sus dispositivos. Sus reportes se conservan. Puedes
              volver a activarla cuando quieras.
            </p>
          )
        }
        confirmar={
          confirmacion?.tipo === 'rol' ? `Cambiar a ${ROL_LABEL[confirmacion.rol]}` : 'Desactivar cuenta'
        }
        peligro={confirmacion?.tipo === 'desactivar'}
        pendiente={pendiente}
        error={errorConfirmacion}
        onConfirmar={() => void confirmar()}
        onCancelar={() => setConfirmacion(null)}
      />
    </main>
  )
}

const DESCRIPCION_ROL: Record<Rol, string> = {
  ciudadano: 'Podrá reportar y votar, y pierde el acceso al panel.',
  administrador: 'Podrá gestionar reportes en el panel, pero no categorías ni usuarios.',
  superadmin: 'Podrá hacer todo, incluido gestionar categorías y usuarios.',
}

function FormularioAdministrador({
  onCreado,
  onCancelar,
}: {
  onCreado: (u: UsuarioAdmin) => void
  onCancelar: () => void
}) {
  const [pendiente, setPendiente] = useState(false)
  const [errorGeneral, setErrorGeneral] = useState<string | null>(null)
  const form = useForm(
    { nombre: '', email: '', password: '' },
    { nombre: validateNombre, email: validateEmail, password: validateNewPassword },
  )

  const enviar = form.handleSubmit(async () => {
    setPendiente(true)
    setErrorGeneral(null)
    try {
      onCreado(
        await crearAdministrador({
          nombre: form.values.nombre.trim(),
          email: form.values.email.trim(),
          password: form.values.password,
        }),
      )
    } catch (error) {
      if (error instanceof ApiError && form.applyServerErrors(error.fieldErrors)) return
      setErrorGeneral(errorDeAccion(error))
    } finally {
      setPendiente(false)
    }
  })

  return (
    <form className="form dialogo__form" onSubmit={enviar} noValidate>
      <p className="dialogo__nota">
        Podrá gestionar reportes en el panel. Pásale la contraseña inicial en persona; la cambia desde «Cambiar
        contraseña».
      </p>
      {errorGeneral && <FormAlert>{errorGeneral}</FormAlert>}
      <TextField label="Nombre" autoComplete="off" autoCapitalize="words" required {...form.field('nombre')} />
      <TextField
        label="Email"
        type="email"
        inputMode="email"
        autoComplete="off"
        autoCapitalize="off"
        autoCorrect="off"
        spellCheck={false}
        required
        {...form.field('email')}
      />
      <PasswordField
        label="Contraseña inicial"
        autoComplete="new-password"
        required
        hint={<Requirements items={passwordChecks(form.values.password)} />}
        {...form.field('password')}
      />
      <div className="dialogo__actions">
        <SubmitButton pending={pendiente} pendingLabel="Creando…">
          Crear administrador
        </SubmitButton>
        <button type="button" className="link-button" onClick={onCancelar} disabled={pendiente}>
          Cancelar
        </button>
      </div>
    </form>
  )
}
