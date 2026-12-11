"""Milestone 7 — in-app voice calls for an order, with the phone's dialer as the fallback.

Provider (Settings → In-app calls): `disabled` (default) → every call is a native `tel:` call, logged; `livekit` →
the server mints short-lived room tokens (HS256 JWTs signed with the API secret — see LiveKit "Access tokens &
grants") and the apps join over WebRTC. Identities and room names are opaque (no names or phone numbers: LiveKit
logs them). Only participants of an active order can call each other: the customer, the job's rider, and staff.

Signalling rides the realtime socket — `call.ringing`, `call.accepted`, `call.declined`, `call.ended`,
`call.missed` — on each side's own room (`user.<id>` for the customer, `rider.<id>`, `admin.<id>` or `dispatch` for
staff), plus a high-priority push that wakes a device that isn't connected. Every call ends up on the order timeline.
"""
from __future__ import annotations

import time
import uuid
from dataclasses import dataclass
from typing import Any

import httpx
import jwt
from django.db import transaction
from django.utils import timezone

from core import settings_service
from core.brand import brand_name
from core.exceptions import ApiError

from .models import Call
from .realtime import broadcast

PARTIES = ("customer", "rider", "staff")
OPEN = ("ringing", "accepted")


# ------------------------------------------------------------------ LiveKit
def _http_url(api_url: str) -> str:
    u = (api_url or "").strip().rstrip("/")
    if u.startswith("wss://"):
        return "https://" + u[6:]
    if u.startswith("ws://"):
        return "http://" + u[5:]
    return u


def _ws_url(api_url: str) -> str:
    u = (api_url or "").strip().rstrip("/")
    if u.startswith("https://"):
        return "wss://" + u[8:]
    if u.startswith("http://"):
        return "ws://" + u[7:]
    return u


def livekit_token(cfg, *, identity: str, room: str, name: str = "", ttl_seconds: int = 1800, grants: dict | None = None) -> str:
    """A LiveKit access token. Publish/subscribe are set explicitly (LiveKit grants anything a token leaves out)."""
    now = int(time.time())
    video = grants if grants is not None else {"room": room, "roomJoin": True, "canPublish": True, "canSubscribe": True, "canPublishData": True, "canPublishSources": ["microphone"]}
    claims = {"iss": cfg.apiKey, "sub": identity, "nbf": now - 5, "exp": now + ttl_seconds, "video": video, "name": name[:64], "metadata": ""}
    return jwt.encode(claims, cfg.apiSecret, algorithm="HS256")


