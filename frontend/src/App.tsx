import { createBrowserRouter, Navigate, RouterProvider } from 'react-router'
import { AuthProvider } from './auth/AuthContext'
import { PublicOnly, RequireAdmin, RequireAuth, RequireSuperadmin, Splash } from './auth/guards'
import { ColaGlobal } from './components/offline/ColaGlobal'
import { UpdatePrompt } from './components/UpdatePrompt'
import { Home } from './routes/Home'
import { Login } from './routes/Login'
import { MyReports } from './routes/MyReports'
import { Register } from './routes/Register'

const router = createBrowserRouter([
  {
    element: <PublicOnly />,
    children: [
      { path: '/entrar', element: <Login /> },
      { path: '/registro', element: <Register /> },
    ],
  },
  {
    element: <RequireAuth />,
    children: [
      { path: '/', element: <Home /> },
      { path: '/reportes', element: <MyReports /> },
      {
        path: '/cuenta/contrasena',
        lazy: async () => ({ Component: (await import('./routes/CambiarContrasena')).CambiarContrasena }),
        HydrateFallback: Splash,
      },
      // Las pantallas con mapa (Leaflet) se cargan aparte para que el inicio siga ligero.
      {
        path: '/reportes/nuevo',
        lazy: async () => ({ Component: (await import('./routes/NewReport')).NewReport }),
        HydrateFallback: Splash,
      },
      {
        path: '/mapa',
        lazy: async () => ({ Component: (await import('./routes/MapPage')).MapPage }),
        HydrateFallback: Splash,
      },
      {
        path: '/reportes/:id',
        lazy: async () => ({ Component: (await import('./routes/ReportDetail')).ReportDetail }),
        HydrateFallback: Splash,
      },
      // Panel de administración: solo administradores (un ciudadano vuelve a Inicio).
      {
        element: <RequireAdmin />,
        children: [
          {
            path: '/admin-panel',
            lazy: async () => ({ Component: (await import('./routes/admin/AdminPanel')).AdminPanel }),
            HydrateFallback: Splash,
            children: [
              {
                index: true,
                lazy: async () => ({
                  Component: (await import('./routes/admin/AdminPanel')).AdminResumen,
                }),
              },
              {
                path: 'reportes',
                lazy: async () => ({
                  Component: (await import('./routes/admin/AdminReportes')).AdminReportes,
                }),
              },
              {
                path: 'reportes/:id',
                lazy: async () => ({
                  Component: (await import('./routes/admin/AdminReporte')).AdminReporte,
                }),
              },
              // Catálogo y usuarios: solo superadmin (un administrador vuelve al panel).
              {
                element: <RequireSuperadmin />,
                children: [
                  {
                    path: 'categorias',
                    lazy: async () => ({
                      Component: (await import('./routes/admin/AdminCategorias')).AdminCategorias,
                    }),
                  },
                  {
                    path: 'usuarios',
                    lazy: async () => ({
                      Component: (await import('./routes/admin/AdminUsuarios')).AdminUsuarios,
                    }),
                  },
                  {
                    path: 'usuarios/:id',
                    lazy: async () => ({
                      Component: (await import('./routes/admin/AdminUsuario')).AdminUsuario,
                    }),
                  },
                ],
              },
            ],
          },
        ],
      },
    ],
  },
  // Guía de instalación: con o sin sesión (en iPhone es requisito para los avisos).
  {
    path: '/instalar',
    lazy: async () => ({ Component: (await import('./routes/Instalar')).Instalar }),
    HydrateFallback: Splash,
  },
  { path: '*', element: <Navigate to="/" replace /> },
])

export default function App() {
  return (
    <AuthProvider>
      <RouterProvider router={router} />
      <ColaGlobal />
      <UpdatePrompt />
    </AuthProvider>
  )
}
