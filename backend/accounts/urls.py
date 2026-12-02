from django.urls import path
from rest_framework.routers import SimpleRouter

from . import views
from .admin_api import UsuarioAdminViewSet

router = SimpleRouter()
router.register("admin/usuarios", UsuarioAdminViewSet, basename="admin-usuario")

urlpatterns = [
    path("auth/register/", views.RegisterView.as_view(), name="auth-register"),
    path("auth/login/", views.LoginView.as_view(), name="auth-login"),
    path("auth/refresh/", views.RefreshView.as_view(), name="auth-refresh"),
    path("auth/logout/", views.LogoutView.as_view(), name="auth-logout"),
    path("me/", views.MeView.as_view(), name="me"),
    path("me/contrasena/", views.CambiarContrasenaView.as_view(), name="me-contrasena"),
    *router.urls,
]
