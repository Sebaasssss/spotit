"""Catálogo de categorías del superadmin y reportes con una categoría desactivada."""

from datetime import timedelta

from django.utils import timezone

from accounts.models import Rol, User
from reports import iconos
from reports.models import Categoria, Reporte, slug_unico

from .utils import PASSWORD, ReportesTestCase

LISTA = "/api/admin/categorias/"


def detalle(pk):
    return f"{LISTA}{pk}/"


class CategoriasTestCase(ReportesTestCase):
    def setUp(self):
        super().setUp()
        self.administrador = User.objects.create_user(
            "alma@ejemplo.mx", PASSWORD, nombre="Alma", rol=Rol.ADMINISTRADOR
        )

    def crear_categoria(self, user=None, **datos):
        self.como(user or self.admin)  # self.admin es superadmin (createsuperuser)
        return self.client.post(LISTA, {"icono": "otro", **datos}, format="json")


class AccesosTests(CategoriasTestCase):
    def test_solo_el_superadmin(self):
        pk = self.bache.pk
        peticiones = [
            ("get", LISTA, None),
            ("get", f"{LISTA}iconos/", None),
            ("post", LISTA, {"nombre": "Nueva", "icono": "otro"}),
            ("patch", detalle(pk), {"activa": False}),
            ("delete", detalle(pk), None),
        ]
        for user, esperado in ((None, 401), (self.ana, 403), (self.administrador, 403)):
            self.client.force_authenticate(user)
            for metodo, url, datos in peticiones:
                with self.subTest(user=getattr(user, "rol", None), metodo=metodo, url=url):
                    respuesta = getattr(self.client, metodo)(url, datos, format="json")
                    self.assertEqual(respuesta.status_code, esperado)
        self.bache.refresh_from_db()
        self.assertTrue(self.bache.activa)
        self.assertFalse(Categoria.objects.filter(nombre="Nueva").exists())

    def test_superadmin_lista_todas_con_su_conteo(self):
        self.reporte(self.ana)
        self.alumbrado.activa = False
        self.alumbrado.save()
        self.como(self.admin)

        datos = {c["slug"]: c for c in self.client.get(LISTA).json()}

        self.assertEqual(len(datos), Categoria.objects.count())
        self.assertEqual(datos["baches-y-pavimento"]["num_reportes"], 1)
        self.assertFalse(datos["alumbrado"]["activa"])


class CrearTests(CategoriasTestCase):
    def test_crea_con_slug_sin_acentos_y_sin_choques(self):
        bano = self.crear_categoria(nombre="Baño", icono="edificio")
        self.assertEqual(bano.status_code, 201, bano.content)
        self.assertEqual(bano.json()["slug"], "bano")
        self.assertEqual(bano.json()["num_reportes"], 0)

        sin_acento = self.crear_categoria(nombre="Bano")
        self.assertEqual(sin_acento.status_code, 201, sin_acento.content)
        self.assertEqual(sin_acento.json()["slug"], "bano-2")
        self.assertEqual(
            self.crear_categoria(nombre="BAÑO").status_code, 400
        )  # repetido, sin importar mayúsculas
        self.assertEqual(self.crear_categoria(nombre="Baño ").status_code, 400)

    def test_slug_unico_casos_limite(self):
        self.assertEqual(slug_unico("Señalización y mobiliario"), "senalizacion-y-mobiliario-2")
        self.assertEqual(slug_unico("¡¿?!"), "categoria")
        largo = slug_unico("x" * 200)
        self.assertLessEqual(len(largo), 40)

    def test_validaciones(self):
        casos = [
            ({"nombre": "Fugas", "icono": "unicornio"}, "icono"),
            ({"nombre": "F", "icono": "agua"}, "nombre"),
            ({"nombre": "Alumbrado", "icono": "agua"}, "nombre"),
            ({"nombre": "Fugas", "icono": "agua", "orden": -1}, "orden"),
        ]
        for datos, campo in casos:
            with self.subTest(datos=datos):
                respuesta = self.crear_categoria(**datos)
                self.assertEqual(respuesta.status_code, 400)
                self.assertIn(campo, respuesta.json())

    def test_el_slug_no_se_elige_ni_se_cambia(self):
        creada = self.crear_categoria(nombre="Fugas", slug="otra-cosa").json()
        self.assertEqual(creada["slug"], "fugas")

        respuesta = self.client.patch(
            detalle(creada["id"]), {"nombre": "Fugas de agua", "slug": "x"}, format="json"
        )
        self.assertEqual(respuesta.status_code, 200)
        self.assertEqual(respuesta.json()["nombre"], "Fugas de agua")
        self.assertEqual(respuesta.json()["slug"], "fugas")

    def test_iconos_disponibles(self):
        self.como(self.admin)
        respuesta = self.client.get(f"{LISTA}iconos/").json()
        self.assertEqual({i["clave"] for i in respuesta}, iconos.claves())
        self.assertIn("otro", iconos.claves())
        # Las categorías iniciales usan iconos de la lista.
        self.assertTrue(set(Categoria.objects.values_list("icono", flat=True)) <= iconos.claves())


