"""Cambio de contraseña propia: validaciones, sesión actual que sigue abierta y cierre de las
demás (refresh en blacklist, access viejos rechazados, sin gracia para el refresh anterior)."""

from django.core.cache import cache
from rest_framework.test import APIClient, APITestCase

from accounts.models import AccionUsuario, EventoUsuario, User

PASSWORD = "girasol-azul-2026"
NUEVA = "tulipan-rojo-2027"
URL = "/api/me/contrasena/"
COOKIE = "spotit_refresh"


class CambiarContrasenaTests(APITestCase):
    def setUp(self):
        cache.clear()
        self.ana = User.objects.create_user("ana@ejemplo.mx", PASSWORD, nombre="Ana López")

    def entrar(self):
        """Una sesión real (login): cliente con su cookie de refresh y su access."""
        client = APIClient()
        response = client.post(
            "/api/auth/login/", {"email": "ana@ejemplo.mx", "password": PASSWORD}, format="json"
        )
        assert response.status_code == 200, response.content
        client.credentials(HTTP_AUTHORIZATION=f"Bearer {response.json()['access']}")
        return client

    def cambiar(self, client, actual=PASSWORD, nueva=NUEVA, **extra):
        return client.post(URL, {"actual": actual, "nueva": nueva}, format="json", **extra)

    def test_cambia_y_mantiene_esta_sesion(self):
        client = self.entrar()

        response = self.cambiar(client)

        self.assertEqual(response.status_code, 200, response.content)
        self.assertIn("access", response.json())
        self.assertIn(COOKIE, response.cookies)
        self.ana.refresh_from_db()
        self.assertTrue(self.ana.check_password(NUEVA))
        # Esta sesión sigue: el access nuevo sirve y el refresh nuevo renueva.
        client.credentials(HTTP_AUTHORIZATION=f"Bearer {response.json()['access']}")
        self.assertEqual(client.get("/api/me/").status_code, 200)
        self.assertEqual(client.post("/api/auth/refresh/").status_code, 200)
        evento = EventoUsuario.objects.get(usuario=self.ana)
        self.assertEqual((evento.accion, evento.actor), (AccionUsuario.CONTRASENA, self.ana))

    def test_cierra_las_demas_sesiones(self):
        otra = self.entrar()  # p. ej. el teléfono
        esta = self.entrar()

        self.assertEqual(self.cambiar(esta).status_code, 200)

        # El access viejo del otro dispositivo se rechaza ya, sin esperar a que caduque.
        self.assertEqual(otra.get("/api/me/").status_code, 401)
        # Y su refresh no renueva (ni por el periodo de gracia).
        self.assertEqual(otra.post("/api/auth/refresh/").status_code, 401)
        # La contraseña vieja ya no sirve; la nueva sí.
        login = APIClient().post(
            "/api/auth/login/", {"email": "ana@ejemplo.mx", "password": PASSWORD}, format="json"
        )
        self.assertEqual(login.status_code, 401)
        login = APIClient().post(
            "/api/auth/login/", {"email": "ana@ejemplo.mx", "password": NUEVA}, format="json"
        )
        self.assertEqual(login.status_code, 200)

    def test_contrasena_actual_incorrecta(self):
        response = self.cambiar(self.entrar(), actual="no-es-esta-123")

        self.assertEqual(response.status_code, 400)
        self.assertIn("actual", response.json())
        self.ana.refresh_from_db()
        self.assertTrue(self.ana.check_password(PASSWORD))

    def test_validadores_del_registro(self):
        client = self.entrar()
        casos = ["corta", "1234567890123", "password123", "ana@ejemplo.mx1", PASSWORD]
        for nueva in casos:
            with self.subTest(nueva=nueva):
                response = self.cambiar(client, nueva=nueva)
                self.assertEqual(response.status_code, 400)
                self.assertIn("nueva", response.json())
        self.ana.refresh_from_db()
        self.assertTrue(self.ana.check_password(PASSWORD))
        self.assertFalse(EventoUsuario.objects.exists())

    def test_sin_sesion_401(self):
        self.assertEqual(self.cambiar(APIClient()).status_code, 401)

    def test_otro_origen_403(self):
        response = self.cambiar(self.entrar(), HTTP_ORIGIN="https://sitio-malicioso.example")
        self.assertEqual(response.status_code, 403)

    def test_limite_de_intentos(self):
        client = self.entrar()
        codigos = [self.cambiar(client, actual="mal-intento-123").status_code for _ in range(11)]
        self.assertEqual(codigos[:10], [400] * 10)
        self.assertEqual(codigos[10], 429)
