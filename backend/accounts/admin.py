from django.contrib import admin
from django.contrib.auth.admin import UserAdmin as BaseUserAdmin
from django.contrib.auth.forms import UserChangeForm as BaseUserChangeForm

from .models import EventoUsuario, User


class UserChangeForm(BaseUserChangeForm):
    class Meta:
        model = User
        fields = "__all__"


@admin.register(User)
class UserAdmin(BaseUserAdmin):
    """Consulta de cuentas para superadmins (solo ellos entran al admin de Django).

    Crear administradores, cambiar roles y activar o desactivar cuentas se hace en el panel de
    la app (/admin-panel/usuarios), que aplica las reglas (nunca sin superadmin, nadie se cambia
    a sí mismo) y deja la bitácora. Aquí esos campos son de solo lectura, no se crean cuentas y
    no se borran.
    """

    form = UserChangeForm

    list_display = ("email", "nombre", "rol", "is_active", "date_joined")
    list_filter = ("rol", "is_active")
    search_fields = ("email", "nombre")
    ordering = ("-date_joined",)
    readonly_fields = ("rol", "is_active", "date_joined", "last_login", "sesiones_version")

    fieldsets = (
        (None, {"fields": ("email", "password")}),
        ("Perfil", {"fields": ("nombre", "rol", "is_active")}),
        ("Fechas", {"fields": ("last_login", "date_joined", "sesiones_version")}),
    )

    def has_add_permission(self, request):
        return False

    def has_delete_permission(self, request, obj=None):
        return False


@admin.register(EventoUsuario)
class EventoUsuarioAdmin(admin.ModelAdmin):
    """Bitácora de solo lectura: ni se crea, ni se edita, ni se borra desde aquí."""

    list_display = ("creado", "usuario", "accion", "antes", "despues", "actor")
    list_filter = ("accion",)
    search_fields = ("usuario__email", "actor__email")
    readonly_fields = ("creado", "usuario", "accion", "antes", "despues", "actor")

    def has_add_permission(self, request):
        return False

    def has_change_permission(self, request, obj=None):
        return False

    def has_delete_permission(self, request, obj=None):
        return False
