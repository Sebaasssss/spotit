"""Los administradores creados con `createsuperuser` (is_superuser) pasan a ser superadmins, y el
acceso al admin de Django queda ligado al rol: solo los superadmins lo conservan.

Si después de esto no hay ningún superadmin, el primero se crea con `createsuperuser` (README).
"""

from django.db import migrations


def convertir(apps, schema_editor):
    User = apps.get_model("accounts", "User")
    User.objects.filter(rol="administrador", is_superuser=True).update(rol="superadmin")
    User.objects.filter(rol="superadmin").update(is_staff=True, is_superuser=True)
    User.objects.exclude(rol="superadmin").update(is_staff=False, is_superuser=False)


def revertir(apps, schema_editor):
    User = apps.get_model("accounts", "User")
    User.objects.filter(rol="superadmin").update(rol="administrador")


class Migration(migrations.Migration):
    dependencies = [("accounts", "0002_superadmin_y_bitacora")]

    operations = [migrations.RunPython(convertir, revertir)]
