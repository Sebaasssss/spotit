from django.contrib.auth.base_user import AbstractBaseUser, BaseUserManager
from django.contrib.auth.models import PermissionsMixin
from django.db import models
from django.db.models.functions import Lower
from django.utils import timezone


class Rol(models.TextChoices):
    CIUDADANO = "ciudadano", "Ciudadano"
    ADMINISTRADOR = "administrador", "Administrador"
    # Todo lo del administrador, más los catálogos (categorías) y la gestión de usuarios.
    SUPERADMIN = "superadmin", "Superadministrador"


# Roles con acceso al panel de administración.
ROLES_ADMIN = frozenset({Rol.ADMINISTRADOR, Rol.SUPERADMIN})


def normalizar_email(email: str) -> str:
    return (email or "").strip().lower()


class UserManager(BaseUserManager):
    use_in_migrations = True

    def _create_user(self, email, password, **extra_fields):
        email = normalizar_email(email)
        if not email:
            raise ValueError("El email es obligatorio.")
        user = self.model(email=email, **extra_fields)
        user.set_password(password)
        user.save(using=self._db)
        return user

    def create_user(self, email, password=None, **extra_fields):
        """Crea un ciudadano. Es lo único que puede crear el registro público."""
        extra_fields.setdefault("rol", Rol.CIUDADANO)
        extra_fields.setdefault("is_staff", False)
        extra_fields.setdefault("is_superuser", False)
        return self._create_user(email, password, **extra_fields)

    def create_superuser(self, email, password=None, **extra_fields):
        """Crea un superadmin (lo usa `createsuperuser`): el primero de cada instalación."""
        extra_fields.setdefault("rol", Rol.SUPERADMIN)
        extra_fields.setdefault("is_staff", True)
        extra_fields.setdefault("is_superuser", True)
        if extra_fields["is_staff"] is not True or extra_fields["is_superuser"] is not True:
            raise ValueError("Un superusuario debe tener is_staff=True e is_superuser=True.")
        if extra_fields["rol"] != Rol.SUPERADMIN:
            raise ValueError("Un superusuario debe tener el rol superadmin.")
        return self._create_user(email, password, **extra_fields)

    def get_by_natural_key(self, email):
        return self.get(email__iexact=normalizar_email(email))


class User(AbstractBaseUser, PermissionsMixin):
    """Usuario de SpotIt: inicia sesión con email y tiene un rol.

    `rol` decide los permisos de la API. `is_staff` e `is_superuser` (acceso al admin de
    Django) se derivan del rol al guardar: solo los superadmins entran ahí.
    """

    email = models.EmailField("email", unique=True)
    nombre = models.CharField("nombre", max_length=150)
    rol = models.CharField("rol", max_length=20, choices=Rol.choices, default=Rol.CIUDADANO)
    is_active = models.BooleanField("activo", default=True)
    is_staff = models.BooleanField("acceso al admin", default=False)
    date_joined = models.DateTimeField("fecha de registro", default=timezone.now)
    # Sube al cambiar la contraseña o desactivar la cuenta: los tokens con otra versión (claim
    # `sv`) ya no valen (ver accounts/sesiones.py).
    sesiones_version = models.PositiveIntegerField("versión de sesiones", default=0, editable=False)

    objects = UserManager()

    USERNAME_FIELD = "email"
    EMAIL_FIELD = "email"
    REQUIRED_FIELDS = ["nombre"]

    class Meta:
        verbose_name = "usuario"
        verbose_name_plural = "usuarios"
        ordering = ["-date_joined"]
        constraints = [
            models.UniqueConstraint(Lower("email"), name="accounts_user_email_ci_unique"),
        ]

    def __str__(self):
        return self.email

    def save(self, *args, **kwargs):
        self.email = normalizar_email(self.email)
        # El acceso al admin de Django sigue al rol; nunca se fija por separado.
        self.is_staff = self.is_superuser = self.rol == Rol.SUPERADMIN
        update_fields = kwargs.get("update_fields")
        if update_fields is not None and "rol" in update_fields:
            kwargs["update_fields"] = {*update_fields, "is_staff", "is_superuser"}
        super().save(*args, **kwargs)

    def clean(self):
        super().clean()
        self.email = normalizar_email(self.email)

    @property
    def es_administrador(self) -> bool:
        """Tiene acceso al panel: administrador o superadmin."""
        return self.rol in ROLES_ADMIN

    @property
    def es_superadmin(self) -> bool:
        return self.rol == Rol.SUPERADMIN

    @property
    def es_ciudadano(self) -> bool:
        return self.rol == Rol.CIUDADANO

    def get_full_name(self):
        return self.nombre

    def get_short_name(self):
        return self.nombre.split(" ")[0] if self.nombre else self.email


class AccionUsuario(models.TextChoices):
    CREADO = "creado", "Cuenta creada"
    ROL = "rol", "Cambio de rol"
    ACTIVADO = "activado", "Cuenta activada"
    DESACTIVADO = "desactivado", "Cuenta desactivada"
    CONTRASENA = "contrasena", "Cambio de contraseña"


class BitacoraSoloLectura(Exception):
    """Un evento de la bitácora no se edita ni se borra."""


class EventoUsuario(models.Model):
    """Bitácora de cambios de cuentas: quién cambió qué a quién y cuándo.

    Solo lectura: se crea un registro por cambio y nunca se edita ni se borra (ni por la API
    ni desde el admin de Django). Los valores son el rol o el estado, nunca contraseñas.
    """

    usuario = models.ForeignKey(
        User, verbose_name="usuario", on_delete=models.PROTECT, related_name="eventos"
    )
    actor = models.ForeignKey(
        User,
        verbose_name="hecho por",
        on_delete=models.PROTECT,
        null=True,
        blank=True,
        related_name="eventos_hechos",
    )
    accion = models.CharField("acción", max_length=20, choices=AccionUsuario.choices)
    antes = models.CharField("antes", max_length=40, blank=True)
    despues = models.CharField("después", max_length=40, blank=True)
    creado = models.DateTimeField("fecha", default=timezone.now, editable=False)

    class Meta:
        verbose_name = "evento de usuario"
        verbose_name_plural = "bitácora de usuarios"
        ordering = ["-creado", "-id"]
        indexes = [models.Index(fields=["usuario", "-creado"])]

    def __str__(self):
        return f"{self.get_accion_display()}: {self.usuario} ({self.creado:%Y-%m-%d %H:%M})"

    def save(self, *args, **kwargs):
        if self.pk is not None:
            raise BitacoraSoloLectura("La bitácora es de solo lectura.")
        super().save(*args, **kwargs)

    def delete(self, *args, **kwargs):
        raise BitacoraSoloLectura("La bitácora es de solo lectura.")