def livekit_rpc(cfg, method: str, body: dict, *, client: httpx.Client | None = None) -> dict:
    """RoomService over Twirp: POST {host}/twirp/livekit.RoomService/<Method> with a roomCreate token. Twirp errors
    come back as {"code": "...", "msg": "..."} and become one readable sentence."""
    token = livekit_token(cfg, identity="sw-server", room="", ttl_seconds=60, grants={"roomCreate": True, "roomList": True})
    url = f"{_http_url(cfg.apiUrl)}/twirp/livekit.RoomService/{method}"
    c = client or httpx.Client(timeout=10)
    try:
        r = c.post(url, json=body, headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    except httpx.HTTPError as e:
        raise ApiError(f"Can't reach the calls server at {_http_url(cfg.apiUrl)} ({e.__class__.__name__})", status_code=502, code="calls_unreachable") from None
    finally:
        if client is None:
            c.close()
    if r.status_code >= 400:
        try:
            err = r.json()
            msg = f"{err.get('code', r.status_code)}: {err.get('msg') or err.get('message') or r.text[:200]}"
        except ValueError:
            msg = f"HTTP {r.status_code}: {r.text[:200]}"
        if r.status_code in (401, 403):
            msg = f"The API key or secret was refused ({msg})"
        raise ApiError(msg, status_code=502, code="calls_provider_error")
    return r.json() if r.content else {}


def test_calls(params: dict) -> dict:
    """Settings → In-app calls → Test connection: create a room and delete it again."""
    from core.integrations.testers import _check, _result

    cfg = settings_service.get("calls")
    if cfg.provider == "disabled":
        return _result([_check("Provider", False, "Calls are disabled — choose LiveKit, save the URL, key and secret, then test.")])
    if cfg.provider == "agora":
        return _result([_check("Provider", False, "Agora isn't available yet — use LiveKit.")])
    checks = [_check("Settings", bool(cfg.apiUrl and cfg.apiKey and cfg.apiSecret), "URL, API key and API secret are saved" if cfg.apiUrl and cfg.apiKey and cfg.apiSecret else "Save the URL, API key and API secret first")]
    if not checks[0]["ok"]:
        return _result(checks)
    room = f"sw-test-{uuid.uuid4().hex[:12]}"
    try:
        created = livekit_rpc(cfg, "CreateRoom", {"name": room, "empty_timeout": 30})
        checks.append(_check("Create a room", created.get("name") == room, f"Created {room}"))
        livekit_rpc(cfg, "DeleteRoom", {"room": room})
        checks.append(_check("Delete the room", True, "Deleted it again"))
    except ApiError as e:
        checks.append(_check("Room service", False, e.message))
    return _result(checks)


# ------------------------------------------------------------------ who may call whom
@dataclass
class Party:
    role: str
    user: Any = None
    admin: Any = None
    name: str = ""
    phone: str | None = None
    rooms: tuple[str, ...] = ()


def _job(order):
    return getattr(order, "delivery", None)


def active(order) -> bool:
    """Calls exist while the order is live: the rider holds the job, or the order is still being fulfilled."""
    from delivery.state import ORDER_ACTIVE, RIDER_HOLDS

    job = _job(order)
    return (job is not None and job.status in RIDER_HOLDS) or order.status in ORDER_ACTIVE


def _staff_party(order) -> Party:
    from .models import ChatThread

    t = ChatThread.objects.filter(kind="order", order=order).select_related("assigned_to").first()
    admin = t.assigned_to if t and t.assigned_to_id else None
    phone = settings_service.get("branding").supportPhone or None
    return Party("staff", admin=admin, name=f"{(admin.name or '').split(' ')[0]} · {brand_name()}" if admin else brand_name(), phone=phone, rooms=(f"admin.{admin.id}",) if admin else ("dispatch",))


def party(order, role: str) -> Party | None:
    """The person on `role`'s side of this order (None when there is nobody — no rider yet)."""
    from delivery.state import RIDER_HOLDS

    job = _job(order)
    if role == "customer":
        u = order.user
        return Party("customer", user=u, name=(u.display_name or "").split(" ")[0], phone=u.phone or None, rooms=(f"user.{u.id}",))
    if role == "rider":
        if job is None or not job.rider_id or job.status not in RIDER_HOLDS:
            return None
        u = job.rider.user
        return Party("rider", user=u, name=(u.name or "").split(" ")[0], phone=u.phone or None, rooms=(f"rider.{job.rider_id}",))
    if role == "staff":
        return _staff_party(order)
    return None


def role_of(principal, order) -> str | None:
    """The caller's side of this order, or None when they aren't a participant of it."""
    from delivery.state import RIDER_HOLDS

    if principal.kind == "admin":
        a = principal.admin
        return "staff" if a.has_perm_key("dispatch.view") or a.has_perm_key("support.chat") else None
    job = _job(order)
    if principal.kind == "rider":
        return "rider" if job is not None and job.rider_id and job.rider.user_id == principal.user.id and job.status in RIDER_HOLDS else None
    return "customer" if order.user_id == principal.user.id else None


def _identity(call: Call, role: str) -> str:
    return f"{role}-{call.id.hex[:12]}"  # opaque: LiveKit logs identities


def _token_out(cfg, call: Call, role: str, name: str) -> dict:
    return {
        "provider": cfg.provider, "url": _ws_url(cfg.apiUrl), "room": call.room, "identity": _identity(call, role),
        "token": livekit_token(cfg, identity=_identity(call, role), room=call.room, name=name, ttl_seconds=cfg.tokenTtlMinutes * 60),
        "regionHint": cfg.regionHint or None,
    }


def call_out(call: Call, *, viewer: str) -> dict:
    order = call.order
    other = call.callee if viewer == call.caller else call.caller
    p = party(order, other)
    return {
        "id": str(call.id), "orderId": str(order.id), "orderNumber": order.number, "mode": call.mode, "status": call.status,
        "caller": call.caller, "callee": call.callee, "me": viewer,
        "other": {"role": other, "name": p.name if p else "", "phone": p.phone if p and active(order) else None},
        "startedAt": call.created_at.isoformat(), "acceptedAt": call.accepted_at.isoformat() if call.accepted_at else None,
        "endedAt": call.ended_at.isoformat() if call.ended_at else None, "seconds": call.seconds,
        "ringTimeoutSeconds": settings_service.get("calls").ringTimeoutSeconds,
    }


def _signal(call: Call, kind: str, **extra: Any) -> None:
    """Both sides' rooms hear every step (other devices of the callee stop ringing on accept/decline)."""
    order = call.order
    payload = {"type": f"call.{kind}", "callId": str(call.id), "orderId": str(order.id), "orderNumber": order.number, "status": call.status, **extra}
    rooms: list[str] = []
    for role in (call.caller, call.callee):
        p = party(order, role)
        if p:
            rooms += list(p.rooms)
    if call.caller == "staff" and call.caller_admin_id:
        rooms.append(f"admin.{call.caller_admin_id}")
    for room in dict.fromkeys(rooms):
        transaction.on_commit(lambda room=room: broadcast(room, payload))


def _log(call: Call) -> None:
    from commerce.services.orders import add_event

    add_event(
        call.order, "call", actor=call.caller, actor_id=str(call.caller_admin_id or call.caller_user_id or ""),
        data={"callId": str(call.id), "from": call.caller, "to": call.callee, "mode": call.mode, "status": call.status, "seconds": call.seconds, "reason": call.end_reason or None},
    )


def _push(call: Call, p: Party, title: str, body: str, data: dict) -> None:
    from .push import send_to_admin, send_to_user

    def go():
        try:
            if p.admin is not None:
                send_to_admin(p.admin, title, body, data)
            elif p.user is not None:
                send_to_user(p.user, title, body, data, app="rider" if p.role == "rider" else "customer", channel="calls", priority="high")
        except Exception:  # noqa: BLE001 — a failed push never fails the call
            import logging

            logging.getLogger(__name__).warning("call push failed for %s", call.id, exc_info=True)

    transaction.on_commit(go)


# ------------------------------------------------------------------ lifecycle
@transaction.atomic
def start(principal, order, to: str, *, mode: str = "in_app") -> dict:
    me = role_of(principal, order)
    if me is None:
        raise ApiError.not_found("Order")
    if to not in PARTIES or to == me:
        raise ApiError.bad_request("Choose who to call: customer, rider or staff")
    if not active(order):
        raise ApiError.conflict("call_unavailable", "Calls are available while the order is active")
    callee = party(order, to)
    if callee is None:
        raise ApiError.conflict("call_unavailable", "There's no rider on this order yet")
    cfg = settings_service.get("calls")
    native = mode == "native" or cfg.provider != "livekit" or not (cfg.apiUrl and cfg.apiKey and cfg.apiSecret)
    caller = party(order, me)
    common = {
        "order": order, "caller": me, "callee": to,
        "caller_user": principal.user if principal.kind != "admin" else None, "caller_admin": principal.admin if principal.kind == "admin" else None,
        "callee_user": callee.user, "callee_admin": callee.admin,
    }
    if native:
        # The dialer does the call; we only log it. Phone numbers are given only while the order is active.
        call = Call.objects.create(**common, mode="native", status="native", ended_at=timezone.now(), end_reason="native" if mode == "native" else "calls_disabled")
        _log(call)
        return {**call_out(call, viewer=me), "tel": callee.phone, "fallback": mode != "native"}
    call = Call.objects.create(**common, mode="in_app", provider=cfg.provider, room=f"call-{uuid.uuid4().hex}")
    caller_name = caller.name if caller else ""
    _signal(call, "ringing", **{"from": {"role": me, "name": caller_name}, "to": to})
    _push(call, callee, caller_name or brand_name(), f"Calling about order {order.number}", {"type": "call.ringing", "callId": str(call.id), "orderId": str(order.id), "from": me, "name": caller_name})
    from .tasks import call_ring_timeout

    transaction.on_commit(lambda: call_ring_timeout.apply_async((str(call.id),), countdown=cfg.ringTimeoutSeconds))
    return {**call_out(call, viewer=me), "tel": callee.phone, "join": _token_out(cfg, call, me, caller_name)}


def _open_for(principal, call_id) -> tuple[Call, str]:
    call = Call.objects.select_related("order__user", "order__delivery__rider__user").filter(id=call_id).first()
    if call is None:
        raise ApiError.not_found("Call")
    me = role_of(principal, call.order)
    if me not in (call.caller, call.callee):
        raise ApiError.not_found("Call")
    if me == "staff" and call.callee == "staff" and call.callee_admin_id and principal.admin.id != call.callee_admin_id and call.caller != "staff":
        raise ApiError.not_found("Call")
    return call, me


@transaction.atomic
def accept(principal, call_id) -> dict:
    call, me = _open_for(principal, call_id)
    call = Call.objects.select_for_update().get(pk=call.pk)
    if me != call.callee:
        raise ApiError.forbidden("Only the person being called can answer")
    if call.status != "ringing":
        raise ApiError.conflict("call_over", "This call has ended")
    call.status, call.accepted_at = "accepted", timezone.now()
    if me == "staff" and principal.kind == "admin":
        call.callee_admin = principal.admin
    call.save(update_fields=["status", "accepted_at", "callee_admin", "updated_at"])
    cfg = settings_service.get("calls")
    p = party(call.order, me)
    _signal(call, "accepted", by=me)
    return {**call_out(call, viewer=me), "join": _token_out(cfg, call, me, p.name if p else "")}


@transaction.atomic
def finish(principal, call_id, kind: str, reason: str = "") -> dict:
    """decline (callee, while ringing) · end (either side: a caller hanging up while it rings is a missed call) ·
    fail (the app couldn't connect — it falls back to the dialer)."""
    call, me = _open_for(principal, call_id)
    call = Call.objects.select_for_update().get(pk=call.pk)
    if call.status not in OPEN:
        return call_out(call, viewer=me)
    if kind == "decline":
        if me != call.callee or call.status != "ringing":
            raise ApiError.conflict("call_over", "This call can't be declined now")
        call.status = "declined"
    elif kind == "fail":
        call.status, call.end_reason = "failed", (reason or "connect_failed")[:32]
    else:
        call.status = "missed" if call.status == "ringing" else "ended"
        call.end_reason = (reason or ("cancelled" if call.status == "missed" else "hangup"))[:32]
    call.ended_at = timezone.now()
    call.save(update_fields=["status", "ended_at", "end_reason", "updated_at"])
    _signal(call, {"declined": "declined", "missed": "missed"}.get(call.status, "ended"), by=me, seconds=call.seconds)
    if call.status == "missed":
        _missed_push(call)
    _log(call)
    return call_out(call, viewer=me)


def _missed_push(call: Call) -> None:
    callee = party(call.order, call.callee)
    caller = party(call.order, call.caller)
    if callee is not None:
        _push(call, callee, "Missed call", f"{caller.name if caller else brand_name()} · order {call.order.number}", {"type": "call.missed", "callId": str(call.id), "orderId": str(call.order_id)})


@transaction.atomic
def ring_timeout(call_id: str) -> None:
    call = Call.objects.select_for_update().select_related("order").filter(id=call_id, status="ringing").first()
    if call is None:
        return
    # Early runs (eager Celery, clock skew) do nothing: the callers' apps also end an unanswered call themselves.
    if (timezone.now() - call.created_at).total_seconds() < settings_service.get("calls").ringTimeoutSeconds - 1:
        return
    call.status, call.ended_at, call.end_reason = "missed", timezone.now(), "no_answer"
    call.save(update_fields=["status", "ended_at", "end_reason", "updated_at"])
    _signal(call, "missed", by="system", seconds=0)
    _missed_push(call)
    _log(call)
