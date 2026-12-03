"""La migración 0003 convierte en superadmins a los administradores con is_superuser y deja el
acceso al admin de Django solo a ellos."""

from django.db import connection
from django.db.migrations.executor import MigrationExecutor
from django.test import TransactionTestCase

ANTES = [("accounts", "0002_superadmin_y_bitacora")]
DESPUES = [("accounts", "0003_superadmins_existentes")]


class MigracionSuperadminTests(TransactionTestCase):
    serialized_rollback = True

    def migrar(self, destino):
        executor = MigrationExecutor(connection)
        executor.loader.build_graph()
        executor.migrate(destino)
        return executor.loader.project_state(destino).apps

    def tearDown(self):
        self.migrar(executor_final())

    def test_convierte_y_ajusta_el_acceso(self):
        apps = self.migrar(ANTES)
        User = apps.get_model("accounts", "User")

        def crear(email, rol, staff, superuser):
            User.objects.create(
                email=email, nombre=email, rol=rol, is_staff=staff, is_superuser=superuser
            )

        crear("cli@ejemplo.mx", "administrador", True, True)  # createsuperuser de antes
        crear("panel@ejemplo.mx", "administrador", True, False)  # admin con is_staff a mano
        crear("ana@ejemplo.mx", "ciudadano", False, False)

        apps = self.migrar(DESPUES)
        User = apps.get_model("accounts", "User")
        filas = {u.email: (u.rol, u.is_staff, u.is_superuser) for u in User.objects.all()}

        self.assertEqual(filas["cli@ejemplo.mx"], ("superadmin", True, True))
        self.assertEqual(filas["panel@ejemplo.mx"], ("administrador", False, False))
        self.assertEqual(filas["ana@ejemplo.mx"], ("ciudadano", False, False))


def executor_final():
    executor = MigrationExecutor(connection)
    executor.loader.build_graph()
    return executor.loader.graph.leaf_nodes()
