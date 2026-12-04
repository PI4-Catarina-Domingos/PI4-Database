from django.urls import path

from . import views

app_name = "backoffice"

urlpatterns = [
    path("", views.listar_encomendas, name="lista_encomendas"),
    path("encomendas/<uuid:encomenda_id>/", views.detalhe_encomenda, name="detalhe_encomenda"),
]
