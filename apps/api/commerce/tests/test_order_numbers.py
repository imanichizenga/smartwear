"""Rebrand: new orders are numbered with Settings → commerce.orderNumberPrefix (default RJ); old SW-… numbers and
payment references keep resolving. Seeded stores are renamed only while they still have their old default name."""
from __future__ import annotations

import importlib
import re

import pytest
from django.apps import apps as django_apps

from catalog.tests.test_products import store
from commerce.models import Order, Payment
from commerce.services import payments
from commerce.services.orders import next_order_number, number_code
from conftest import admin_client
from core import settings_service
from inventory.models import Store

pytestmark = pytest.mark.django_db


def _order(user, number: str, s=None) -> Order:
    return Order.objects.create(number=number, user=user, store=s or store(), currency="TZS", subtotal=1000, total=1000)


def test_new_orders_use_the_prefix_setting():
    assert settings_service.get("commerce").orderNumberPrefix == "RJ"
    assert re.fullmatch(r"RJ-[2-9A-Z]{4}-[2-9A-Z]{2}", next_order_number())
    settings_service.update("commerce", {"orderNumberPrefix": "ROJ"})
    assert next_order_number().startswith("ROJ-")


def test_prefix_is_validated():
    from core.settings_schema import Commerce

    with pytest.raises(ValueError):
        Commerce(orderNumberPrefix="rj-1")


@pytest.mark.parametrize(("text", "code"), [("RJ-7K3M-Q9", "7K3M-Q9"), ("SW-7K3M-Q9", "7K3M-Q9"), ("#rj-7k3m-q9", "7K3M-Q9"), ("7K3MQ9", "7K3M-Q9"), ("Juma", None), ("", None)])
def test_number_code(text, code):
    assert number_code(text) == code


def test_old_and_new_numbers_resolve_in_admin_search(admin_user, customer):
    old, new = _order(customer, "SW-7K3M-Q9"), _order(customer, "RJ-8AB2-C4")
    a = admin_client(admin_user)
    ids = lambda q: {o["id"] for o in a.get("/v1/admin/orders", {"q": q}).json()["items"]}  # noqa: E731
    assert ids("SW-7K3M-Q9") == {str(old.id)}
    assert ids("RJ-7K3M-Q9") == {str(old.id)}  # quoted with the new prefix: still found
    assert ids("7K3M-Q9") == {str(old.id)}
    assert ids("RJ-8AB2-C4") == {str(new.id)}
    assert ids("SW-8AB2-C4") == {str(new.id)}


def test_payment_references_follow_the_number_and_old_ones_still_resolve(customer):
    new = _order(customer, "RJ-8AB2-C4")
    assert re.fullmatch(r"RJ-8AB2C4[0-9A-F]{4}", payments._reference(new))
    old = _order(customer, "SW-7K3M-Q9")
    assert re.fullmatch(r"SW-7K3MQ9[0-9A-F]{4}", payments._reference(old))  # an old order keeps its own prefix
    settings_service.update("payments", {"beemCheckoutReferencePrefix": "ROJPAY"})
    assert payments._reference(new).startswith("ROJPAY-8AB2C4")
    # A reference issued before the rebrand is stored verbatim and looked up exactly.
    p = Payment.objects.create(order=old, method="MOBILE_MONEY", provider="beem_checkout", amount=1000, currency="TZS", reference="SW-7K3MQ9AB12")
    assert Payment.objects.get(reference="SW-7K3MQ9AB12", provider="beem_checkout") == p


def test_store_rename_migration_only_touches_old_default_names():
    mig = importlib.import_module("inventory.migrations.0002_rename_seeded_stores_room_of_jeans")
    a = store()  # code "masaki"
    Store.objects.filter(pk=a.pk).update(name="SmartWear Masaki")
    b = Store.objects.create(code="kariakoo", name="Kariakoo Flagship", address="Msimbazi St", location=a.location)
    c = Store.objects.create(code="mlimani", name="SmartWear Mlimani City", address="Mlimani", location=a.location)
    mig.forwards(django_apps, None)
    names = dict(Store.objects.values_list("code", "name"))
    assert names["masaki"] == "Room Of Jeans · Masaki"
    assert names["mlimani"] == "Room Of Jeans · Mlimani City"
    assert names["kariakoo"] == "Kariakoo Flagship"  # renamed by the owner: left alone
    mig.forwards(django_apps, None)  # idempotent
    assert Store.objects.get(pk=c.pk).name == "Room Of Jeans · Mlimani City"
    mig.backwards(django_apps, None)
    assert Store.objects.get(pk=b.pk).name == "Kariakoo Flagship" and Store.objects.get(pk=c.pk).name == "SmartWear Mlimani City"
