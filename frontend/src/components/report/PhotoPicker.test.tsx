import { render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { beforeEach, describe, expect, it, vi } from 'vitest'
import { PhotoPicker } from './PhotoPicker'

// jsdom no implementa <dialog>.showModal ni la reproducción de video.
beforeEach(() => {
  HTMLDialogElement.prototype.showModal = function (this: HTMLDialogElement) {
    this.setAttribute('open', '')
  }
  HTMLDialogElement.prototype.close = function (this: HTMLDialogElement) {
    this.removeAttribute('open')
  }
  vi.spyOn(HTMLMediaElement.prototype, 'play').mockResolvedValue(undefined)
})

function conCamara(getUserMedia: () => Promise<MediaStream>) {
  const espia = vi.fn(getUserMedia)
  vi.stubGlobal('navigator', { ...navigator, mediaDevices: { getUserMedia: espia } })
  return espia
}

function streamFalso() {
  const stop = vi.fn()
  return { stream: { getTracks: () => [{ stop }] } as unknown as MediaStream, stop }
}

function pintar() {
  render(<PhotoPicker value={null} onChange={() => {}} />)
}

describe('PhotoPicker: cámara dentro de la app', () => {
  it('pide el permiso de cámara solo al tocar «Tomar foto»', async () => {
    const { stream, stop } = streamFalso()
    const getUserMedia = conCamara(() => Promise.resolve(stream))
    pintar()
    expect(getUserMedia).not.toHaveBeenCalled()

    await userEvent.click(screen.getByRole('button', { name: 'Tomar foto' }))

    const dialogo = await screen.findByRole('dialog', { name: 'Tomar foto' })
    expect(getUserMedia).toHaveBeenCalledWith(expect.objectContaining({ audio: false }))
    expect(within(dialogo).getByLabelText('Vista de la cámara')).toBeInTheDocument()

    await userEvent.click(within(dialogo).getByRole('button', { name: 'Cancelar' }))
    expect(stop).toHaveBeenCalled() // al cerrar se apaga la cámara
  })

  it('si se niega el permiso, explica cómo activarlo y ofrece la galería', async () => {
    conCamara(() => Promise.reject(new DOMException('negado', 'NotAllowedError')))
    const clic = vi.spyOn(HTMLInputElement.prototype, 'click').mockImplementation(() => {})
    pintar()

    await userEvent.click(screen.getByRole('button', { name: 'Tomar foto' }))

    const dialogo = await screen.findByRole('dialog', { name: 'Tomar foto' })
    expect(await within(dialogo).findByText(/no tiene permiso para usar la cámara/)).toBeInTheDocument()
    await userEvent.click(within(dialogo).getByRole('button', { name: 'Elegir de la galería' }))

    await waitFor(() => expect(dialogo).not.toHaveAttribute('open'))
    expect(clic.mock.contexts.at(-1)).toBe(screen.getByTestId('foto-galeria'))
  })

  it('sin getUserMedia usa la cámara del sistema', async () => {
    vi.stubGlobal('navigator', { ...navigator, mediaDevices: undefined })
    const clic = vi.spyOn(HTMLInputElement.prototype, 'click').mockImplementation(() => {})
    pintar()

    await userEvent.click(screen.getByRole('button', { name: 'Tomar foto' }))

    expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    const input = clic.mock.contexts.at(-1) as HTMLInputElement
    expect(input.getAttribute('capture')).toBe('environment')
  })
})
