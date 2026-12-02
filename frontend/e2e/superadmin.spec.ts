import { request as apiRequest } from '@playwright/test'
import {
  captura,
  cuentaNueva,
  expect,
  IGNORAR_HTTPS,
  PASSWORD,
  revisarAccesibilidad,
  testAdmin,
  testSuper,
} from './fixtures'

/**
 * Fase 10: rol superadmin con catálogo de categorías y gestión de usuarios, y cambio de
 * contraseña propia. El superadmin y el administrador de pruebas los crea global-setup.
 */

const FASE = 'fase-10'

testAdmin.describe('Administrador (sin ser superadmin)', () => {
  testAdmin('no ve Categorías ni Usuarios, ni entrando por la URL', async ({ page }) => {
    await page.goto('/admin-panel')
    const secciones = page.getByRole('navigation', { name: 'Secciones del panel' })
    await expect(secciones.getByRole('link', { name: 'Reportes' })).toBeVisible()
    await expect(secciones.getByRole('link', { name: 'Categorías' })).toHaveCount(0)
    await expect(secciones.getByRole('link', { name: 'Usuarios' })).toHaveCount(0)

    for (const ruta of ['/admin-panel/categorias', '/admin-panel/usuarios', '/admin-panel/usuarios/1']) {
      await page.goto(ruta)
      await expect(page).toHaveURL(/\/admin-panel$/)
    }
    // La barrera real es la API: el 403 a un administrador en /api/admin/usuarios/ y
    // /api/admin/categorias/ lo comprueban las pruebas del backend (AccesosTests). Aquí no se
    // pide un refresh aparte: competiría con el de la app y revocaría la sesión compartida.
  })
})

