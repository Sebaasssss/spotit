"""Gestión de usuarios por el superadmin: accesos, lista, alta de administradores, roles,
activar y desactivar, reglas (uno mismo, último superadmin) y bitácora de solo lectura."""

import threading

from django.core.cache import cache
from django.db import connections
from django.test import TransactionTestCase
from rest_framework.test import APIClient, APITestCase
from rest_framework_simplejwt.token_blacklist.models import OutstandingToken

from accounts.models import AccionUsuario, BitacoraSoloLectura, EventoUsuario, Rol, User
from accounts.sesiones import refresh_para
from avisos.models import SuscripcionPush

PASSWORD = "girasol-azul-2026"
LISTA = "/api/admin/usuarios/"


def detalle(pk):
    return f"{LISTA}{pk}/"


class GestionTestCase(APITestCase):
    def setUp(self):
        cache.clear()
        self.super = User.objects.create_superuser(
            "super@ejemplo.mx", PASSWORD, nombre="Sara Super"
        )
        self.admin = User.objects.create_user(
            "admin@ejemplo.mx", PASSWORD, nombre="Alma Admin", rol=Rol.ADMINISTRADOR
        )
        self.ana = User.objects.create_user("ana@ejemplo.mx", PASSWORD, nombre="Ana López")

    def como(self, user):
        self.client.force_authenticate(user)

    def post(self, url, datos, user=None):
        self.como(user or self.super)
        return self.client.post(url, datos, format="json")

    def rol(self, objetivo, rol, user=None):
        return self.post(f"{detalle(objetivo.pk)}rol/", {"rol": rol}, user)

    def activo(self, objetivo, activo, user=None):
        return self.post(f"{detalle(objetivo.pk)}activo/", {"activo": activo}, user)


class AccesosTests(GestionTestCase):
    """Sin sesión 401; ciudadano y administrador 403; solo el superadmin entra."""

    def peticiones(self):
        pk = self.ana.pk
        return [
            ("get", LISTA, None),
            ("get", detalle(pk), None),
            ("post", LISTA, {"email": "x@ejemplo.mx", "nombre": "X", "password": "una-larga-1234"}),
            ("post", f"{detalle(pk)}rol/", {"rol": "administrador"}),
            ("post", f"{detalle(pk)}activo/", {"activo": False}),
        ]

    def hacer(self, metodo, url, datos):
        return getattr(self.client, metodo)(url, datos, format="json")

    def test_sin_sesion_401(self):
        self.client.force_authenticate(None)
        for metodo, url, datos in self.peticiones():
            with self.subTest(url=url, metodo=metodo):
                self.assertEqual(self.hacer(metodo, url, datos).status_code, 401)

    def test_ciudadano_y_administrador_403(self):
        for user in (self.ana, self.admin):
            self.como(user)
            for metodo, url, datos in self.peticiones():
                with self.subTest(user=user.rol, url=url, metodo=metodo):
                    self.assertEqual(self.hacer(metodo, url, datos).status_code, 403)
        # Nada cambió.
        self.ana.refresh_from_db()
        self.assertEqual(self.ana.rol, Rol.CIUDADANO)
        self.assertTrue(self.ana.is_active)
        self.assertFalse(User.objects.filter(email="x@ejemplo.mx").exists())

    def test_cuenta_desactivada_pierde_el_acceso(self):
        otro = User.objects.create_user("s2@ejemplo.mx", PASSWORD, nombre="Sol", rol=Rol.SUPERADMIN)
        access = str(refresh_para(otro).access_token)
        otro.is_active = False
        otro.save()
        cliente = APIClient()
        cliente.credentials(HTTP_AUTHORIZATION=f"Bearer {access}")
        self.assertEqual(cliente.get(LISTA).status_code, 401)

    def test_superadmin_tambien_entra_al_panel_de_reportes(self):
        self.como(self.super)
        self.assertEqual(self.client.get("/api/admin/reportes/").status_code, 200)
        self.assertEqual(self.client.get("/api/admin/resumen/").status_code, 200)


