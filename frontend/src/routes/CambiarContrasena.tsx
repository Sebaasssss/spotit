import { useState } from 'react'
import { ApiError, NetworkError } from '../api/client'
import { cambiarContrasena } from '../auth/session'
import { FormAlert, PasswordField, Requirements, SubmitButton } from '../components/form/fields'
import { useForm } from '../components/form/useForm'
import { CheckIcon, CloudOffIcon } from '../components/Icons'
import { PageHeader } from '../components/PageHeader'
import { useOnline } from '../lib/useOnline'
import { passwordChecks, validateLoginPassword, validateNewPassword } from '../lib/validation'

/**
 * Cambio de contraseña propia (cualquier rol). Pide la actual y la nueva con las reglas del
 * registro. Al cambiarla, el servidor cierra las sesiones de los demás dispositivos; esta sigue.
 */
export function CambiarContrasena() {
  const online = useOnline()
  const [pendiente, setPendiente] = useState(false)
  const [errorGeneral, setErrorGeneral] = useState<string | null>(null)
  const [listo, setListo] = useState(false)

  const form = useForm(
    { actual: '', nueva: '' },
    {
      actual: (v) => (validateLoginPassword(v) ? 'Escribe tu contraseña actual.' : null),
      nueva: validateNewPassword,
    },
  )

  const enviar = form.handleSubmit(async () => {
    if (form.values.nueva === form.values.actual) {
      form.setError('nueva', 'La contraseña nueva debe ser distinta de la actual.')
      return
    }
    setPendiente(true)
    setErrorGeneral(null)
    try {
      await cambiarContrasena(form.values.actual, form.values.nueva)
      setListo(true)
    } catch (error) {
      if (error instanceof ApiError && form.applyServerErrors(error.fieldErrors)) return
      setErrorGeneral(
        error instanceof ApiError || error instanceof NetworkError
          ? error.message
          : 'Algo salió mal. Inténtalo de nuevo.',
      )
    } finally {
      setPendiente(false)
    }
  })

  return (
    <div className="page">
      <PageHeader title="Cambiar contraseña" back={{ to: '/', label: 'Inicio' }} />
      <main className="page__main">
        {listo ? (
          <div className="contrasena-lista" role="status">
            <p className="contrasena-lista__titulo">
              <CheckIcon size={22} /> Contraseña cambiada
            </p>
            <p>Cerramos tu sesión en tus otros dispositivos. Aquí sigues dentro.</p>
          </div>
        ) : (
          <form className="form" onSubmit={enviar} noValidate>
            <FormAlert tone="info">
              Al cambiarla se cerrará tu sesión en tus otros dispositivos (por ejemplo, otro teléfono o la
              computadora). En este sigues dentro.
            </FormAlert>
            {!online && (
              <FormAlert tone="info" icon={<CloudOffIcon size={20} />}>
                Estás sin conexión. Necesitas internet para cambiar tu contraseña.
              </FormAlert>
            )}
            {errorGeneral && online && <FormAlert>{errorGeneral}</FormAlert>}
            <PasswordField
              label="Contraseña actual"
              autoComplete="current-password"
              required
              {...form.field('actual')}
            />
            <PasswordField
              label="Contraseña nueva"
              autoComplete="new-password"
              required
              hint={<Requirements items={passwordChecks(form.values.nueva)} />}
              {...form.field('nueva')}
            />
            <SubmitButton pending={pendiente} pendingLabel="Guardando…">
              Cambiar contraseña
            </SubmitButton>
          </form>
        )}
      </main>
    </div>
  )
}
