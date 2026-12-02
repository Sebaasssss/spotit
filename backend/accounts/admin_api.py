"""API de gestión de usuarios: /api/admin/usuarios/ (solo superadmin).

- GET    /api/admin/usuarios/?q=&rol=&activo=si|no   lista paginada
- GET    /api/admin/usuarios/<id>/                  detalle con la bitácora
- POST   /api/admin/usuarios/                       crea un administrador
- POST   /api/admin/usuarios/<id>/rol/              {"rol": "..."}
- POST   /api/admin/usuarios/<id>/activo/           {"activo": true|false}

No hay borrado: una cuenta se desactiva. Las reglas viven en accounts/gestion.py.
"""

from django.db.models import Q
from rest_framework import mixins, status, viewsets
from rest_framework.decorators import action
from rest_framework.exceptions import ValidationError
from rest_framework.pagination import PageNumberPagination
from rest_framework.response import Response

from . import gestion
from .admin_serializers import (
    ActivoSerializer,
    CrearAdministradorSerializer,
    RolSerializer,
    UsuarioAdminDetalleSerializer,
    UsuarioAdminSerializer,
)
from .models import Rol, User
from .permissions import IsSuperadmin

Q_MAX = 100
NO_STORE = {"Cache-Control": "no-store"}


class UsuariosPagination(PageNumberPagination):
    page_size = 25
    page_query_param = "page"


class UsuarioAdminViewSet(
    mixins.ListModelMixin,
    mixins.RetrieveModelMixin,
    mixins.CreateModelMixin,
    viewsets.GenericViewSet,
):
    permission_classes = [IsSuperadmin]
    pagination_class = UsuariosPagination

    def get_serializer_class(self):
        if self.action == "retrieve":
            return UsuarioAdminDetalleSerializer
        if self.action == "create":
            return CrearAdministradorSerializer
        return UsuarioAdminSerializer

    def get_queryset(self):
        queryset = User.objects.order_by("-date_joined", "-id")
        if self.action != "list":
            return queryset
        params = self.request.query_params
        q = (params.get("q") or "").strip()
        if len(q) > Q_MAX:
            raise ValidationError({"q": [f"La búsqueda no puede pasar de {Q_MAX} caracteres."]})
        if q:
            queryset = queryset.filter(Q(nombre__icontains=q) | Q(email__icontains=q))
        rol = params.get("rol")
        if rol:
            if rol not in Rol.values:
                raise ValidationError({"rol": ["Rol no válido."]})
            queryset = queryset.filter(rol=rol)
        activo = params.get("activo") or "todos"
        if activo not in ("todos", "si", "no"):
            raise ValidationError({"activo": ["Usa «todos», «si» o «no»."]})
        if activo != "todos":
            queryset = queryset.filter(is_active=activo == "si")
        return queryset

    def list(self, request, *args, **kwargs):
        response = super().list(request, *args, **kwargs)
        response["Cache-Control"] = NO_STORE["Cache-Control"]
        return response

    def retrieve(self, request, *args, **kwargs):
        response = super().retrieve(request, *args, **kwargs)
        response["Cache-Control"] = NO_STORE["Cache-Control"]
        return response

    def create(self, request, *args, **kwargs):
        serializer = CrearAdministradorSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        usuario = gestion.crear_administrador(request.user, **serializer.validated_data)
        return self._respuesta(usuario, status.HTTP_201_CREATED)

    @action(detail=True, methods=["post"])
    def rol(self, request, pk=None):
        serializer = RolSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        return self._aplicar(gestion.cambiar_rol, pk, serializer.validated_data["rol"])

    @action(detail=True, methods=["post"])
    def activo(self, request, pk=None):
        serializer = ActivoSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        return self._aplicar(gestion.cambiar_activo, pk, serializer.validated_data["activo"])

    def _aplicar(self, cambio, pk, valor):
        try:
            objetivo_id = int(pk)
        except (TypeError, ValueError):
            return Response({"detail": "Esa cuenta no existe."}, status=status.HTTP_404_NOT_FOUND)
        try:
            usuario, _ = cambio(self.request.user, objetivo_id, valor)
        except gestion.ReglaDeUsuarios as exc:
            return Response({"detail": exc.mensaje}, status=exc.codigo, headers=NO_STORE)
        return self._respuesta(usuario)

    def _respuesta(self, usuario, codigo=status.HTTP_200_OK):
        data = UsuarioAdminSerializer(usuario, context=self.get_serializer_context()).data
        return Response(data, status=codigo, headers=NO_STORE)
