import { useEffect, useRef, useState } from 'react'
import { Dialogo } from '../Dialogo'
import { CameraIcon, ImageIcon, Spinner } from '../Icons'

type Estado = 'pidiendo' | 'lista' | 'negado' | 'sin-camara' | 'capturando'

type Props = {
  abierto: boolean
  onFoto: (file: File) => void
  onCerrar: () => void
  /** Cámara del sistema (`<input capture>`): no necesita el permiso de la web. */
  onCamaraSistema: () => void
  onGaleria: () => void
}

/**
 * Cámara dentro de la app. Al abrirse pide el permiso de cámara (el navegador muestra su aviso
 * en ese momento, nunca al cargar la app), muestra la vista previa y toma la foto de un cuadro
 * del video. Si el permiso se niega o no hay cámara, ofrece la cámara del sistema y la galería.
 */
export function CamaraDialogo({ abierto, onFoto, onCerrar, onCamaraSistema, onGaleria }: Props) {
  return (
    <Dialogo abierto={abierto} titulo="Tomar foto" onCerrar={onCerrar} className="dialogo--camara">
      <Camara onFoto={onFoto} onCerrar={onCerrar} onCamaraSistema={onCamaraSistema} onGaleria={onGaleria} />
    </Dialogo>
  )
}

function Camara({ onFoto, onCerrar, onCamaraSistema, onGaleria }: Omit<Props, 'abierto'>) {
  const video = useRef<HTMLVideoElement>(null)
  const stream = useRef<MediaStream | null>(null)
  const [estado, setEstado] = useState<Estado>('pidiendo')

  useEffect(() => {
    let cancelado = false
    navigator.mediaDevices
      .getUserMedia({
        video: { facingMode: { ideal: 'environment' }, width: { ideal: 1920 }, height: { ideal: 1080 } },
        audio: false,
      })
      .then((s) => {
        if (cancelado) {
          s.getTracks().forEach((t) => t.stop())
          return
        }
        stream.current = s
        if (video.current) {
          video.current.srcObject = s
          void video.current.play().catch(() => {})
        }
        setEstado('lista')
      })
      .catch((err: unknown) => {
        if (cancelado) return
        const nombre = err instanceof DOMException ? err.name : ''
        setEstado(nombre === 'NotAllowedError' || nombre === 'SecurityError' ? 'negado' : 'sin-camara')
      })
    return () => {
      cancelado = true
      stream.current?.getTracks().forEach((t) => t.stop())
      stream.current = null
    }
  }, [])

  const tomar = () => {
    const v = video.current
    if (!v || !v.videoWidth) return
    setEstado('capturando')
    const canvas = document.createElement('canvas')
    canvas.width = v.videoWidth
    canvas.height = v.videoHeight
    canvas.getContext('2d')?.drawImage(v, 0, 0)
    canvas.toBlob(
      (blob) => {
        if (!blob) {
          setEstado('lista')
          return
        }
        onFoto(new File([blob], `foto-${Date.now()}.jpg`, { type: 'image/jpeg' }))
      },
      'image/jpeg',
      0.92,
    )
  }

  // Cambiar de opción: primero se cierra (y se apaga la cámara) y luego se abre la otra.
  const usar = (accion: () => void) => {
    onCerrar()
    accion()
  }

  if (estado === 'negado' || estado === 'sin-camara') {
    return (
      <>
        <div className="dialogo__text" role="alert">
          {estado === 'negado' ? (
            <>
              <p>SpotIt no tiene permiso para usar la cámara.</p>
              <p className="camara__ayuda">
                Para activarlo: en iPhone, <strong>Ajustes → Safari → Cámara → Permitir</strong>; en la
                computadora o Android, toca el candado junto a la dirección y permite la cámara.
              </p>
            </>
          ) : (
            <p>No encontramos una cámara disponible en este dispositivo.</p>
          )}
          <p className="camara__ayuda">Mientras tanto, puedes usar otra opción:</p>
        </div>
        <div className="dialogo__actions">
          <button type="button" className="btn btn--primary btn--block" onClick={() => usar(onCamaraSistema)}>
            <CameraIcon size={20} />
            Usar la cámara del dispositivo
          </button>
          <button type="button" className="btn btn--secondary btn--block" onClick={() => usar(onGaleria)}>
            <ImageIcon size={20} />
            Elegir de la galería
          </button>
          <button type="button" className="link-button" onClick={onCerrar}>
            Cancelar
          </button>
        </div>
      </>
    )
  }

  return (
    <>
      <div className="camara__visor">
        <video ref={video} className="camara__video" playsInline muted autoPlay aria-label="Vista de la cámara" />
        {estado === 'pidiendo' && (
          <p className="camara__estado" role="status">
            <Spinner size={20} /> Permite el acceso a la cámara para tomar la foto…
          </p>
        )}
      </div>
      <div className="dialogo__actions">
        <button
          type="button"
          className="btn btn--primary btn--block"
          onClick={tomar}
          disabled={estado !== 'lista'}
          data-enfoque-inicial
        >
          {estado === 'capturando' ? <Spinner size={20} /> : <CameraIcon size={20} />}
          {estado === 'capturando' ? 'Guardando…' : 'Tomar foto'}
        </button>
        <button type="button" className="link-button" onClick={onCerrar}>
          Cancelar
        </button>
      </div>
    </>
  )
}
