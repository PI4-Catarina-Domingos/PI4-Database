from django.contrib.auth.decorators import user_passes_test
from django.core.paginator import Paginator
from django.db.models import Prefetch, Q
from django.shortcuts import get_object_or_404, render

from .models import Order, Work, WorkStage


@user_passes_test(lambda user: user.is_staff)
def listar_encomendas(request):
    encomendas = Order.objects.select_related("clinic")
    estado = request.GET.get("estado", "").strip()
    pesquisa = request.GET.get("q", "").strip()

    estados_validos = {value for value, _label in Order.STATUS_CHOICES}
    if estado in estados_validos:
        encomendas = encomendas.filter(status=estado)
    else:
        estado = ""
    if pesquisa:
        encomendas = encomendas.filter(
            Q(patient_name__icontains=pesquisa) | Q(doctor_name__icontains=pesquisa)
        )

    pagina = Paginator(encomendas, 25).get_page(request.GET.get("page"))
    return render(request, "backoffice/listar_encomendas.html", {
        "pagina": pagina,
        "estado": estado,
        "pesquisa": pesquisa,
        "estados": Order.STATUS_CHOICES,
    })


@user_passes_test(lambda user: user.is_staff)
def detalhe_encomenda(request, encomenda_id):
    etapas = WorkStage.objects.order_by("position")
    trabalhos = Work.objects.prefetch_related(Prefetch("stages", queryset=etapas))
    encomenda = get_object_or_404(
        Order.objects.select_related("clinic").prefetch_related(
            Prefetch("works", queryset=trabalhos)
        ),
        pk=encomenda_id,
    )
    return render(request, "backoffice/detalhe_encomenda.html", {"encomenda": encomenda})
