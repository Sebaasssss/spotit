"""Gestión de cuentas por un superadmin: crear administradores, cambiar roles, activar y
desactivar. Cada cambio deja un EventoUsuario en la bitácora.

Reglas (docs/decisiones.md, «SuperAdmin y gestión de usuarios»):
- Nadie cambia su propio rol ni desactiva su propia cuenta.
- Nunca se queda el sistema sin un superadmin activo: no se degrada ni desactiva al último.
- No hay borrado físico: una cuenta se desactiva y conserva sus reportes.

Como solo un superadmin activo puede hacer cambios y nadie se cambia a sí mismo, el sistema
nunca se queda sin superadmin activo. La comprobación del «último superadmin» (409) es una
defensa adicional por si alguna de esas dos reglas cambiara.

Las decisiones se toman con las filas de los superadmins activos bloqueadas
(select_for_update), así dos superadmins que se degradan el uno al otro a la vez no pueden
dejar el sistema sin ninguno: el segundo espera, vuelve a leer y ya no es superadmin.
"""

from django.db import transaction
from rest_framework import status

from .models import AccionUsuario, EventoUsuario, Rol, User
from .sesiones import cerrar_sesiones


class ReglaDeUsuarios(Exception):
    """Un cambio que las reglas no permiten. `codigo` es el status HTTP que debe responder."""

    def __init__(self, mensaje: str, codigo: int = status.HTTP_400_BAD_REQUEST):
        super().__init__(mensaje)
        self.mensaje = mensaje
        self.codigo = codigo


ULTIMO_SUPERADMIN = (
    "Es el último superadministrador activo. Nombra a otro superadministrador antes de hacer "
    "este cambio."
)


def _bloquear(actor_id: int, objetivo_id: int) -> tuple[User, User, int]:
    """Bloquea a los superadmins activos, al actor y al objetivo (en ese orden y por id, para
    que dos cambios simultáneos no se crucen). Devuelve (actor, objetivo, superadmins activos).
    """
    superadmins = list(
        User.objects.select_for_update()
        .filter(rol=Rol.SUPERADMIN, is_active=True)
        .order_by("pk")
        .values_list("pk", flat=True)
    )
    filas = {
        u.pk: u
        for u in User.objects.select_for_update()
        .filter(pk__in={actor_id, objetivo_id})
        .order_by("pk")
    }
    actor = filas.get(actor_id)
    if actor is None or actor.rol != Rol.SUPERADMIN or not actor.is_active:
        # Le quitaron el rol (o la cuenta) mientras tanto.
        raise ReglaDeUsuarios(
            "Ya no tienes permiso para gestionar usuarios.", status.HTTP_403_FORBIDDEN
        )
    objetivo = filas.get(objetivo_id)
    if objetivo is None:
        raise ReglaDeUsuarios("Esa cuenta no existe.", status.HTTP_404_NOT_FOUND)
    return actor, objetivo, len(superadmins)


def _registrar(usuario, actor, accion, antes="", despues=""):
    EventoUsuario.objects.create(
        usuario=usuario, actor=actor, accion=accion, antes=antes, despues=despues
    )


def crear_administrador(actor: User, *, email: str, nombre: str, password: str) -> User:
    with transaction.atomic():
        usuario = User.objects.create_user(
            email=email, nombre=nombre, password=password, rol=Rol.ADMINISTRADOR
        )
        _registrar(usuario, actor, AccionUsuario.CREADO, despues=Rol.ADMINISTRADOR)
    return usuario


def cambiar_rol(actor: User, objetivo_id: int, nuevo: str) -> tuple[User, bool]:
    """Devuelve (usuario, cambió). Pedir el rol que ya tiene no es un error ni deja evento."""
    with transaction.atomic():
        actor, objetivo, superadmins = _bloquear(actor.pk, objetivo_id)
        if objetivo.pk == actor.pk:
            raise ReglaDeUsuarios("No puedes cambiar tu propio rol.")
        if objetivo.rol == nuevo:
            return objetivo, False
        if objetivo.rol == Rol.SUPERADMIN and objetivo.is_active and superadmins <= 1:
            raise ReglaDeUsuarios(ULTIMO_SUPERADMIN, status.HTTP_409_CONFLICT)
        antes = objetivo.rol
        objetivo.rol = nuevo
        objetivo.save(update_fields=["rol"])
        _registrar(objetivo, actor, AccionUsuario.ROL, antes=antes, despues=nuevo)
    return objetivo, True


def cambiar_activo(actor: User, objetivo_id: int, activo: bool) -> tuple[User, bool]:
    """Activa o desactiva. Al desactivar se cierran todas sus sesiones y se quitan sus
    suscripciones a avisos (no vuelve a recibir nada en ningún teléfono)."""
    from avisos.models import SuscripcionPush

    with transaction.atomic():
        actor, objetivo, superadmins = _bloquear(actor.pk, objetivo_id)
        if objetivo.pk == actor.pk:
            raise ReglaDeUsuarios("No puedes desactivar tu propia cuenta.")
        if objetivo.is_active == activo:
            return objetivo, False
        if not activo and objetivo.rol == Rol.SUPERADMIN and superadmins <= 1:
            raise ReglaDeUsuarios(ULTIMO_SUPERADMIN, status.HTTP_409_CONFLICT)
        objetivo.is_active = activo
        objetivo.save(update_fields=["is_active"])
        if not activo:
            cerrar_sesiones(objetivo)
            SuscripcionPush.objects.filter(usuario=objetivo).delete()
        _registrar(
            objetivo,
            actor,
            AccionUsuario.ACTIVADO if activo else AccionUsuario.DESACTIVADO,
            antes="activa" if not activo else "inactiva",
            despues="activa" if activo else "inactiva",
        )
    return objetivo, True


def cambiar_contrasena(usuario: User, nueva: str) -> None:
    """Cambia la contraseña propia y cierra las demás sesiones (la vista entrega una nueva)."""
    with transaction.atomic():
        usuario.set_password(nueva)
        usuario.save(update_fields=["password"])
        cerrar_sesiones(usuario)
        _registrar(usuario, usuario, AccionUsuario.CONTRASENA)
