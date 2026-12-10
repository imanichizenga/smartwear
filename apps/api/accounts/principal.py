from __future__ import annotations

from dataclasses import dataclass
from typing import Literal


@dataclass
class Principal:
    kind: Literal["customer", "rider", "admin"]
    user: object | None = None  # accounts.User
    admin: object | None = None  # accounts.AdminUser
    session_id: str | None = None
    mfa_passed: bool = True

    @property
    def id(self) -> str:
        obj = self.admin if self.kind == "admin" else self.user
        return str(obj.pk) if obj is not None else ""  # type: ignore[union-attr]

    @property
    def is_authenticated(self) -> bool:
        return True


def app_principal(user, claims: dict) -> Principal:
    """The principal for an app access token. The token's `app` claim decides the kind: rider-app sessions are riders
    (while their rider profile is ACTIVE), everything else is a customer, even for a person who is also a rider.
    Tokens issued before the claim existed are customer sessions."""
    from core.exceptions import ApiError

    if claims.get("app") == "rider":
        rider = getattr(user, "rider", None) if user.is_rider else None
        if rider is None or rider.status != "ACTIVE":
            status = rider.status if rider is not None else "NONE"
            raise ApiError("Your rider account is not active", status_code=403, code="rider_inactive", details={"riderStatus": status})
        return Principal(kind="rider", user=user, session_id=claims["sid"])
    return Principal(kind="customer", user=user, session_id=claims["sid"])
