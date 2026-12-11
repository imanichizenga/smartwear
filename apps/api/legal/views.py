"""M10 §2: public legal documents, acceptance, and the public account-deletion request (phone + OTP)."""
from __future__ import annotations

import re

from rest_framework.permissions import AllowAny
from rest_framework.response import Response
from rest_framework.views import APIView

from accounts.permissions import IsAdmin, IsAppUser, require_perm
from core.audit import audit
from core.exceptions import ApiError

from . import documents


def _locale(request) -> str:
    return "sw" if (request.query_params.get("locale") or request.query_params.get("lang") or "").lower().startswith("sw") else "en"


def _app(request) -> str:
    """Rider sessions accept rider documents; customer sessions say whether they are the app or the web shop."""
    p = request.user
    if p.kind == "rider":
        return "rider"
    asked = (request.data.get("app") if hasattr(request, "data") and isinstance(request.data, dict) else None) or request.query_params.get("app")
    return "web" if asked == "web" else "customer"


class LegalIndexView(APIView):
    permission_classes = [AllowAny]
    authentication_classes: list = []

    def get(self, request):
        return Response({"items": documents.index(_locale(request)), "deleteUrl": documents.public_url("delete", _locale(request))})


class LegalDocumentView(APIView):
    permission_classes = [AllowAny]
    authentication_classes: list = []

    def get(self, request, slug: str):
        doc = documents.BY_SLUG.get(slug)
        if doc is None:
            raise ApiError.not_found("Document")
        return Response(documents.document(doc, _locale(request)))


class MyLegalView(APIView):
    """GET: what I've accepted and what's pending (the "We've updated our terms" sheet). POST: accept."""

    permission_classes = [IsAppUser]

    def get(self, request):
        return Response(documents.status(request.user.user, _app(request), _locale(request)))

    def post(self, request):
        keys = request.data.get("documents") if isinstance(request.data, dict) else None
        app = _app(request)
        items = documents.accept(request.user.user, app, keys if isinstance(keys, list) else None)
        audit("legal.accept", "user", request.user.user.id, request=request, user=request.user.user, meta={"app": app, "documents": [i["key"] for i in items]})
        return Response({"items": items, "pending": [i for i in items if i["pending"]]})


class AccountDeletionRequestView(APIView):
    """Public /account/delete, step 1: send a code to the phone number (the Play Console data-deletion URL)."""

    permission_classes = [AllowAny]
    authentication_classes: list = []

    def post(self, request):
        from accounts import otp

        phone = str((request.data or {}).get("phone") or "")
        if not phone.strip():
            raise ApiError.bad_request("Enter your phone number", details={"field": "phone"})
        return Response(otp.request_code(phone, request, purpose="delete_account"))


class AccountDeletionConfirmView(APIView):
    """Step 2: the code proves the number is yours; the account behind it is deleted as Profile → Delete account
    does. Answers the same way whether or not an account existed, once the code is right."""

    permission_classes = [AllowAny]
    authentication_classes: list = []

    def post(self, request):
        from accounts import otp, services
        from accounts.models import User

        d = request.data or {}
        ch = otp.verify_code(str(d.get("phone") or ""), str(d.get("code") or ""), request, purpose="delete_account")
        user = User.objects.filter(phone=ch.phone, deleted_at__isnull=True).first()
        if user is None:
            return Response({"ok": True, "deleted": False})
        if blocked := services.deletion_blocker(user):
            raise ApiError(blocked[1], status_code=409, code=blocked[0])
        services.delete_account(user, request)
        return Response({"ok": True, "deleted": True})


class AdminLegalPreviewView(APIView):
    """Admin → Settings → Legal: render unsaved Markdown exactly as the public page will (placeholders + sanitiser)."""

    permission_classes = [IsAdmin]

    def post(self, request):
        require_perm(request, "settings.view")
        text = str((request.data or {}).get("markdown") or "")[:60000]
        filled = documents.fill(text)
        unknown = sorted(set(re.findall(r"\{\{(\w+)\}\}", filled)))  # typos such as {{emial}} stay visible
        return Response({"html": documents.to_html(filled), "unknownPlaceholders": unknown})
