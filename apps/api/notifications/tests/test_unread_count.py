"""Unread count: cheap endpoint for the Profile tab dot, kept in step over the realtime socket."""
from __future__ import annotations

from unittest import mock

import pytest

from conftest import user_client
from notifications.models import Notification

pytestmark = pytest.mark.django_db


def test_unread_count_and_realtime_push(customer):
    c = user_client(customer)
    assert c.get("/v1/notifications/unread-count").json() == {"unread": 0}
    a = Notification.objects.create(user=customer, type="system", title="A", body="a")
    Notification.objects.create(user=customer, type="system", title="B", body="b")
    assert c.get("/v1/me/notifications/unread-count").json() == {"unread": 2}
    with mock.patch("notifications.views.broadcast") as b:
        assert c.post("/v1/me/notifications", {"ids": [str(a.id)]}, format="json").json()["unread"] == 1
    b.assert_called_once_with(f"user.{customer.id}", {"type": "notifications.unread", "unread": 1})
    assert c.get("/v1/notifications/unread-count").json() == {"unread": 1}


def test_unread_count_requires_sign_in(client):
    assert client.get("/v1/notifications/unread-count").status_code in (401, 403)
