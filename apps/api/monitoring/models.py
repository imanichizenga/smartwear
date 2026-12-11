from django.db import models
from django.db.models import Q


class Alert(models.Model):
    """An operational problem the API noticed (M10 §4). One open row per `key`; it is notified when it opens,
    reminded every `monitoring.repeatHours` while open, and resolved when its check passes again."""

    SEVERITIES = [("info", "Info"), ("warning", "Warning"), ("critical", "Critical")]
    STATUSES = [("open", "Open"), ("resolved", "Resolved")]
    key = models.CharField(max_length=80, db_index=True, help_text="e.g. scheduler, queue:media, integration:s3")
    kind = models.CharField(max_length=32, db_index=True)
    severity = models.CharField(max_length=8, choices=SEVERITIES, default="warning")
    title = models.CharField(max_length=200)
    detail = models.TextField(blank=True, default="")
    data = models.JSONField(default=dict, blank=True)
    status = models.CharField(max_length=8, choices=STATUSES, default="open", db_index=True)
    opened_at = models.DateTimeField(auto_now_add=True)
    last_seen_at = models.DateTimeField(auto_now_add=True)
    resolved_at = models.DateTimeField(null=True, blank=True)
    occurrences = models.PositiveIntegerField(default=1)
    notified_at = models.DateTimeField(null=True, blank=True)
    acknowledged_at = models.DateTimeField(null=True, blank=True)
    acknowledged_by = models.ForeignKey("accounts.AdminUser", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")

    class Meta:
        ordering = ["-opened_at"]
        constraints = [models.UniqueConstraint(fields=["key"], condition=Q(status="open"), name="one_open_alert_per_key")]

    def __str__(self) -> str:
        return f"{self.severity} {self.key}: {self.title}"