class DesactivarYBorrarTests(CategoriasTestCase):
    def test_desactivar_la_oculta_del_formulario(self):
        self.como(self.admin)
        respuesta = self.client.patch(detalle(self.alumbrado.pk), {"activa": False}, format="json")

        self.assertEqual(respuesta.status_code, 200)
        self.alumbrado.refresh_from_db()
        self.assertIsNotNone(self.alumbrado.desactivada_en)
        self.como(self.ana)
        slugs = [c["slug"] for c in self.client.get("/api/categorias/").json()]
        self.assertNotIn("alumbrado", slugs)
        # Reactivarla borra la fecha.
        self.como(self.admin)
        self.client.patch(detalle(self.alumbrado.pk), {"activa": True}, format="json")
        self.alumbrado.refresh_from_db()
        self.assertIsNone(self.alumbrado.desactivada_en)

    def test_borrar_sin_reportes(self):
        nueva = self.crear_categoria(nombre="Fugas").json()
        self.assertEqual(self.client.delete(detalle(nueva["id"])).status_code, 204)
        self.assertFalse(Categoria.objects.filter(pk=nueva["id"]).exists())

    def test_con_reportes_no_se_borra(self):
        self.reporte(self.ana)
        self.como(self.admin)

        respuesta = self.client.delete(detalle(self.bache.pk))

        self.assertEqual(respuesta.status_code, 409)
        self.assertIn("Desactívala", respuesta.json()["detail"])
        self.assertTrue(Categoria.objects.filter(pk=self.bache.pk).exists())


class ReporteConCategoriaDesactivadaTests(CategoriasTestCase):
    """La cola sin conexión manda `creado_en`: un reporte guardado antes de desactivar la
    categoría se acepta; uno nuevo con ella, no (con un mensaje que dice qué hacer)."""

    def desactivar(self, hace=timedelta(0)):
        self.bache.activa = False
        self.bache.save()
        Categoria.objects.filter(pk=self.bache.pk).update(desactivada_en=timezone.now() - hace)

    def test_guardado_antes_de_desactivarla_se_acepta(self):
        guardado = timezone.now() - timedelta(hours=2)
        self.desactivar(hace=timedelta(hours=1))

        respuesta = self.crear(creado_en=guardado.isoformat())

        self.assertEqual(respuesta.status_code, 201, respuesta.content)
        self.assertEqual(Reporte.objects.get().categoria, self.bache)

    def test_nuevo_con_categoria_desactivada_se_rechaza(self):
        self.desactivar(hace=timedelta(hours=1))

        sin_fecha = self.crear()
        despues = self.crear(creado_en=timezone.now().isoformat())

        for respuesta in (sin_fecha, despues):
            self.assertEqual(respuesta.status_code, 400)
            self.assertIn("ya no está disponible", respuesta.json()["categoria"][0])
        self.assertFalse(Reporte.objects.exists())

    def test_fechas_fuera_de_rango_no_cuentan(self):
        self.desactivar(hace=timedelta(hours=1))
        for fecha in (timezone.now() - timedelta(days=40), timezone.now() + timedelta(days=1)):
            with self.subTest(fecha=fecha):
                self.assertEqual(self.crear(creado_en=fecha.isoformat()).status_code, 400)

    def test_categoria_borrada_mensaje_claro(self):
        respuesta = self.crear(categoria="ya-no-existe")
        self.assertEqual(respuesta.status_code, 400)
        self.assertIn("ya no existe", respuesta.json()["categoria"][0])

    def test_editar_conserva_su_categoria_desactivada(self):
        reporte = self.reporte(self.ana)
        self.desactivar()
        self.como(self.ana)

        respuesta = self.client.patch(
            f"/api/reportes/{reporte.pk}/",
            {"descripcion": "Bache aún más profundo frente a la biblioteca."},
            format="multipart",
        )

        self.assertEqual(respuesta.status_code, 200, respuesta.content)
