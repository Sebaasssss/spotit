import { useEffect, useState } from 'react'
import { ApiError, NetworkError } from '../../api/client'
import {
  borrarCategoria,
  crearCategoria,
  editarCategoria,
  fetchCategoriasAdmin,
  fetchIconos,
  type CategoriaAdmin,
  type IconoDisponible,
} from '../../api/gestion'
import { Dialogo, DialogoConfirmar } from '../../components/Dialogo'
import { FormAlert, SubmitButton, TextField } from '../../components/form/fields'
import { useForm } from '../../components/form/useForm'
import { CategoriaIcon, CheckIcon, PencilIcon, PlusIcon, TrashIcon } from '../../components/Icons'
import { AvisoError } from './AdminPanel'
import { mensajeError } from './errores'

type Carga =
  | { kind: 'loading' }
  | { kind: 'ok'; categorias: CategoriaAdmin[] }
  | { kind: 'error'; message: string; offline: boolean }

type Formulario = { modo: 'nueva' } | { modo: 'editar'; categoria: CategoriaAdmin } | null
type Confirmacion = { tipo: 'desactivar' | 'borrar'; categoria: CategoriaAdmin } | null

function reportes(n: number) {
  return n === 1 ? '1 reporte' : `${n.toLocaleString('es-MX')} reportes`
}

function errorDeAccion(error: unknown): string {
  if (error instanceof NetworkError) return 'Sin conexión: no se guardó. Inténtalo cuando vuelva la señal.'
  if (error instanceof ApiError) return error.message
  return 'Algo salió mal. Inténtalo de nuevo.'
}