class ListaTests(GestionTestCase):
    def test_lista_con_filtros(self):
        self.como(self.super)
        todos = self.client.get(LISTA).json()["results"]
        self.assertEqual({u["email"] for u in todos}, {u.email for u in User.objects.all()})
        yo = next(u for u in todos if u["email"] == "super@ejemplo.mx")
        self.assertTrue(yo["es_tu_cuenta"])
        self.assertNotIn("password", yo)

        def emails(**params):
            return [u["email"] for u in self.client.get(LISTA, params).json()["results"]]

        self.assertEqual(emails(q="ANA"), ["ana@ejemplo.mx"])
        self.assertEqual(emails(q="alma"), ["admin@ejemplo.mx"])
        self.assertEqual(emails(rol="administrador"), ["admin@ejemplo.mx"])
        self.ana.is_active = False
        self.ana.save()
        self.assertEqual(emails(activo="no"), ["ana@ejemplo.mx"])
        self.assertNotIn("ana@ejemplo.mx", emails(activo="si"))

    def test_filtros_invalidos(self):
        self.como(self.super)
        self.assertEqual(self.client.get(LISTA, {"rol": "rey"}).status_code, 400)
        self.assertEqual(self.client.get(LISTA, {"activo": "quizas"}).status_code, 400)
        self.assertEqual(self.client.get(LISTA, {"q": "x" * 101}).status_code, 400)

    def test_detalle_con_bitacora(self):
        self.rol(self.ana, "administrador")
        self.como(self.super)
        body = self.client.get(detalle(self.ana.pk)).json()

        self.assertEqual(body["rol"], "administrador")
        [evento] = body["eventos"]
        self.assertEqual(evento["accion"], "rol")
        self.assertEqual((evento["antes"], evento["despues"]), ("ciudadano", "administrador"))
        self.assertEqual(evento["actor"], "Sara Super")


class CrearAdministradorTests(GestionTestCase):
    def crear(self, **extra):
        datos = {
            "email": "Nuevo@Ejemplo.MX",
            "nombre": "Nora Nueva",
            "password": "violeta-sol-2026",
        }
        datos.update(extra)
        return self.post(LISTA, datos)

    def test_crea_un_administrador_con_su_evento(self):
        response = self.crear()

        self.assertEqual(response.status_code, 201, response.content)
        self.assertEqual(response.json()["rol"], "administrador")
        nuevo = User.objects.get(email="nuevo@ejemplo.mx")
        self.assertEqual(nuevo.rol, Rol.ADMINISTRADOR)
        self.assertFalse(nuevo.is_staff)
        self.assertTrue(nuevo.check_password("violeta-sol-2026"))
        evento = EventoUsuario.objects.get(usuario=nuevo)
        self.assertEqual((evento.accion, evento.actor), (AccionUsuario.CREADO, self.super))

    def test_no_se_puede_elegir_otro_rol_al_crear(self):
        self.crear(rol="superadmin")
        self.assertEqual(User.objects.get(email="nuevo@ejemplo.mx").rol, Rol.ADMINISTRADOR)

    def test_validaciones(self):
        casos = [
            ({"email": "ANA@ejemplo.mx"}, "email"),  # ya existe, sin importar mayúsculas
            ({"email": "no-es-email"}, "email"),
            ({"nombre": "N"}, "nombre"),
            ({"password": "corta"}, "password"),
            ({"password": "1234567890123"}, "password"),  # solo números
            ({"password": "password123"}, "password"),  # común
        ]
        for extra, campo in casos:
            with self.subTest(extra=extra):
                response = self.crear(**extra)
                self.assertEqual(response.status_code, 400)
                self.assertIn(campo, response.json())
        self.assertFalse(User.objects.filter(email="nuevo@ejemplo.mx").exists())


