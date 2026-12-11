"""Milestone 6 — one chat per order, three parties.

The customer and the rider are in the order's thread from assignment; Room Of Jeans staff join it explicitly from
Live Operations or the order page (a "joined" event, and `assigned_to` if nobody owned it). Delivery steps post
system events (assigned, started, arrived, delivered, cancelled) so the conversation reads as the trip. Posting is
open until `delivery.dispatch.chatReadOnlyAfterHours` after the delivery ends; after that the thread is read-only.
A rider reads the thread only while they are the job's rider — a reassigned rider loses it. Support chats
(`kind="support"`) are untouched by any of this.
"""
from __future__ import annotations

from datetime import timedelta
from typing import Any

from django.db import transaction
from django.db.models import F
from django.utils import timezone

from core import settings_service

from .models import ChatMessage, ChatThread
from .realtime import broadcast

# Fallback English text for system events; the apps render their own (localised) line from `data.event`.
EVENT_TEXT = {
    "assigned": "{rider} is delivering this order",
    "started": "{rider} started the delivery",
    "arrived": "{rider} has arrived",
    "delivered": "Delivered",
    "cancelled": "The delivery was cancelled",
    "joined": "{staff} from Room Of Jeans joined the chat",
}
STEP_EVENT = {"ACCEPTED": "assigned", "STARTED": "started", "ARRIVED": "arrived", "COMPLETED": "delivered", "CANCELLED": "cancelled"}


def _first(name: str | None) -> str:
    return (name or "").split(" ")[0]


def staff_can(admin, *, write: bool) -> bool:
    """Support agents and dispatchers can open order chats; dispatchers who can assign may also write in them."""
    return admin.has_perm_key("support.chat") or admin.has_perm_key("dispatch.assign" if write else "dispatch.view")


def window(t: ChatThread) -> dict[str, Any]:
    """Whether the order chat still takes messages, and until when."""
    job = getattr(t.order, "delivery", None) if t.order_id else None
    ended = (job.completed_at or job.cancelled_at) if job else None
    if ended is None:
        return {"open": True, "closesAt": None}
    hours = settings_service.get("delivery.dispatch").chatReadOnlyAfterHours
    closes = ended + timedelta(hours=hours)
    return {"open": timezone.now() < closes, "closesAt": closes.isoformat()}


def rider_may_read(t: ChatThread, user) -> bool:
    """Only the job's current rider: a reassigned (or released) rider no longer sees the conversation."""
    job = getattr(t.order, "delivery", None) if t.order_id else None
    return bool(t.rider_id and job and job.rider_id == t.rider_id and t.rider.user_id == user.id)


def staff_joined(t: ChatThread) -> bool:
    return ChatMessage.objects.filter(thread=t, kind="event", data__event="joined").exists()


def thread_for_order(order, rider=None) -> ChatThread:
    """The order's thread (created on first need); switches to the current rider after a reassignment."""
    t, _ = ChatThread.objects.get_or_create(kind="order", order=order, defaults={"user_id": order.user_id, "rider": rider, "subject": order.number})
    if rider is not None and t.rider_id != rider.id:
        ChatThread.objects.filter(pk=t.pk).update(rider=rider, unread_for_rider=0, rider_read_at=None)
        t.rider, t.unread_for_rider, t.rider_read_at = rider, 0, None
    return t


def system_event(t: ChatThread, event: str, **data: Any) -> ChatMessage:
    """A system line in the thread. It moves the thread's last activity but adds no unread (no badge noise)."""
    from .views import message_out

    body = EVENT_TEXT[event].format(**{"rider": "Your rider", "staff": "Someone", **data})
    m = ChatMessage.objects.create(thread=t, sender_type="system", kind="event", body=body, data={"event": event, **data})
    ChatThread.objects.filter(pk=t.pk).update(last_message_at=m.created_at)
    payload = {"type": "chat.message", "threadId": str(t.id), "message": message_out(m)}
    transaction.on_commit(lambda: broadcast(f"thread.{t.id}", payload))
    return m


def job_event(job, to: str) -> None:
    """Called by the dispatch service on each step that matters to the conversation."""
    event = STEP_EVENT.get(to)
    if event is None:
        return
    if event == "assigned":
        t = thread_for_order(job.order, job.rider)
    else:
        t = ChatThread.objects.filter(kind="order", order_id=job.order_id).first()
        if t is None:
            return
    rider = _first(job.rider.user.name) if job.rider_id else ""
    system_event(t, event, **({"rider": rider} if rider else {}))


def join(t: ChatThread, admin) -> bool:
    """Staff joins the conversation (once per person). Returns True when this call added them."""
    if ChatMessage.objects.filter(thread=t, kind="event", data__event="joined", data__adminId=str(admin.id)).exists():
        return False
    system_event(t, "joined", staff=_first(admin.name), adminId=str(admin.id))
    ChatThread.objects.filter(pk=t.pk, assigned_to__isnull=True).update(assigned_to=admin)
    t.refresh_from_db(fields=["assigned_to", "last_message_at"])
    return True


def unread_on_post(t: ChatThread, sender: str, at) -> dict[str, Any]:
    """Unread counters + the sender's own read mark for a new message in an order thread."""
    staff = 1 if staff_joined(t) else 0
    if sender == "customer":
        return {"unread_for_rider": F("unread_for_rider") + 1, "unread_for_staff": F("unread_for_staff") + staff, "user_read_at": at}
    if sender == "rider":
        return {"unread_for_user": F("unread_for_user") + 1, "unread_for_staff": F("unread_for_staff") + staff, "rider_read_at": at}
    return {"unread_for_user": F("unread_for_user") + 1, "unread_for_rider": F("unread_for_rider") + (1 if t.rider_id else 0), "staff_read_at": at}


def participants(t: ChatThread, *, viewer: str) -> dict[str, Any]:
    """Who is in the conversation, with each party's role (the apps colour the name labels by role)."""
    from core.media_urls import media_out

    staff = [
        {"id": m.data.get("adminId"), "name": m.data.get("staff")}
        for m in ChatMessage.objects.filter(thread=t, kind="event", data__event="joined").order_by("created_at")
    ]
    r = t.rider if t.rider_id else None
    return {
        "customer": {"name": _first(t.user.display_name) if viewer == "rider" else t.user.display_name},
        "rider": {"id": str(r.id), "name": r.user.name, "photo": media_out(r.photo) if r.photo_id else None} if r else None,
        "staff": staff,
    }
