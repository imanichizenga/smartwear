from __future__ import annotations

from django.db import models

from core.models import UUIDModel


class PushToken(models.Model):
    user = models.ForeignKey("accounts.User", null=True, blank=True, on_delete=models.CASCADE, related_name="push_tokens")
    admin = models.ForeignKey("accounts.AdminUser", null=True, blank=True, on_delete=models.CASCADE, related_name="device_push_tokens")
    token = models.CharField(max_length=300, unique=True)
    provider = models.CharField(max_length=8, choices=[("expo", "Expo"), ("fcm", "FCM"), ("apns", "APNs")], default="fcm")
    platform = models.CharField(max_length=8, blank=True, default="")
    device_id = models.CharField(max_length=128, blank=True, default="")
    locale = models.CharField(max_length=5, default="en")
    last_seen_at = models.DateTimeField(auto_now=True)
    disabled_at = models.DateTimeField(null=True, blank=True)
    # Which app registered the token. Rider alerts (assignments, job updates, rider chat) go only to "rider" tokens;
    # shopping pushes (tracking, marketing, products, customer chat) only to "customer" tokens. Admin tokens: "customer".
    app = models.CharField(max_length=8, choices=[("customer", "Customer app"), ("rider", "Rider app")], default="customer", db_index=True)


class Notification(UUIDModel):
    """Inbox entry (order milestones, drops, wishlist price drops)."""

    TYPES = [("order", "Order"), ("drop", "Drop"), ("price_drop", "Price drop"), ("wholesale", "Wholesale"), ("system", "System"), ("chat", "Chat"), ("rider", "Rider")]
    user = models.ForeignKey("accounts.User", on_delete=models.CASCADE, related_name="notifications")
    type = models.CharField(max_length=12, choices=TYPES)
    title = models.CharField(max_length=120)
    body = models.CharField(max_length=480)
    data = models.JSONField(default=dict, blank=True)
    image = models.ForeignKey("media.Media", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    read_at = models.DateTimeField(null=True, blank=True)
    pushed_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        ordering = ["-created_at"]
        indexes = [models.Index(fields=["user", "-created_at"]), models.Index(fields=["user", "read_at"])]


class ChatThread(UUIDModel):
    KINDS = [("support", "Support"), ("order", "Order (customer, rider and staff)")]
    kind = models.CharField(max_length=8, choices=KINDS, default="support")
    user = models.ForeignKey("accounts.User", on_delete=models.CASCADE, related_name="chat_threads")
    order = models.ForeignKey("commerce.Order", null=True, blank=True, on_delete=models.CASCADE, related_name="chat_threads")
    rider = models.ForeignKey("delivery.Rider", null=True, blank=True, on_delete=models.SET_NULL, related_name="chat_threads")
    status = models.CharField(max_length=8, choices=[("open", "Open"), ("pending", "Pending"), ("closed", "Closed")], default="open", db_index=True)
    subject = models.CharField(max_length=120, blank=True, default="")
    assigned_to = models.ForeignKey("accounts.AdminUser", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    last_message_at = models.DateTimeField(null=True, blank=True, db_index=True)
    unread_for_user = models.PositiveIntegerField(default=0)
    unread_for_staff = models.PositiveIntegerField(default=0)
    unread_for_rider = models.PositiveIntegerField(default=0)
    # Read receipts: when each side last read the thread (messages at or before it show as "read").
    user_read_at = models.DateTimeField(null=True, blank=True)
    staff_read_at = models.DateTimeField(null=True, blank=True)
    rider_read_at = models.DateTimeField(null=True, blank=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["order"], condition=models.Q(kind="order"), name="one_order_chat"),
            # Every support conversation belongs to exactly one order.
            models.UniqueConstraint(fields=["order"], condition=models.Q(kind="support", order__isnull=False), name="one_support_chat_per_order"),
        ]

    @property
    def accepts_messages(self) -> bool:
        """Old support threads without an order stay readable but can't receive new messages."""
        return not (self.kind == "support" and self.order_id is None)


class ChatMessage(models.Model):
    SENDERS = [("customer", "Customer"), ("rider", "Rider"), ("staff", "Staff"), ("system", "System")]
    thread = models.ForeignKey(ChatThread, on_delete=models.CASCADE, related_name="messages")
    sender_type = models.CharField(max_length=8, choices=SENDERS)
    sender_user = models.ForeignKey("accounts.User", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    sender_admin = models.ForeignKey("accounts.AdminUser", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    body = models.TextField(max_length=4000, blank=True, default="")
    media = models.ForeignKey("media.Media", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    # text | image | location (data: lat, lng, label) | event (system line; data.event: assigned, started, arrived,
    # delivered, cancelled, joined)
    KINDS = [("text", "Text"), ("image", "Image"), ("location", "Location"), ("event", "Event")]
    kind = models.CharField(max_length=8, choices=KINDS, default="text")
    data = models.JSONField(default=dict, blank=True)
    # Generated by the sender's app: a retried send with the same id returns the same message (optimistic UI).
    client_id = models.CharField(max_length=64, blank=True, default="")
    created_at = models.DateTimeField(auto_now_add=True, db_index=True)

    class Meta:
        ordering = ["created_at", "id"]
        constraints = [models.UniqueConstraint(fields=["thread", "client_id"], condition=~models.Q(client_id=""), name="uniq_chat_client_id")]


class PushOutbox(UUIDModel):
    """Push provider = sandbox: every message that would have left the server, for visual checking in
    Admin → Marketing → Push outbox (campaigns, product pushes, delivery alerts). Nothing is sent."""

    user = models.ForeignKey("accounts.User", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    admin = models.ForeignKey("accounts.AdminUser", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    token = models.ForeignKey(PushToken, null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    # android / ios / web from the token; "none" = the recipient has no registered device (shown so audiences are complete).
    platform = models.CharField(max_length=8, default="none")
    provider = models.CharField(max_length=8, blank=True, default="")
    title = models.CharField(max_length=200)
    body = models.TextField(blank=True, default="")
    image = models.URLField(max_length=1000, blank=True, default="")
    data = models.JSONField(default=dict, blank=True)
    deep_link = models.CharField(max_length=500, blank=True, default="")
    channel = models.CharField(max_length=32, blank=True, default="")
    priority = models.CharField(max_length=8, blank=True, default="")
    # The app the message targets (customer / rider); blank for admin devices.
    app = models.CharField(max_length=8, blank=True, default="")
    # campaign / product / delivery / chat / system — from data["type"].
    source = models.CharField(max_length=24, blank=True, default="system", db_index=True)

    class Meta:
        indexes = [models.Index(fields=["-created_at"], name="push_outbox_recent")]


class Call(UUIDModel):
    """An order call (M7): in-app over the calls provider, or a logged native `tel:` call. One row per attempt;
    the order timeline gets an event when it ends (who, when, how long, in-app or native)."""

    PARTIES = [("customer", "Customer"), ("rider", "Rider"), ("staff", "Staff")]
    STATUSES = [("ringing", "Ringing"), ("accepted", "Accepted"), ("declined", "Declined"), ("missed", "Missed"), ("ended", "Ended"), ("failed", "Failed"), ("native", "Native")]
    order = models.ForeignKey("commerce.Order", on_delete=models.CASCADE, related_name="calls")
    mode = models.CharField(max_length=8, choices=[("in_app", "In-app"), ("native", "Phone call")], default="in_app")
    provider = models.CharField(max_length=12, blank=True, default="")
    room = models.CharField(max_length=64, blank=True, default="")
    status = models.CharField(max_length=10, choices=STATUSES, default="ringing", db_index=True)
    caller = models.CharField(max_length=8, choices=PARTIES)
    callee = models.CharField(max_length=8, choices=PARTIES)
    caller_user = models.ForeignKey("accounts.User", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    caller_admin = models.ForeignKey("accounts.AdminUser", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    callee_user = models.ForeignKey("accounts.User", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    callee_admin = models.ForeignKey("accounts.AdminUser", null=True, blank=True, on_delete=models.SET_NULL, related_name="+")
    accepted_at = models.DateTimeField(null=True, blank=True)
    ended_at = models.DateTimeField(null=True, blank=True)
    end_reason = models.CharField(max_length=32, blank=True, default="")

    class Meta:
        indexes = [models.Index(fields=["order", "-created_at"])]

    @property
    def seconds(self) -> int:
        if not self.accepted_at or not self.ended_at:
            return 0
        return max(0, int((self.ended_at - self.accepted_at).total_seconds()))
