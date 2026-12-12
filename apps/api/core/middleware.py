import logging
import re
import time
import uuid

from django.http import JsonResponse

logger = logging.getLogger("smartwear.request")


class RequestIdMiddleware:
    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        rid = request.headers.get("X-Request-Id") or uuid.uuid4().hex
        request.request_id = rid
        t = time.monotonic()
        response = self.get_response(request)
        response["X-Request-Id"] = rid
        logger.info("%s %s → %s", request.method, request.get_full_path(), response.status_code, extra={"request_id": rid, "path": request.path, "status": response.status_code, "duration_ms": round((time.monotonic() - t) * 1000)})
        return response


class LocaleMiddleware:
    """`request.locale` is 'sw' or 'en' from Accept-Language; authenticated users override it later."""

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        al = (request.headers.get("Accept-Language") or "").lower()
        request.locale = "sw" if al.startswith("sw") else "en"
        request.device_id = request.headers.get("X-Device-Id") or None
        return self.get_response(request)


class MaintenanceMiddleware:
    """M10 §6: during maintenance (Admin → Settings → Features → maintenanceMode) shopping pauses calmly: new carts,
    checkout and orders answer 503 `maintenance` with the admin's message, while browsing, tracking, riders finishing
    active jobs, payment webhooks, chat and the admin keep working. The apps read the flag from /config/public and
    show their calm screen; this is the server-side guarantee behind it."""

    BLOCKED = re.compile(r"^/v1/(cart(/|$)|checkout/|orders/?$|me/orders/[^/]+/(reorder|pay)/?$|me/wholesale/?$)")

    def __init__(self, get_response):
        self.get_response = get_response

    def __call__(self, request):
        if request.method not in ("GET", "HEAD", "OPTIONS") and self.BLOCKED.match(request.path):
            from core import launch

            on, msg, msg_sw = launch.maintenance()
            if on:
                sw = getattr(request, "locale", "en") == "sw"
                text = (msg_sw if sw else msg) or msg or ("Tunafanya maboresho. Rudi baada ya muda mfupi." if sw else "We're making some improvements. Please check back shortly.")
                r = JsonResponse({"code": "maintenance", "message": text}, status=503)
                r["Retry-After"] = "300"
                return r
        return self.get_response(request)
