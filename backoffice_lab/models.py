"""Modelos de leitura sobre o esquema SQL gerido pelas migrations.

Estas tabelas são criadas pelo runner SQL, por isso o Django não deve gerar
migrations para elas.
"""

from django.db import models


class Clinic(models.Model):
    id = models.UUIDField(primary_key=True)
    name = models.CharField(max_length=200)
    active = models.BooleanField(default=True)

    class Meta:
        managed = False
        db_table = "clinics"
        ordering = ["name"]

    def __str__(self):
        return self.name


class Order(models.Model):
    STATUS_CHOICES = [
        ("Novo", "Novo"),
        ("Por aceitar", "Por aceitar"),
        ("Aceite", "Aceite"),
        ("Em processamento", "Em processamento"),
        ("Concluído", "Concluído"),
    ]

    id = models.UUIDField(primary_key=True)
    clinic = models.ForeignKey(
        Clinic, db_column="clinic_id", null=True, blank=True,
        on_delete=models.DO_NOTHING, related_name="orders",
    )
    doctor_name = models.CharField(max_length=200)
    patient_name = models.CharField(max_length=200)
    created_at = models.DateTimeField()
    status = models.CharField(max_length=30, choices=STATUS_CHOICES, default="Novo")

    class Meta:
        managed = False
        db_table = "orders"
        ordering = ["-created_at", "-id"]

    def __str__(self):
        return f"{self.patient_name} — {self.get_status_display()}"


class Work(models.Model):
    id = models.UUIDField(primary_key=True)
    order = models.ForeignKey(Order, db_column="order_id", on_delete=models.DO_NOTHING, related_name="works")
    position = models.PositiveIntegerField()
    type_name_snapshot = models.CharField(max_length=200)

    class Meta:
        managed = False
        db_table = "works"
        ordering = ["position"]


class WorkStage(models.Model):
    id = models.UUIDField(primary_key=True)
    work = models.ForeignKey(Work, db_column="work_id", on_delete=models.DO_NOTHING, related_name="stages")
    position = models.PositiveIntegerField()
    name_snapshot = models.CharField(max_length=200)

    class Meta:
        managed = False
        db_table = "work_stages"
        ordering = ["position"]