testSuper.describe('Superadmin', () => {
  testSuper.describe.configure({ timeout: 120_000 })

  testSuper('su portada dice el rol y su panel tiene las cuatro secciones', async ({ page }) => {
    await page.goto('/')
    await expect(page.getByText('Superadministrador', { exact: true })).toBeVisible()
    await page.getByRole('link', { name: /Panel de reportes/ }).click()
    const secciones = page.getByRole('navigation', { name: 'Secciones del panel' })
    for (const nombre of ['Resumen', 'Reportes', 'Categorías', 'Usuarios']) {
      await expect(secciones.getByRole('link', { name: nombre })).toBeVisible()
    }
    // Las pestañas caben sin desbordar la pantalla.
    const caja = await secciones.boundingBox()
    const ancho = page.viewportSize()!.width
    expect(caja!.x + caja!.width).toBeLessThanOrEqual(ancho)
    expect(await revisarAccesibilidad(page)).toEqual([])
  })

  testSuper('crea, desactiva y borra una categoría desde la lista', async ({ page }, info) => {
    const nombre = `Fugas ${info.project.name} ${Date.now() % 100000}`
    await page.goto('/admin-panel/categorias')
    await expect(page.getByRole('heading', { name: /^Categorías/ })).toBeVisible()
    await expect(page.getByRole('listitem').filter({ hasText: 'Alumbrado' })).toBeVisible()
    expect(await revisarAccesibilidad(page)).toEqual([])
    await captura(page, 'categorias', true, FASE)

    // Crear: un diálogo con nombre, icono y orden.
    await page.getByRole('button', { name: 'Nueva categoría' }).click()
    const dialogo = page.getByRole('dialog', { name: 'Nueva categoría' })
    await expect(dialogo).toBeVisible()
    await dialogo.getByRole('button', { name: 'Crear categoría' }).click()
    await expect(dialogo.getByText('Escribe el nombre.')).toBeVisible()
    await dialogo.getByLabel('Nombre').fill(nombre)
    await dialogo.getByRole('radio', { name: 'Agua' }).check()
    expect(await revisarAccesibilidad(page)).toEqual([])
    await captura(page, 'categoria-nueva', false, FASE)
    await dialogo.getByRole('button', { name: 'Crear categoría' }).click()
    await expect(page.getByRole('status').filter({ hasText: `Se creó «${nombre}».` })).toBeVisible()

    const fila = page.getByRole('listitem').filter({ hasText: nombre })
    await expect(fila.getByText('Activa', { exact: true })).toBeVisible()

    // Desactivar pide confirmación; cancelar no cambia nada.
    await fila.getByRole('button', { name: `Desactivar ${nombre}` }).click()
    const confirmar = page.getByRole('dialog', { name: `¿Desactivar «${nombre}»?` })
    await expect(confirmar).toBeVisible()
    await expect(confirmar.getByRole('button', { name: 'Cancelar' })).toBeFocused()
    expect(await revisarAccesibilidad(page)).toEqual([])
    await confirmar.getByRole('button', { name: 'Cancelar' }).click()
    await expect(fila.getByText('Activa', { exact: true })).toBeVisible()

    await fila.getByRole('button', { name: `Desactivar ${nombre}` }).click()
    await confirmar.getByRole('button', { name: 'Desactivar' }).click()
    await expect(fila.getByText('Inactiva', { exact: true })).toBeVisible()
    await expect(fila.getByRole('button', { name: `Activar ${nombre}` })).toBeVisible()

    // Sin reportes se puede borrar (con confirmación).
    await fila.getByRole('button', { name: `Borrar ${nombre}` }).click()
    const borrar = page.getByRole('dialog', { name: `¿Borrar «${nombre}»?` })
    await borrar.getByRole('button', { name: 'Borrar' }).click()
    await expect(page.getByRole('status').filter({ hasText: `Se borró «${nombre}».` })).toBeVisible()
    await expect(page.getByRole('listitem').filter({ hasText: nombre })).toHaveCount(0)
  })

  testSuper('crea un administrador, le cambia el rol y lo desactiva desde la lista', async ({ page }, info) => {
    const sufijo = `${info.project.name}.${Date.now() % 100000}`
    const email = `e2e.nuevo.admin.${sufijo}@ejemplo.mx`
    const nombre = `Nuevo Admin ${sufijo}`
    await page.goto('/admin-panel/usuarios')
    await expect(page.getByRole('heading', { name: /^Usuarios/ })).toBeVisible()

    // Su propia fila: el rol no se puede cambiar.
    await page.getByLabel('Buscar por nombre o email').fill('e2e.super@ejemplo.mx')
    await page.getByRole('button', { name: 'Buscar' }).click()
    const propia = page.getByRole('listitem').filter({ hasText: 'e2e.super@ejemplo.mx' })
    await expect(propia.getByText('Tu cuenta')).toBeVisible()
    await expect(propia.getByLabel(/^Rol de/)).toBeDisabled()
    await expect(propia.getByRole('button', { name: /Desactivar/ })).toHaveCount(0)
    expect(await revisarAccesibilidad(page)).toEqual([])
    await captura(page, 'usuarios', true, FASE)

    // Crear un administrador.
    await page.getByRole('button', { name: 'Nuevo administrador' }).click()
    const dialogo = page.getByRole('dialog', { name: 'Nuevo administrador' })
    await dialogo.getByLabel('Nombre').fill(nombre)
    await dialogo.getByLabel('Email').fill(email)
    await dialogo.getByLabel('Contraseña inicial', { exact: true }).fill('corta')
    await dialogo.getByRole('button', { name: 'Crear administrador' }).click()
    await expect(dialogo.getByText('Usa al menos 10 caracteres.')).toBeVisible()
    await dialogo.getByLabel('Contraseña inicial', { exact: true }).fill('violeta-sol-2026')
    expect(await revisarAccesibilidad(page)).toEqual([])
    await captura(page, 'usuario-nuevo', false, FASE)
    await dialogo.getByRole('button', { name: 'Crear administrador' }).click()
    await expect(page.getByRole('status').filter({ hasText: `Se creó la cuenta de ${nombre}` })).toBeVisible()

    await page.getByLabel('Buscar por nombre o email').fill(email)
    await page.getByRole('button', { name: 'Buscar' }).click()
    const fila = page.getByRole('listitem').filter({ hasText: email })
    const rol = fila.getByLabel(`Rol de ${nombre}`)
    await expect(rol).toHaveValue('administrador')

    // Cambiar el rol desde la lista: pide confirmación; cancelar lo deja como estaba.
    await rol.selectOption('ciudadano')
    const confirmar = page.getByRole('dialog', { name: `¿Cambiar el rol de ${nombre}?` })
    await expect(confirmar).toContainText('Pasa de Administrador a Ciudadano')
    expect(await revisarAccesibilidad(page)).toEqual([])
    await confirmar.getByRole('button', { name: 'Cancelar' }).click()
    await expect(rol).toHaveValue('administrador')

    await rol.selectOption('ciudadano')
    await confirmar.getByRole('button', { name: 'Cambiar a Ciudadano' }).click()
    await expect(page.getByRole('status').filter({ hasText: `${nombre} ahora es Ciudadano.` })).toBeVisible()
    await expect(rol).toHaveValue('ciudadano')

    // Desactivar (con confirmación) y volver a activar.
    await fila.getByRole('button', { name: `Desactivar a ${nombre}` }).click()
    const desactivar = page.getByRole('dialog', { name: `¿Desactivar la cuenta de ${nombre}?` })
    await desactivar.getByRole('button', { name: 'Desactivar cuenta' }).click()
    await expect(fila.getByText('Desactivada', { exact: true })).toBeVisible()
    await fila.getByRole('button', { name: `Activar a ${nombre}` }).click()
    await expect(fila.getByText('Desactivada', { exact: true })).toHaveCount(0)

    // La bitácora del detalle registra todo, en solo lectura.
    await fila.getByRole('link', { name: nombre }).click()
    await expect(page.getByRole('heading', { name: nombre })).toBeVisible()
    const bitacora = page.getByRole('list').filter({ hasText: 'Cuenta creada' })
    await expect(bitacora.getByRole('listitem')).toHaveCount(4)
    await expect(bitacora).toContainText('Rol: Administrador → Ciudadano')
    expect(await revisarAccesibilidad(page)).toEqual([])
    await captura(page, 'usuario-bitacora', true, FASE)
  })
})

