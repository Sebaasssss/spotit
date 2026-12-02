import { useEffect, useId, useRef, type ReactNode } from 'react'
import { Spinner } from './Icons'

type DialogoProps = {
  abierto: boolean
  titulo: string
  /** Mientras se guarda, Escape y el fondo no cierran. */
  ocupado?: boolean
  onCerrar: () => void
  children: ReactNode
  className?: string
}

/**
 * Diálogo modal nativo (<dialog> con showModal): foco atrapado, Escape cierra y el foco vuelve
 * a quien lo abrió. Mismo lenguaje visual que DialogoSalir (.dialogo).
 */
export function Dialogo({ abierto, titulo, ocupado = false, onCerrar, children, className = '' }: DialogoProps) {
  const ref = useRef<HTMLDialogElement>(null)
  const tituloId = useId()

  useEffect(() => {
    const dialogo = ref.current
    if (!dialogo) return
    if (abierto && !dialogo.open) {
      dialogo.showModal()
      // showModal enfoca el primer control; si el contenido marca otro (la opción segura de
      // una confirmación), se enfoca ese. React aplica `autoFocus` antes de abrir el diálogo,
      // así que no sirve aquí.
      dialogo.querySelector<HTMLElement>('[data-enfoque-inicial]')?.focus()
    }
    if (!abierto && dialogo.open) dialogo.close()
  }, [abierto])

  return (
    <dialog
      ref={ref}
      className={`dialogo ${className}`}
      aria-labelledby={tituloId}
      onCancel={(e) => {
        e.preventDefault()
        if (!ocupado) onCerrar()
      }}
    >
      <h2 id={tituloId} className="dialogo__title">
        {titulo}
      </h2>
      {abierto && children}
    </dialog>
  )
}

type ConfirmarProps = {
  abierto: boolean
  titulo: string
  texto: ReactNode
  /** Texto del botón que confirma, en verbo: «Desactivar», «Cambiar a Administrador». */
  confirmar: string
  /** Acción destructiva: el botón va en rojo. */
  peligro?: boolean
  pendiente: boolean
  error?: string | null
  onConfirmar: () => void
  onCancelar: () => void
}

/**
 * Confirmación de una acción destructiva o de rol. La opción segura (cancelar) recibe el foco
 * al abrir, así un Enter accidental no confirma; la acción dice exactamente qué va a pasar.
 */
export function DialogoConfirmar({
  abierto,
  titulo,
  texto,
  confirmar,
  peligro = false,
  pendiente,
  error,
  onConfirmar,
  onCancelar,
}: ConfirmarProps) {
  const textoId = useId()
  return (
    <Dialogo abierto={abierto} titulo={titulo} ocupado={pendiente} onCerrar={onCancelar}>
      <div className="dialogo__text" id={textoId}>
        {texto}
      </div>
      {error && (
        <p className="dialogo__error" role="alert">
          {error}
        </p>
      )}
      <div className="dialogo__actions">
        <button
          type="button"
          className={`btn btn--block ${peligro ? 'btn--danger' : 'btn--primary'}`}
          onClick={onConfirmar}
          disabled={pendiente}
          aria-describedby={textoId}
        >
          {pendiente && <Spinner size={20} />}
          {pendiente ? 'Guardando…' : confirmar}
        </button>
        <button type="button" className="link-button" onClick={onCancelar} disabled={pendiente} data-enfoque-inicial>
          Cancelar
        </button>
      </div>
    </Dialogo>
  )
}