class RolTests(GestionTestCase):
    def test_cambia_el_rol_y_lo_registra(self):
        response = self.rol(self.ana, "administrador")

        self.assertEqual(response.status_code, 200, response.content)
        self.ana.refresh_from_db()
        self.assertEqual(self.ana.rol, Rol.ADMINISTRADOR)
        self.assertEqual(EventoUsuario.objects.filter(usuario=self.ana).count(), 1)
        # El nuevo administrador ya entra al panel en su siguiente petición.
        self.como(self.ana)
        self.assertEqual(self.client.get("/api/admin/reportes/").status_code, 200)

    def test_promover_a_superadmin_da_el_admin_de_django(self):
        self.rol(self.admin, "superadmin")
        self.admin.refresh_from_db()
        self.assertTrue(self.admin.is_staff)
        self.rol(self.admin, "ciudadano")
        self.admin.refresh_from_db()
        self.assertFalse(self.admin.is_staff)

    def test_mismo_rol_no_deja_evento(self):
        self.assertEqual(self.rol(self.ana, "ciudadano").status_code, 200)
        self.assertFalse(EventoUsuario.objects.exists())

    def test_rol_invalido(self):
        self.assertEqual(self.rol(self.ana, "rey").status_code, 400)

    def test_no_puede_cambiar_su_propio_rol(self):
        otro = User.objects.create_user("s2@ejemplo.mx", PASSWORD, nombre="Sol", rol=Rol.SUPERADMIN)
        response = self.rol(self.super, "administrador")

        self.assertEqual(response.status_code, 400)
        self.assertIn("propio rol", response.json()["detail"])
        self.super.refresh_from_db()
        self.assertEqual(self.super.rol, Rol.SUPERADMIN)
        self.assertTrue(otro.is_active)

    def test_superadmin_degradado_pierde_los_permisos(self):
        sol = User.objects.create_user("s2@ejemplo.mx", PASSWORD, nombre="Sol", rol=Rol.SUPERADMIN)
        self.assertEqual(self.rol(sol, "administrador").status_code, 200)
        # Sol, ya administradora, no puede gestionar a nadie desde su siguiente petición.
        self.assertEqual(self.rol(self.super, "ciudadano", user=sol).status_code, 403)
        self.assertEqual(self.activo(self.ana, False, user=sol).status_code, 403)

    def test_nunca_queda_sin_superadmin_activo(self):
        """El único superadmin no puede degradarse ni desactivarse (sería él mismo), y nadie
        más puede hacerlo porque solo un superadmin activo gestiona usuarios."""
        self.assertEqual(self.rol(self.super, "administrador").status_code, 400)
        self.assertEqual(self.activo(self.super, False).status_code, 400)
        self.assertEqual(User.objects.filter(rol=Rol.SUPERADMIN, is_active=True).count(), 1)

    def test_inexistente(self):
        self.assertEqual(self.post(f"{detalle(99999)}rol/", {"rol": "ciudadano"}).status_code, 404)


class ActivoTests(GestionTestCase):
    def test_desactivar_cierra_sesiones_y_quita_avisos(self):
        refresh = refresh_para(self.ana)
        access = str(refresh.access_token)
        SuscripcionPush.objects.create(
            usuario=self.ana, endpoint="https://push.example/1", p256dh="k", auth="a"
        )

        response = self.activo(self.ana, False)

        self.assertEqual(response.status_code, 200, response.content)
        self.assertFalse(response.json()["activo"])
        self.ana.refresh_from_db()
        self.assertFalse(self.ana.is_active)
        self.assertFalse(SuscripcionPush.objects.filter(usuario=self.ana).exists())
        self.assertFalse(
            OutstandingToken.objects.filter(user=self.ana, blacklistedtoken__isnull=True).exists()
        )
        # El access que ya tenía deja de servir en ese momento.
        cliente = APIClient()
        cliente.credentials(HTTP_AUTHORIZATION=f"Bearer {access}")
        self.assertEqual(cliente.get("/api/me/").status_code, 401)
        # Y no puede volver a entrar.
        login = APIClient().post(
            "/api/auth/login/", {"email": "ana@ejemplo.mx", "password": PASSWORD}, format="json"
        )
        self.assertEqual(login.status_code, 401)

    def test_reactivar_y_bitacora(self):
        self.activo(self.ana, False)
        self.assertEqual(self.activo(self.ana, True).status_code, 200)
        acciones = list(
            EventoUsuario.objects.filter(usuario=self.ana)
            .order_by("id")
            .values_list("accion", flat=True)
        )
        self.assertEqual(acciones, [AccionUsuario.DESACTIVADO, AccionUsuario.ACTIVADO])

    def test_no_puede_desactivarse_a_si_mismo(self):
        response = self.activo(self.super, False)
        self.assertEqual(response.status_code, 400)
        self.super.refresh_from_db()
        self.assertTrue(self.super.is_active)

    def test_sus_reportes_se_conservan(self):
        from reports.models import Categoria, Reporte

        reporte = Reporte.objects.create(
            autor=self.ana,
            categoria=Categoria.objects.first(),
            descripcion="Bache profundo frente a la biblioteca.",
            foto="reportes/x.jpg",
            miniatura="reportes/min-x.jpg",
            latitud="18.85",
            longitud="-99.2",
        )
        self.activo(self.ana, False)
        self.assertTrue(Reporte.objects.filter(pk=reporte.pk).exists())


