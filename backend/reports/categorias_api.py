"""API del catálogo de categorías: /api/admin/categorias/ (solo superadmin).

- GET    /api/admin/categorias/            todas (activas e inactivas) con su número de reportes
- POST   /api/admin/categorias/            crea; el slug sale del nombre y no cambia nunca
- PATCH  /api/admin/categorias/<id>/       nombre, icono, orden, activa
- DELETE /api/admin/categorias/<id>/       solo si no tiene reportes (si no, 409: desactívala)
- GET    /api/admin/categorias/iconos/     iconos disponibles (reports/iconos_categorias.json)
"""

from django.db import IntegrityError, transaction
from django.db.models import Count, ProtectedError
from rest_framework import serializers, status, viewsets
from rest_framework.decorators import action
from rest_framework.response import Response

from accounts.permissions import IsSuperadmin

from . import iconos
from .models import Categoria, slug_unico

NO_STORE = {"Cache-Control": "no-store"}
CON_REPORTES = (
    "Esta categoría tiene {n} reporte(s) y no se puede borrar. Desactívala: deja de aparecer "
    "en el formulario y los reportes que ya la usan la conservan."
)


class CategoriaAdminSerializer(serializers.ModelSerializer):
    nombre = serializers.CharField(max_length=80, trim_whitespace=True)
    icono = serializers.ChoiceField(
        choices=[],  # se llenan en __init__ desde el JSON
        error_messages={"invalid_choice": "Elige un icono de la lista."},
    )
    num_reportes = serializers.IntegerField(read_only=True)

    class Meta:
        model = Categoria
        fields = ("id", "nombre", "slug", "icono", "orden", "activa", "num_reportes")
        read_only_fields = ("id", "slug", "num_reportes")
        extra_kwargs = {"orden": {"max_value": 9999}}

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.fields["icono"].choices = sorted(iconos.claves())

    def validate_nombre(self, value):
        if len(value) < 2:
            raise serializers.ValidationError("Escribe el nombre (al menos 2 caracteres).")
        repetida = Categoria.objects.filter(nombre__iexact=value)
        if self.instance is not None:
            repetida = repetida.exclude(pk=self.instance.pk)
        if repetida.exists():
            raise serializers.ValidationError("Ya existe una categoría con este nombre.")
        return value

    def create(self, validated_data):
        # Dos altas simultáneas con el mismo slug: la restricción única rechaza la segunda y
        # se reintenta con el siguiente sufijo.
        for _ in range(5):
            try:
                with transaction.atomic():
                    return Categoria.objects.create(
                        slug=slug_unico(validated_data["nombre"]), **validated_data
                    )
            except IntegrityError:
                continue
        raise serializers.ValidationError({"nombre": ["No se pudo crear; vuelve a intentar."]})


class CategoriaAdminViewSet(viewsets.ModelViewSet):
    permission_classes = [IsSuperadmin]
    serializer_class = CategoriaAdminSerializer
    pagination_class = None
    http_method_names = ["get", "post", "patch", "delete", "head", "options"]

    def get_queryset(self):
        return Categoria.objects.annotate(num_reportes=Count("reportes")).order_by(
            "orden", "nombre"
        )

    def finalize_response(self, request, response, *args, **kwargs):
        response = super().finalize_response(request, response, *args, **kwargs)
        response["Cache-Control"] = NO_STORE["Cache-Control"]
        return response

    def update(self, request, *args, **kwargs):
        response = super().update(request, *args, **kwargs)
        # Devuelve num_reportes también tras editar.
        response.data = self.get_serializer(self.get_queryset().get(pk=kwargs["pk"])).data
        return response

    def create(self, request, *args, **kwargs):
        serializer = self.get_serializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        categoria = serializer.save()
        data = self.get_serializer(self.get_queryset().get(pk=categoria.pk)).data
        return Response(data, status=status.HTTP_201_CREATED)

    def destroy(self, request, *args, **kwargs):
        categoria = self.get_object()
        if categoria.num_reportes:
            return Response(
                {"detail": CON_REPORTES.format(n=categoria.num_reportes)},
                status=status.HTTP_409_CONFLICT,
            )
        try:
            categoria.delete()
        except ProtectedError:
            # Alguien creó un reporte con ella entre la consulta y el borrado.
            return Response(
                {"detail": CON_REPORTES.format(n=categoria.reportes.count())},
                status=status.HTTP_409_CONFLICT,
            )
        return Response(status=status.HTTP_204_NO_CONTENT)

    @action(detail=False, methods=["get"])
    def iconos(self, request):
        return Response(list(iconos.iconos()))
