from __future__ import annotations

from django.db import models


class LegalAcceptance(models.Model):
    """One person accepting one version of one document (Terms, Privacy Policy, Rider terms), from one app.
    A new version published in Admin → Settings → Legal asks people to accept again on their next open."""

    APPS = [("customer", "Shopping app"), ("rider", "Rider app"), ("web", "Web shop")]

    user = models.ForeignKey("accounts.User", on_delete=models.CASCADE, related_name="legal_acceptances")
    document = models.CharField(max_length=40)
    version = models.PositiveIntegerField()
    app = models.CharField(max_length=10, choices=APPS)
    accepted_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [models.UniqueConstraint(fields=["user", "document", "version"], name="legal_acceptance_once")]
        indexes = [models.Index(fields=["user", "document"])]

    def __str__(self) -> str:
        return f"{self.document} v{self.version} ({self.app})"
