from django.urls import path
from .views import listar_trabalhos_backoffice

urlpatterns = [
    path('trabalhos/', listar_trabalhos_backoffice, name='lista_trabalhos'),
]