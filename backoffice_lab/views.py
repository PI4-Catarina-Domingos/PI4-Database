from django.shortcuts import render
from .models import Trabalho, AuditLogPrivacidade

def listar_trabalhos_backoffice(request):
    # Consulta os trabalhos na base de dados PostgreSQL criada no pgAdmin
    trabalhos = Trabalho.id_trabalho.all()
    
    # Consulta os logs de auditoria de privacidade (RGPD)
    logs_privacidade = AuditLogPrivacidade.id_log.all()[:10] # Últimos 10 registos
    
    contexto = {
        'trabalhos': trabalhos,
        'logs_privacidade': logs_privacidade
    }
    return render(request, 'backoffice/listar_trabalhos.html', contexto)