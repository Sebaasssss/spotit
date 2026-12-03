"""Cerrar todas las sesiones de una persona (al cambiar su contraseña o desactivar su cuenta).

Un JWT no se puede «borrar» del teléfono que lo tiene, así que hay dos barreras:

1. Versión de sesiones: cada token (refresh y su access) lleva el claim `sv` con
   `User.sesiones_version` del momento en que se emitió. Cerrar las sesiones sube la versión
   y cualquier token con otra versión se rechaza al usarse: los access de 10 minutos que ya
   circulan, los refresh y los reintentos del periodo de gracia (accounts/rotation.py). No
   depende del reloj: un token emitido en el mismo segundo que el cambio también cae.
2. Todos sus refresh pendientes van a la blacklist de simplejwt, como en un logout.

La sesión desde la que se cambia la contraseña sigue abierta: recibe un refresh nuevo, ya con
la versión nueva. Los tokens emitidos antes de que existiera el claim cuentan como versión 0.
"""

from django.db.models import F
from rest_framework_simplejwt.authentication import JWTAuthentication
from rest_framework_simplejwt.exceptions import AuthenticationFailed
from rest_framework_simplejwt.settings import api_settings
from rest_framework_simplejwt.token_blacklist.models import BlacklistedToken, OutstandingToken
from rest_framework_simplejwt.tokens import RefreshToken

CLAIM = "sv"
SESION_CERRADA = "La sesión se cerró en este dispositivo. Inicia sesión de nuevo."


def refresh_para(user) -> RefreshToken:
    """Refresh nuevo con la versión de sesiones actual. Usar siempre en lugar de
    RefreshToken.for_user (el access que sale de él hereda el claim)."""
    token = RefreshToken.for_user(user)
    token[CLAIM] = user.sesiones_version
    # for_user ya anotó el token en OutstandingToken sin el claim: se guarda el que se entrega.
    OutstandingToken.objects.filter(jti=token[api_settings.JTI_CLAIM]).update(token=str(token))
    return token


def cerrar_sesiones(user) -> None:
    """Invalida todos los tokens emitidos hasta ahora para `user`."""
    type(user).objects.filter(pk=user.pk).update(sesiones_version=F("sesiones_version") + 1)
    user.refresh_from_db(fields=["sesiones_version"])
    pendientes = OutstandingToken.objects.filter(user=user, blacklistedtoken__isnull=True)
    BlacklistedToken.objects.bulk_create(
        [BlacklistedToken(token=token) for token in pendientes], ignore_conflicts=True
    )


def token_anterior_al_corte(user, payload) -> bool:
    """True si el token es de una versión de sesiones que ya se cerró."""
    return (payload or {}).get(CLAIM, 0) != user.sesiones_version


class JWTAuthenticationConCorte(JWTAuthentication):
    """JWTAuthentication que además rechaza los access de sesiones ya cerradas."""

    def get_user(self, validated_token):
        user = super().get_user(validated_token)
        if token_anterior_al_corte(user, validated_token.payload):
            raise AuthenticationFailed(SESION_CERRADA, code="sesion_cerrada")
        return user