class BitacoraSoloLecturaTests(GestionTestCase):
    def test_no_se_edita_ni_se_borra(self):
        self.rol(self.ana, "administrador")
        evento = EventoUsuario.objects.get()

        evento.despues = "superadmin"
        with self.assertRaises(BitacoraSoloLectura):
            evento.save()
        with self.assertRaises(BitacoraSoloLectura):
            evento.delete()
        evento.refresh_from_db()
        self.assertEqual(evento.despues, "administrador")

    def test_la_api_no_tiene_metodos_de_escritura(self):
        self.como(self.super)
        url = detalle(self.ana.pk)
        self.assertEqual(self.client.delete(url).status_code, 405)
        self.assertEqual(
            self.client.patch(url, {"rol": "superadmin"}, format="json").status_code, 405
        )
        self.assertEqual(self.client.put(url, {}, format="json").status_code, 405)

    def test_el_admin_de_django_no_permite_cambiarla(self):
        self.client.force_login(self.super)
        self.rol(self.ana, "administrador")
        evento = EventoUsuario.objects.get()
        base = "/admin/accounts/eventousuario/"
        self.assertEqual(self.client.get(f"{base}add/").status_code, 403)
        self.assertEqual(self.client.get(f"{base}{evento.pk}/delete/").status_code, 403)
        respuesta = self.client.post(f"{base}{evento.pk}/change/", {"despues": "x"})
        self.assertIn(respuesta.status_code, (403, 200))
        evento.refresh_from_db()
        self.assertEqual(evento.despues, "administrador")

    def test_el_admin_de_django_no_cambia_rol_ni_activo(self):
        self.client.force_login(self.super)
        url = f"/admin/accounts/user/{self.ana.pk}/change/"
        self.client.post(
            url,
            {
                "email": "ana@ejemplo.mx",
                "nombre": "Ana López",
                "rol": "superadmin",
                "is_active": "",
            },
        )
        self.ana.refresh_from_db()
        self.assertEqual(self.ana.rol, Rol.CIUDADANO)
        self.assertTrue(self.ana.is_active)
        self.assertEqual(self.client.get("/admin/accounts/user/add/").status_code, 403)

    def test_solo_el_superadmin_entra_al_admin_de_django(self):
        self.client.force_login(self.admin)
        self.assertEqual(self.client.get("/admin/").status_code, 302)  # al login del admin


class SimultaneosTests(TransactionTestCase):
    """Dos superadmins se degradan el uno al otro a la vez: nunca se quedan sin ninguno."""

    serialized_rollback = True

    def setUp(self):
        cache.clear()
        self.a = User.objects.create_user("a@ejemplo.mx", PASSWORD, nombre="A", rol=Rol.SUPERADMIN)
        self.b = User.objects.create_user("b@ejemplo.mx", PASSWORD, nombre="B", rol=Rol.SUPERADMIN)

    def correr(self, peticiones):
        barrera = threading.Barrier(len(peticiones))
        estados, errores = [], []

        def correr(actor, url, datos):
            try:
                client = APIClient()
                client.force_authenticate(actor)
                barrera.wait(timeout=10)
                estados.append(client.post(url, datos, format="json").status_code)
            except Exception as exc:  # noqa: BLE001 — se reporta abajo
                errores.append(exc)
            finally:
                connections.close_all()

        hilos = [threading.Thread(target=correr, args=p) for p in peticiones]
        for hilo in hilos:
            hilo.start()
        for hilo in hilos:
            hilo.join(timeout=30)
        self.assertEqual(errores, [])
        return sorted(estados)

    def test_degradarse_mutuamente(self):
        for _ in range(3):
            User.objects.filter(pk__in=[self.a.pk, self.b.pk]).update(
                rol=Rol.SUPERADMIN, is_staff=True, is_superuser=True, is_active=True
            )
            estados = self.correr(
                [
                    (self.a, f"{detalle(self.b.pk)}rol/", {"rol": "administrador"}),
                    (self.b, f"{detalle(self.a.pk)}rol/", {"rol": "administrador"}),
                ]
            )
            self.assertEqual(estados, [200, 403])
            self.assertEqual(User.objects.filter(rol=Rol.SUPERADMIN, is_active=True).count(), 1)

    def test_desactivarse_mutuamente(self):
        estados = self.correr(
            [
                (self.a, f"{detalle(self.b.pk)}activo/", {"activo": False}),
                (self.b, f"{detalle(self.a.pk)}activo/", {"activo": False}),
            ]
        )
        self.assertEqual(estados, [200, 403])
        self.assertEqual(User.objects.filter(rol=Rol.SUPERADMIN, is_active=True).count(), 1)
