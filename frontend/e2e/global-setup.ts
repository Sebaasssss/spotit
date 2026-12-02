import { request, type APIRequestContext, type FullConfig } from '@playwright/test'
import { execFileSync } from 'node:child_process'
import { randomBytes } from 'node:crypto'
import fs from 'node:fs'
import {
  ADMIN_EMAIL,
  estadoAdminPath,
  estadoPath,
  estadoSuperPath,
  IGNORAR_HTTPS,
  PASSWORD,
  SUPER_EMAIL,
} from './fixtures'

/**
 * Cuentas de administrador y superadmin para las pruebas del panel. Solo se crean desde el
 * servidor (manage.py dentro del contenedor), nunca por la API. La contraseña es aleatoria en
 * cada corrida y no se guarda: solo queda la sesión en e2e/.auth/ (ignorado por git).
 */
function prepararCuenta(email: string, nombre: string, rol: 'ADMINISTRADOR' | 'SUPERADMIN'): string {
  const password = randomBytes(18).toString('base64url')
  const script = [
    'from accounts.models import Rol, User',
    `u = User.objects.filter(email=${JSON.stringify(email)}).first()`,
    `u = u or User.objects.create_user(${JSON.stringify(email)}, "x", nombre=${JSON.stringify(nombre)})`,
    `u.rol = Rol.${rol}`,
    'u.is_active = True',
    `u.set_password(${JSON.stringify(password)})`,
    'u.save()',
  ].join('\n')
  execFileSync('docker', ['compose', 'exec', '-T', 'backend', 'python', 'manage.py', 'shell'], {
    cwd: '..',
    input: script,
    stdio: ['pipe', 'ignore', 'inherit'],
  })
  return password
}

/**
 * POST con reintento si el límite de intentos de login/registro responde 429 (10 por minuto
 * por IP): el setup entra con varias cuentas y dos corridas seguidas lo pueden alcanzar.
 */
async function postConEspera(api: APIRequestContext, url: string, data: unknown) {
  let res = await api.post(url, { data })
  for (let intento = 0; res.status() === 429 && intento < 5; intento++) {
    const espera = Number(res.headers()['retry-after'] ?? '10')
    await new Promise((r) => setTimeout(r, (espera + 1) * 1000))
    res = await api.post(url, { data })
  }
  return res
}

/** Un ciudadano nuevo por proyecto; su sesión (cookie de refresh) queda en e2e/.auth/. */
export default async function globalSetup(config: FullConfig) {
  fs.mkdirSync('e2e/.auth', { recursive: true })
  for (const project of config.projects) {
    const baseURL = project.use.baseURL!
    const api = await request.newContext({ baseURL, ignoreHTTPSErrors: IGNORAR_HTTPS })
    const salud = await api.get('/api/health/')
    if (!salud.ok()) {
      throw new Error(`El backend no responde en ${baseURL}. Levanta el compose antes de las pruebas.`)
    }
    const email = `e2e.${project.name}.${Date.now()}@ejemplo.mx`
    const res = await postConEspera(api, '/api/auth/register/', {
      email,
      nombre: `Prueba ${project.name}`,
      password: PASSWORD,
    })
    if (res.status() !== 201) {
      throw new Error(`No se pudo registrar el usuario de prueba: ${res.status()} ${await res.text()}`)
    }
    await api.storageState({ path: estadoPath(project.name) })
    await api.dispose()
  }

  const cuentas = [
    { email: ADMIN_EMAIL, password: prepararCuenta(ADMIN_EMAIL, 'Admin Pruebas', 'ADMINISTRADOR'), ruta: estadoAdminPath },
    { email: SUPER_EMAIL, password: prepararCuenta(SUPER_EMAIL, 'Super Pruebas', 'SUPERADMIN'), ruta: estadoSuperPath },
  ]
  for (const cuenta of cuentas) {
    for (const project of config.projects) {
      const api = await request.newContext({ baseURL: project.use.baseURL!, ignoreHTTPSErrors: IGNORAR_HTTPS })
      const res = await postConEspera(api, '/api/auth/login/', {
        email: cuenta.email,
        password: cuenta.password,
      })
      if (res.status() !== 200) {
        throw new Error(`No se pudo entrar como ${cuenta.email}: ${res.status()} ${await res.text()}`)
      }
      await api.storageState({ path: cuenta.ruta(project.name) })
      await api.dispose()
    }
  }
}
