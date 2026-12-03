import { forwardRef, useEffect, useId, useRef, useState } from 'react'
import { FotoNoValida, hayCamaraWeb, prepararFoto, type FotoPreparada } from '../../lib/foto'
import { AlertIcon, CameraIcon, ImageIcon, Spinner } from '../Icons'
import { CamaraDialogo } from './CamaraDialogo'

type Props = {
  value: FotoPreparada | null
  onChange: (foto: FotoPreparada | null) => void
  error?: string | null
}

/**
 * Foto obligatoria. "Tomar foto" abre la cámara dentro de la app, que pide el permiso de cámara
 * en ese momento (CamaraDialogo); sin getUserMedia, o si la persona lo prefiere tras negar el
 * permiso, usa la cámara del sistema (`capture`). "Elegir de la galería" abre el selector de
 * archivos y funciona aunque la cámara esté bloqueada.
 */
export const PhotoPicker = forwardRef<HTMLButtonElement, Props>(function PhotoPicker(
  { value, onChange, error },
  ref,
) {
  const id = useId()
  const camara = useRef<HTMLInputElement>(null)
  const galeria = useRef<HTMLInputElement>(null)
  const [procesando, setProcesando] = useState(false)
  const [errorLocal, setErrorLocal] = useState<string | null>(null)
  const [preview, setPreview] = useState<string | null>(null)
  const [camaraAbierta, setCamaraAbierta] = useState(false)

  useEffect(() => {
    if (!value) return
    const url = URL.createObjectURL(value.blob)
    setPreview(url)
    return () => URL.revokeObjectURL(url)
  }, [value])

  const elegir = async (input: HTMLInputElement | null) => {
    const file = input?.files?.[0]
    if (input) input.value = '' // permite volver a elegir el mismo archivo
    if (file) await usarArchivo(file)
  }

  const usarArchivo = async (file: File) => {
    setProcesando(true)
    setErrorLocal(null)
    try {
      onChange(await prepararFoto(file))
    } catch (err) {
      setErrorLocal(err instanceof FotoNoValida ? err.message : 'No se pudo usar esa foto.')
    } finally {
      setProcesando(false)
    }
  }

  const mensaje = errorLocal ?? error ?? null
  const errorId = mensaje ? `${id}-error` : undefined

  return (
    <fieldset className={`field picker ${mensaje ? 'field--invalid' : ''}`} aria-describedby={errorId}>
      <legend className="field__label">Foto</legend>

      {value && preview ? (
        <figure className="photo-preview">
          <img src={preview} alt="Vista previa de la foto del reporte" />
        </figure>
      ) : (
        <p className="picker__hint">Una foto clara ayuda a encontrar y arreglar el problema.</p>
      )}

      <div className="picker__actions">
        <button
          ref={ref}
          type="button"
          className="btn btn--secondary"
          onClick={() => (hayCamaraWeb() ? setCamaraAbierta(true) : camara.current?.click())}
          disabled={procesando}
        >
          <CameraIcon size={20} />
          <span>{value ? 'Tomar otra' : 'Tomar foto'}</span>
        </button>
        <button
          type="button"
          className="btn btn--secondary"
          onClick={() => galeria.current?.click()}
          disabled={procesando}
        >
          <ImageIcon size={20} />
          <span>{value ? 'Elegir otra' : 'Elegir de la galería'}</span>
        </button>
      </div>

      <input
        ref={camara}
        type="file"
        accept="image/*"
        capture="environment"
        className="visually-hidden"
        tabIndex={-1}
        aria-hidden="true"
        onChange={(e) => void elegir(e.currentTarget)}
      />
      <input
        ref={galeria}
        type="file"
        accept="image/*,.heic,.heif"
        className="visually-hidden"
        tabIndex={-1}
        aria-hidden="true"
        data-testid="foto-galeria"
        onChange={(e) => void elegir(e.currentTarget)}
      />

      <CamaraDialogo
        abierto={camaraAbierta}
        onCerrar={() => setCamaraAbierta(false)}
        onFoto={(file) => {
          setCamaraAbierta(false)
          void usarArchivo(file)
        }}
        onCamaraSistema={() => camara.current?.click()}
        onGaleria={() => galeria.current?.click()}
      />

      {procesando && (
        <p className="picker__status" role="status">
          <Spinner size={18} /> Preparando la foto…
        </p>
      )}
      {mensaje && (
        <p className="field__error" id={errorId} role="alert">
          <AlertIcon size={18} />
          <span>{mensaje}</span>
        </p>
      )}
    </fieldset>
  )
})
