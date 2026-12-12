"""M10 §6 — launch endpoints: funnel events from the apps, the service-area waitlist, Admin → Settings → Launch."""
from __future__ import annotations

import csv
import io

from django.conf import settings
from django.http import HttpResponse
from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.permissions import AdminPerm
from accounts.phone import normalize_phone
from core import funnel, launch, ratelimit, settings_service
from core.audit import client_ip
from core.exceptions import ApiError
from core.models import AreaWaitlist

CONFIRM_PHRASE = "CLEAN DEMO DATA"


class AnalyticsEventsView(APIView):
    """`POST /v1/analytics/events` {events: [{name, platform: app|web}]} — counted per day; nothing about the person."""

    permission_classes = [AllowAny]
    authentication_classes: list = []

    def post(self, request):
        ratelimit.enforce("analytics:ip", client_ip(request) or "", 240, 60)
        d = request.data if isinstance(request.data, dict) else {}
        events = d.get("events") if isinstance(d.get("events"), list) else []
        n = 0
        for e in events[:20]:
            if isinstance(e, dict) and e.get("name") in funnel.CLIENT_EVENTS and e.get("platform") in ("app", "web"):
                funnel.record(e["name"], e["platform"])
                n += 1
        return Response({"accepted": n})


class LaunchNotifyView(APIView):
    """`POST /v1/launch/notify` {phone?, name?, lat, lng, area?} — "tell me when you deliver here"."""

    permission_classes = [AllowAny]

    def post(self, request):
        ratelimit.enforce("waitlist:ip", client_ip(request) or "", 10, 3600, "You're already on the list — we'll let you know.")
        d = request.data if isinstance(request.data, dict) else {}
        user = request.user.user if getattr(request.user, "kind", None) == "customer" else None
        phone = normalize_phone(str(d.get("phone") or "")) if d.get("phone") else (user.phone if user else "")
        if not phone:
            raise ApiError.bad_request("Enter a phone number we can text", details={"field": "phone"})
        try:
            lat, lng = float(d["lat"]), float(d["lng"])
        except (KeyError, TypeError, ValueError) as e:
            raise ApiError.bad_request("Choose where to deliver", details={"field": "location"}) from e
        if not (-90 <= lat <= 90 and -180 <= lng <= 180):
            raise ApiError.bad_request("That location isn't valid", details={"field": "location"})
        area = " ".join(str(d.get("area") or "").split())[:120] or f"{lat:.2f},{lng:.2f}"
        AreaWaitlist.objects.update_or_create(
            phone=phone, area=area,
            defaults={"lat": lat, "lng": lng, "name": str(d.get("name") or (user.name if user else "") or "")[:80], "locale": "sw" if str(d.get("locale")).startswith("sw") else "en"},
        )
        return Response({"ok": True})


def _waitlist_out(w: AreaWaitlist) -> dict:
    return {"phone": w.phone, "name": w.name, "area": w.area, "lat": w.lat, "lng": w.lng, "locale": w.locale, "createdAt": w.created_at.isoformat(), "notifiedAt": w.notified_at.isoformat() if w.notified_at else None}


class AdminLaunchView(APIView):
    """`GET /v1/admin/launch` — environment, demo data still present, the waitlist."""

    permission_classes = [AdminPerm("settings.view")]

    def get(self, request):
        cfg = settings_service.get("launch")
        on, msg, msg_sw = launch.maintenance()
        rows = AreaWaitlist.objects.order_by("-created_at")
        return Response({
            "appEnv": settings.APP_ENV, "demo": launch.demo_data_summary(), "demoCleanedAt": cfg.demoCleanedAt or None,
            "maintenance": {"on": on, "message": msg, "messageSw": msg_sw}, "busy": launch.busy(),
            "waitlist": {"count": rows.count(), "recent": [_waitlist_out(w) for w in rows[:20]]},
        })


class AdminCleanDemoView(APIView):
    """`POST /v1/admin/launch/clean-demo` {confirm: "CLEAN DEMO DATA"} — once, for a staging database going live."""

    permission_classes = [AdminPerm("settings.manage")]

    def post(self, request):
        if (request.data or {}).get("confirm") != CONFIRM_PHRASE:
            raise ApiError.bad_request(f'Type "{CONFIRM_PHRASE}" to confirm')
        admin = getattr(request.user, "admin", None)
        try:
            return Response(launch.clean_demo_data(admin=admin))
        except ValueError as e:
            raise ApiError.conflict("already_cleaned", str(e)) from e


class AdminWaitlistView(APIView):
    """`GET /v1/admin/launch/waitlist[?format=csv]` — everyone waiting for delivery in their area."""

    permission_classes = [AdminPerm("settings.view")]

    def get(self, request):
        rows = [_waitlist_out(w) for w in AreaWaitlist.objects.order_by("-created_at")[:5000]]
        if request.query_params.get("format") == "csv":
            buf = io.StringIO()
            w = csv.DictWriter(buf, fieldnames=["phone", "name", "area", "lat", "lng", "locale", "createdAt", "notifiedAt"])
            w.writeheader()
            w.writerows(rows)
            resp = HttpResponse(buf.getvalue(), content_type="text/csv; charset=utf-8")
            resp["Content-Disposition"] = 'attachment; filename="area-waitlist.csv"'
            return resp
        return Response({"items": rows})