testSuper.describe('Cambio de contraseña', () => {
  testSuper.describe.configure({ timeout: 150_000 })

  testSuper('cambia la contraseña y cierra la sesión de los otros dispositivos', async ({ browser, baseURL }) => {
    const { context, page, email } = await cuentaNueva(browser, baseURL!)

    // Otro dispositivo con la misma cuenta.
    const api = await apiRequest.newContext({ baseURL, ignoreHTTPSErrors: IGNORAR_HTTPS })
    const login = await api.post('/api/auth/login/', { data: { email, password: PASSWORD } })
    expect(login.status()).toBe(200)
    const otro = await browser.newContext({
      baseURL,
      ignoreHTTPSErrors: IGNORAR_HTTPS,
      storageState: await api.storageState(),
    })
    await api.dispose()
    const otraPagina = await otro.newPage()
    await otraPagina.goto('/')
    await expect(otraPagina.getByRole('heading', { name: /^Hola,/ })).toBeVisible()

    await page.goto('/')
    await page.getByRole('link', { name: 'Cambiar contraseña' }).click()
    await expect(page.getByRole('heading', { name: 'Cambiar contraseña', level: 1 })).toBeVisible()
    await expect(page.getByText(/se cerrará tu sesión en tus otros dispositivos/)).toBeVisible()
    expect(await revisarAccesibilidad(page)).toEqual([])
    await captura(page, 'contrasena', false, FASE)

    await page.getByLabel('Contraseña actual', { exact: true }).fill('no-es-esta-123')
    await page.getByLabel('Contraseña nueva', { exact: true }).fill('tulipan-rojo-2027')
    await page.getByRole('button', { name: 'Cambiar contraseña' }).click()
    await expect(page.getByText('La contraseña actual no es correcta.')).toBeVisible()

    await page.getByLabel('Contraseña actual', { exact: true }).fill(PASSWORD)
    await page.getByRole('button', { name: 'Cambiar contraseña' }).click()
    await expect(page.getByRole('status').filter({ hasText: 'Contraseña cambiada' })).toBeVisible()
    expect(await revisarAccesibilidad(page)).toEqual([])

    // Esta sesión sigue; la del otro dispositivo se cerró.
    await page.goto('/')
    await expect(page.getByRole('heading', { name: /^Hola,/ })).toBeVisible()
    await otraPagina.reload()
    await expect(otraPagina).toHaveURL(/\/entrar/)

    await otro.close()
    await context.close()
  })
})
