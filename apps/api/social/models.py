"""Content imported from the business's Instagram, Facebook Page and WhatsApp.

An item is shown through the surfaces the app already has: a story → a StoryItem under the account's system Story,
a clip → a Look in Discover, a post → the Home "posts" section (served straight from here).
"""
from __future__ import annotations

from django.db import models

from core.models import TimeStamped, UUIDModel

PROVIDERS = [("instagram", "Instagram"), ("whatsapp", "WhatsApp"), ("facebook", "Facebook")]


class SocialAccount(UUIDModel):
    provider = models.CharField(max_length=12, choices=PROVIDERS)
    external_id = models.CharField(max_length=64)
    handle = models.CharField(max_length=80, blank=True, default="")
    display_name = models.CharField(max_length=120, blank=True, default="")
    avatar = models.ForeignKey("media.Media", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    avatar_source_url = models.TextField(blank=True, default="")
    last_synced_at = models.DateTimeField(null=True, blank=True)
    last_error = models.TextField(blank=True, default="")

    class Meta:
        constraints = [models.UniqueConstraint(fields=["provider", "external_id"], name="uniq_social_account")]

    def __str__(self) -> str:
        return f"{self.provider}:{self.handle or self.external_id}"


class SocialItem(UUIDModel):
    KINDS = [("story", "Story / status"), ("post", "Post"), ("clip", "Clip")]
    STATUSES = [
        ("processing", "Processing"),  # media still downloading / encoding
        ("pending", "Review"),
        ("live", "Live"),
        ("hidden", "Hidden"),
        ("expired", "Expired"),
        ("deleted", "Deleted"),
        ("failed", "Failed"),
    ]

    provider = models.CharField(max_length=12, choices=PROVIDERS)
    external_id = models.CharField(max_length=128)
    account = models.ForeignKey(SocialAccount, on_delete=models.CASCADE, related_name="items")
    kind = models.CharField(max_length=6, choices=KINDS)
    status = models.CharField(max_length=12, choices=STATUSES, default="processing", db_index=True)
    caption = models.TextField(blank=True, default="")
    caption_override = models.TextField(blank=True, default="", help_text="Admin edit; the original caption is kept")
    permalink = models.URLField(max_length=500, blank=True, default="")
    posted_at = models.DateTimeField(db_index=True)
    expires_at = models.DateTimeField(null=True, blank=True, db_index=True)
    raw = models.JSONField(default=dict, blank=True)
    sender = models.CharField(max_length=40, blank=True, default="", help_text="WhatsApp staff number or user id")
    error = models.TextField(blank=True, default="")
    review_reason = models.CharField(max_length=40, blank=True, default="")
    last_seen_at = models.DateTimeField(null=True, blank=True, help_text="Last time the provider still returned it")

    class Meta:
        constraints = [models.UniqueConstraint(fields=["provider", "external_id"], name="uniq_social_item")]
        indexes = [models.Index(fields=["kind", "status", "-posted_at"])]
        ordering = ["-posted_at"]

    def __str__(self) -> str:
        return f"{self.provider} {self.kind} {self.external_id}"

    @property
    def shown_caption(self) -> str:
        return self.caption_override or self.caption


class SocialItemMedia(models.Model):
    item = models.ForeignKey(SocialItem, on_delete=models.CASCADE, related_name="media")
    media = models.ForeignKey("media.Media", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    sort_order = models.IntegerField(default=0)
    type = models.CharField(max_length=8, default="IMAGE")
    external_id = models.CharField(max_length=128, blank=True, default="")
    source_url = models.TextField(blank=True, default="", help_text="Provider URL it was downloaded from (temporary)")

    class Meta:
        ordering = ["sort_order", "id"]

    def __str__(self) -> str:
        return f"{self.item_id} #{self.sort_order}"


class SocialItemProduct(models.Model):
    SOURCES = [("code", "Product code in caption"), ("manual", "Tagged in Admin")]
    item = models.ForeignKey(SocialItem, on_delete=models.CASCADE, related_name="products")
    product = models.ForeignKey("catalog.Product", on_delete=models.CASCADE, related_name="+")
    source = models.CharField(max_length=8, choices=SOURCES, default="code")
    x = models.FloatField(null=True, blank=True)
    y = models.FloatField(null=True, blank=True)
    sort_order = models.IntegerField(default=0)

    class Meta:
        ordering = ["sort_order", "id"]
        constraints = [models.UniqueConstraint(fields=["item", "product"], name="uniq_social_item_product")]

    def __str__(self) -> str:
        return f"{self.item_id} → {self.product_id}"


class WhatsAppInbound(TimeStamped):
    """Last messages received on the shop's number and what became of them (Admin → Social → WhatsApp)."""

    message_id = models.CharField(max_length=128, unique=True)
    sender = models.CharField(max_length=40)
    type = models.CharField(max_length=16)
    outcome = models.CharField(max_length=24, default="received")
    detail = models.CharField(max_length=300, blank=True, default="")
    item = models.ForeignKey(SocialItem, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")

    class Meta:
        ordering = ["-created_at"]

    def __str__(self) -> str:
        return f"{self.type} {self.outcome}"