/** Catálogo de categorías (solo superadmin): crear, editar, desactivar y borrar desde la lista. */
export function AdminCategorias() {
  const [carga, setCarga] = useState<Carga>({ kind: 'loading' })
  const [intento, setIntento] = useState(0)
  const [iconos, setIconos] = useState<IconoDisponible[]>([])
  const [formulario, setFormulario] = useState<Formulario>(null)
  const [confirmacion, setConfirmacion] = useState<Confirmacion>(null)
  const [pendiente, setPendiente] = useState(false)
  const [errorConfirmacion, setErrorConfirmacion] = useState<string | null>(null)
  const [aviso, setAviso] = useState('')
  const [activando, setActivando] = useState<number | null>(null)

  useEffect(() => {
    const controller = new AbortController()
    Promise.all([fetchCategoriasAdmin(controller.signal), fetchIconos(controller.signal)]).then(
      ([categorias, disponibles]) => {
        setCarga({ kind: 'ok', categorias })
        setIconos(disponibles)
      },
      (error: unknown) => {
        if (!controller.signal.aborted) setCarga({ kind: 'error', ...mensajeError(error, 'las categorías') })
      },
    )
    return () => controller.abort()
  }, [intento])

  const reemplazar = (cambiada: CategoriaAdmin) =>
    setCarga((c) =>
      c.kind === 'ok'
        ? { ...c, categorias: c.categorias.map((x) => (x.id === cambiada.id ? cambiada : x)) }
        : c,
    )

  const activar = async (categoria: CategoriaAdmin) => {
    setActivando(categoria.id)
    try {
      reemplazar(await editarCategoria(categoria.id, { activa: true }))
      setAviso(`«${categoria.nombre}» vuelve a aparecer en el formulario.`)
    } catch (error) {
      setAviso(errorDeAccion(error))
    } finally {
      setActivando(null)
    }
  }

  const confirmar = async () => {
    if (!confirmacion) return
    const { tipo, categoria } = confirmacion
    setPendiente(true)
    setErrorConfirmacion(null)
    try {
      if (tipo === 'desactivar') {
        reemplazar(await editarCategoria(categoria.id, { activa: false }))
        setAviso(`«${categoria.nombre}» ya no aparece en el formulario. Sus reportes la conservan.`)
      } else {
        await borrarCategoria(categoria.id)
        setCarga((c) =>
          c.kind === 'ok' ? { ...c, categorias: c.categorias.filter((x) => x.id !== categoria.id) } : c,
        )
        setAviso(`Se borró «${categoria.nombre}».`)
      }
      setConfirmacion(null)
    } catch (error) {
      setErrorConfirmacion(errorDeAccion(error))
    } finally {
      setPendiente(false)
    }
  }

  const guardada = (categoria: CategoriaAdmin, nueva: boolean) => {
    setCarga((c) => {
      if (c.kind !== 'ok') return c
      const categorias = nueva
        ? [...c.categorias, categoria]
        : c.categorias.map((x) => (x.id === categoria.id ? categoria : x))
      categorias.sort((a, b) => a.orden - b.orden || a.nombre.localeCompare(b.nombre, 'es'))
      return { ...c, categorias }
    })
    setAviso(nueva ? `Se creó «${categoria.nombre}».` : `Se guardaron los cambios de «${categoria.nombre}».`)
    setFormulario(null)
  }

  const categorias = carga.kind === 'ok' ? carga.categorias : []

  return (
    <main className="admin__main gestion">
      <div className="gestion__bar">
        <h2 className="list-head__title">
          Categorías {carga.kind === 'ok' && <span className="list-head__num">{categorias.length}</span>}
        </h2>
        <button
          type="button"
          className="btn btn--primary gestion__nuevo"
          onClick={() => setFormulario({ modo: 'nueva' })}
          disabled={carga.kind !== 'ok'}
        >
          <PlusIcon size={20} />
          Nueva categoría
        </button>
      </div>

      <p className="gestion__aviso" role="status">
        {aviso}
      </p>

      {carga.kind === 'loading' && (
        <div aria-busy="true">
          <p className="visually-hidden" role="status">
            Cargando las categorías…
          </p>
          <ul className="gestion-lista" aria-hidden="true">
            {[0, 1, 2].map((i) => (
              <li key={i} className="gestion-fila">
                <span className="skeleton gestion-fila__icono" />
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

      {carga.kind === 'ok' && categorias.length === 0 && (
        <section className="empty" aria-labelledby="sin-categorias">
          <h2 id="sin-categorias">Aún no hay categorías</h2>
          <p>Crea la primera para que los ciudadanos puedan reportar.</p>
        </section>
      )}

      {carga.kind === 'ok' && categorias.length > 0 && (
        <ul className="gestion-lista">
          {categorias.map((c) => (
            <li key={c.id} className={`gestion-fila ${c.activa ? '' : 'is-inactiva'}`}>
              <span className="gestion-fila__icono">
                <CategoriaIcon icono={c.icono} size={22} />
              </span>
              <div className="gestion-fila__cuerpo">
                <span className="gestion-fila__titulo">{c.nombre}</span>
                <span className="gestion-fila__meta">
                  {c.activa ? (
                    <span className="gestion-pill gestion-pill--ok">
                      <CheckIcon size={14} /> Activa
                    </span>
                  ) : (
                    <span className="gestion-pill">Inactiva</span>
                  )}
                  <span>{reportes(c.num_reportes)}</span>
                </span>
              </div>
              <div className="gestion-fila__acciones">
                <button
                  type="button"
                  className="btn btn--secondary gestion-btn"
                  onClick={() => setFormulario({ modo: 'editar', categoria: c })}
                >
                  <PencilIcon size={18} />
                  Editar<span className="visually-hidden"> {c.nombre}</span>
                </button>
                {c.activa ? (
                  <button
                    type="button"
                    className="btn btn--secondary gestion-btn"
                    onClick={() => {
                      setErrorConfirmacion(null)
                      setConfirmacion({ tipo: 'desactivar', categoria: c })
                    }}
                  >
                    Desactivar<span className="visually-hidden"> {c.nombre}</span>
                  </button>
                ) : (
                  <button
                    type="button"
                    className="btn btn--secondary gestion-btn"
                    onClick={() => void activar(c)}
                    disabled={activando === c.id}
                  >
                    {activando === c.id ? 'Activando…' : 'Activar'}
                    <span className="visually-hidden"> {c.nombre}</span>
                  </button>
                )}
                {c.num_reportes === 0 && (
                  <button
                    type="button"
                    className="btn btn--danger gestion-btn"
                    onClick={() => {
                      setErrorConfirmacion(null)
                      setConfirmacion({ tipo: 'borrar', categoria: c })
                    }}
                  >
                    <TrashIcon size={18} />
                    Borrar<span className="visually-hidden"> {c.nombre}</span>
                  </button>
                )}
              </div>
            </li>
          ))}
        </ul>
      )}

      <Dialogo
        abierto={formulario !== null}
        titulo={formulario?.modo === 'editar' ? `Editar «${formulario.categoria.nombre}»` : 'Nueva categoría'}
        onCerrar={() => setFormulario(null)}
      >
        {formulario && (
          <FormularioCategoria
            key={formulario.modo === 'editar' ? formulario.categoria.id : 'nueva'}
            categoria={formulario.modo === 'editar' ? formulario.categoria : null}
            iconos={iconos}
            onGuardada={guardada}
            onCancelar={() => setFormulario(null)}
          />
        )}
      </Dialogo>

      <DialogoConfirmar
        abierto={confirmacion !== null}
        titulo={
          confirmacion?.tipo === 'borrar'
            ? `¿Borrar «${confirmacion.categoria.nombre}»?`
            : `¿Desactivar «${confirmacion?.categoria.nombre ?? ''}»?`
        }
        texto={
          confirmacion?.tipo === 'borrar' ? (
            <p>No tiene reportes. Se borra para siempre; no se puede deshacer.</p>
          ) : (
            <p>
              Deja de aparecer en el formulario de nuevo reporte. Los {confirmacion ? reportes(confirmacion.categoria.num_reportes) : ''}{' '}
              que ya la usan la conservan, y los que esperan en un teléfono sin conexión se envían igual. Puedes
              volver a activarla cuando quieras.
            </p>
          )
        }
        confirmar={confirmacion?.tipo === 'borrar' ? 'Borrar' : 'Desactivar'}
        peligro={confirmacion?.tipo === 'borrar'}
        pendiente={pendiente}
        error={errorConfirmacion}
        onConfirmar={() => void confirmar()}
        onCancelar={() => setConfirmacion(null)}
      />
    </main>
  )
}

function validarNombre(v: string) {
  const nombre = v.trim()
  if (!nombre) return 'Escribe el nombre.'
  if (nombre.length < 2) return 'Usa al menos 2 caracteres.'
  if (nombre.length > 80) return 'Máximo 80 caracteres.'
  return null
}

function validarOrden(v: string) {
  if (!/^\d{1,4}$/.test(v.trim())) return 'Escribe un número entero entre 0 y 9999.'
  return null
}

function FormularioCategoria({
  categoria,
  iconos,
  onGuardada,
  onCancelar,
}: {
  categoria: CategoriaAdmin | null
  iconos: IconoDisponible[]
  onGuardada: (c: CategoriaAdmin, nueva: boolean) => void
  onCancelar: () => void
}) {
  const [icono, setIcono] = useState(categoria?.icono ?? 'otro')
  const [errorIcono, setErrorIcono] = useState<string | null>(null)
  const [pendiente, setPendiente] = useState(false)
  const [errorGeneral, setErrorGeneral] = useState<string | null>(null)
  const form = useForm(
    { nombre: categoria?.nombre ?? '', orden: String(categoria?.orden ?? 100) },
    { nombre: validarNombre, orden: validarOrden },
  )

  const enviar = form.handleSubmit(async () => {
    setPendiente(true)
    setErrorGeneral(null)
    setErrorIcono(null)
    const datos = { nombre: form.values.nombre.trim(), icono, orden: Number(form.values.orden) }
    try {
      const guardada = categoria ? await editarCategoria(categoria.id, datos) : await crearCategoria(datos)
      onGuardada(guardada, categoria === null)
    } catch (error) {
      if (error instanceof ApiError) {
        if (error.fieldErrors.icono) setErrorIcono(error.fieldErrors.icono[0])
        if (form.applyServerErrors(error.fieldErrors) || error.fieldErrors.icono) return
      }
      setErrorGeneral(errorDeAccion(error))
    } finally {
      setPendiente(false)
    }
  })

  return (
    <form className="form dialogo__form" onSubmit={enviar} noValidate>
      {errorGeneral && <FormAlert>{errorGeneral}</FormAlert>}
      <TextField label="Nombre" autoComplete="off" required {...form.field('nombre')} />
      {categoria && (
        <p className="dialogo__nota">
          Identificador: <code>{categoria.slug}</code> (no cambia, aunque cambies el nombre).
        </p>
      )}
      <fieldset className="icono-picker" aria-describedby={errorIcono ? 'icono-error' : undefined}>
        <legend className="field__label">Icono</legend>
        <div className="icono-picker__opciones">
          {iconos.map((i) => (
            <label key={i.clave} className="icono-picker__opcion">
              <input
                type="radio"
                name="icono"
                value={i.clave}
                checked={icono === i.clave}
                onChange={() => setIcono(i.clave)}
              />
              <span className="icono-picker__muestra" aria-hidden="true">
                <CategoriaIcon icono={i.clave} size={24} />
              </span>
              <span className="icono-picker__nombre">{i.nombre}</span>
            </label>
          ))}
        </div>
        {errorIcono && (
          <p className="field__error" id="icono-error">
            {errorIcono}
          </p>
        )}
      </fieldset>
      <TextField
        label="Orden en la lista"
        inputMode="numeric"
        hint="Las de número menor aparecen primero en el formulario."
        {...form.field('orden')}
      />
      <div className="dialogo__actions">
        <SubmitButton pending={pendiente} pendingLabel="Guardando…">
          {categoria ? 'Guardar cambios' : 'Crear categoría'}
        </SubmitButton>
        <button type="button" className="link-button" onClick={onCancelar} disabled={pendiente}>
          Cancelar
        </button>
      </div>
    </form>
  )
}
