"""Serializers de la gestión de usuarios (solo superadmin) y del cambio de contraseña propia."""

from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from rest_framework import serializers

from .models import EventoUsuario, Rol, User, normalizar_email


def _validar_contrasena(password: str, user: User) -> None:
    """Los mismos validadores que el registro (AUTH_PASSWORD_VALIDATORS)."""
    try:
        validate_password(password, user=user)
    except DjangoValidationError as exc:
        raise serializers.ValidationError(list(exc.messages)) from exc


class UsuarioAdminSerializer(serializers.ModelSerializer):
    activo = serializers.BooleanField(source="is_active", read_only=True)
    es_tu_cuenta = serializers.SerializerMethodField()

    class Meta:
        model = User
        fields = (
            "id",
            "nombre",
            "email",
            "rol",
            "activo",
            "date_joined",
            "last_login",
            "es_tu_cuenta",
        )
        read_only_fields = fields

    def get_es_tu_cuenta(self, obj) -> bool:
        request = self.context.get("request")
        return bool(request and request.user.pk == obj.pk)


class EventoUsuarioSerializer(serializers.ModelSerializer):
    accion_texto = serializers.CharField(source="get_accion_display", read_only=True)
    actor = serializers.SerializerMethodField()

    class Meta:
        model = EventoUsuario
        fields = ("id", "accion", "accion_texto", "antes", "despues", "actor", "creado")
        read_only_fields = fields

    def get_actor(self, obj) -> str | None:
        return obj.actor.nombre if obj.actor else None


class UsuarioAdminDetalleSerializer(UsuarioAdminSerializer):
    eventos = serializers.SerializerMethodField()

    class Meta(UsuarioAdminSerializer.Meta):
        fields = (*UsuarioAdminSerializer.Meta.fields, "eventos")
        read_only_fields = fields

    def get_eventos(self, obj):
        eventos = obj.eventos.select_related("actor")[:50]
        return EventoUsuarioSerializer(eventos, many=True).data


class CrearAdministradorSerializer(serializers.Serializer):
    """Un superadmin crea un administrador. Le pasa la contraseña inicial en persona; el
    administrador la cambia desde «Cambiar contraseña»."""

    email = serializers.EmailField(max_length=254)
    nombre = serializers.CharField(max_length=150, trim_whitespace=True)
    password = serializers.CharField(write_only=True, trim_whitespace=False, max_length=128)

    def validate_email(self, value):
        email = normalizar_email(value)
        if User.objects.filter(email__iexact=email).exists():
            raise serializers.ValidationError("Ya existe una cuenta con este email.")
        return email

    def validate_nombre(self, value):
        if len(value) < 2:
            raise serializers.ValidationError("Escribe el nombre (al menos 2 caracteres).")
        return value

    def validate(self, attrs):
        try:
            _validar_contrasena(
                attrs["password"], User(email=attrs["email"], nombre=attrs["nombre"])
            )
        except serializers.ValidationError as exc:
            raise serializers.ValidationError({"password": exc.detail}) from exc
        return attrs


class RolSerializer(serializers.Serializer):
    rol = serializers.ChoiceField(
        choices=Rol.choices, error_messages={"invalid_choice": "Elige un rol de la lista."}
    )


class ActivoSerializer(serializers.Serializer):
    activo = serializers.BooleanField()


class CambiarContrasenaSerializer(serializers.Serializer):
    actual = serializers.CharField(write_only=True, trim_whitespace=False, max_length=128)
    nueva = serializers.CharField(write_only=True, trim_whitespace=False, max_length=128)

    def validate_actual(self, value):
        if not self.context["request"].user.check_password(value):
            raise serializers.ValidationError("La contraseña actual no es correcta.")
        return value

    def validate(self, attrs):
        if attrs["nueva"] == attrs["actual"]:
            raise serializers.ValidationError(
                {"nueva": ["La contraseña nueva debe ser distinta de la actual."]}
            )
        try:
            _validar_contrasena(attrs["nueva"], self.context["request"].user)
        except serializers.ValidationError as exc:
            raise serializers.ValidationError({"nueva": exc.detail}) from exc
        return attrs
