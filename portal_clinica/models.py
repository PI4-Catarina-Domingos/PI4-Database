from django.db import models

class Trabalho(models.Model):
    id_trabalho = models.AutoField(primary_key=True)
    tipo_trabalho = models.CharField(max_length=100)
    natureza = models.CharField(max_length=100, blank=True, null=True)
    estado_atual = models.CharField(max_length=50, blank=True, null=True)
    data_limite = models.DateTimeField(blank=True, null=True)

    class Meta:
        db_table = 'trabalho'  # Liga diretamente à tabela 'trabalho' que criaste no pgAdmin

class AuditLogPrivacidade(models.Model):
    id_log = models.AutoField(primary_key=True)
    id_utilizador = models.IntegerField(blank=True, null=True)
    acao = models.CharField(max_length=100)
    recurso_afetado = models.CharField(max_length=100)
    detalhes = models.TextField(blank=True, null=True)
    data_hora = models.DateTimeField(auto_now_add=True)

    class Meta:
        db_table = 'audit_log_privacidade'  # Liga diretamente à tabela de auditoria RGPD