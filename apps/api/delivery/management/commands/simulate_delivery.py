"""
`pnpm simulate:delivery` — one complete delivery, end to end, with fake keys (maps simulation + push sandbox work):

  1. a demo customer orders (cash on delivery) to a real Dar es Salaam place from the simulation gazetteer;
  2. checkout picks the nearest store with stock and names it;
  3. dispatch: in manual mode (or --assign manual) an admin assigns the seeded test rider; otherwise the rider
     takes the offer;
  4. the rider rides to the store, picks up and rides to the customer along the provider's route at a realistic
     speed, sending every fix over the realtime **socket** (`rider.location`, the app's low-latency path) —
     HTTP only if the socket can't connect;
  5. arrives and completes with the delivery PIN.

Watch it live in Admin → Dispatch and on the customer's tracking page while it runs.

  --api URL          API base (default http://localhost:4000)
  --place NAME       gazetteer place to deliver to (default: a random one a store can serve)
  --assign MODE      setting (default: follow Settings → Dispatch mode) | manual | auto
  --transport T      socket (default) | http
  --speed 3.0        playback speed (1.0 = real time at ~25 km/h)
  --seed N           pick the same random place every run
  --e2e-handoff PATH end-to-end tests: after assignment, write the order id plus customer and admin sessions to
                     PATH (JSON), then wait for PATH + ".go" before the rider starts moving

Dev-only, like simulate_rider: sessions are minted without OTP.
"""
from __future__ import annotations

import json
import random
import time
import uuid
from datetime import UTC, datetime

import httpx
from django.core.management.base import CommandError

from core.integrations import maps, maps_simulation

from .simulate_rider import Command as SimulateRider


class Command(SimulateRider):
    help = "Simulate one full delivery: order at a real place → nearest store → assign → ride (socket) → deliver."

    def add_arguments(self, p):
        super().add_arguments(p)
        p.add_argument("--place", default=None)
        p.add_argument("--assign", choices=["setting", "manual", "auto"], default="setting")
        p.add_argument("--transport", choices=["socket", "http"], default="socket")
        p.add_argument("--seed", type=int, default=None)
        p.add_argument("--e2e-handoff", dest="handoff", default=None)

    # ------------------------------------------------------------------ sessions (keep the token for the socket)
    def _session(self, user, device: str, app: str = "customer") -> httpx.Client:
        """A token for `app` (M4 scopes sessions): the rider drives the Rider app's endpoints and socket."""
        from accounts.tokens import start_session

        class Req:
            headers = {"User-Agent": "smartwear-simulator"}
            META = {"REMOTE_ADDR": "127.0.0.1"}
            device_id = device

        tok = start_session(user, Req(), device_id=device, app=app)
        self._tokens = getattr(self, "_tokens", {})
        self._full = getattr(self, "_full", {})
        self._tokens[device] = tok["accessToken"]
        self._full[device] = tok
        return httpx.Client(base_url=self.api, timeout=20, headers={"Authorization": f"Bearer {tok['accessToken']}", "X-Device-Id": device})

    def _admin_session(self) -> httpx.Client:
        from accounts.admin_auth import create_session
        from accounts.models import AdminUser

        admin = AdminUser.objects.filter(is_active=True, role__key="SUPER_ADMIN").order_by("created_at").first() or AdminUser.objects.filter(is_active=True).order_by("created_at").first()
        if admin is None:
            raise CommandError("No admin account — run `pnpm api:seed` first.")

        class Req:
            headers = {"User-Agent": "smartwear-simulator"}
            META = {"REMOTE_ADDR": "127.0.0.1"}

        _s, token = create_session(admin, Req(), mfa_passed=True)
        self._admin_token = token
        self.say(f"admin {admin.name or admin.email} is dispatching")
        return httpx.Client(base_url=self.api, timeout=20, headers={"X-Admin-Session": token})

    # ------------------------------------------------------------------ entry
    def handle(self, *a, **o):
        from django.conf import settings

        from accounts.models import User
        from catalog.seed.catalog import RIDERS
        from core import settings_service

        if not settings.DEBUG and not o["force"]:
            raise CommandError("The simulator mints sessions without OTP. Run it in development (NODE_ENV=development).")
        self.api, self.speed, self.transport = o["api"].rstrip("/"), max(0.25, o["speed"]), o["transport"]
        self.ws = None
        rng = random.Random(o["seed"])  # noqa: S311 — picking a demo place, not a secret
        self.stdout.write(self.style.MIGRATE_HEADING(f"Maps provider: {maps.provider()} · push: {settings_service.get('push').provider} · dispatch: {settings_service.get('delivery.dispatch').mode}"))

        phone = o["phone"] or RIDERS[0]["phone"]
        ruser = User.objects.filter(phone=phone, rider__isnull=False).select_related("rider").first()
        if not ruser:
            raise CommandError(f"No rider with phone {phone}. Run `pnpm api:seed` first.")
        self._release_leftovers(ruser.rider)
        place = self._pick_place(o["place"], rng)
        self.say(f"customer is at {place['name']} ({place['area']}) — {place['lat']:.5f}, {place['lng']:.5f}")

        order = self._order_at(place)
        from commerce.models import Order

        store = Order.objects.select_related("store").get(id=order["id"]).store  # the store checkout chose
        rider = self._session(ruser, "sim-rider", app="rider")
        self.pos = (store.location.y + 0.0035, store.location.x - 0.0025)
        self._ok(rider.post("/v1/rider/presence", json={"online": True, "lat": self.pos[0], "lng": self.pos[1]}))
        self.say(f"{ruser.name} is online near {store.name}")
        self._open_socket()

        manual = o["assign"] == "manual" or (o["assign"] == "setting" and settings_service.get("delivery.dispatch").mode == "manual")
        self.manual = manual
        if manual:
            adm = self._admin_session()
            self._ok(adm.post(f"/v1/admin/orders/{order['id']}/actions", json={"action": "assign", "riderId": str(ruser.rider.id)}))
            self.say(f"admin assigned order {order['number']} to {ruser.name}")
        if o["handoff"]:
            self._handoff(o["handoff"], order, cust_user=User.objects.get(phone="+255713000999"), rider_id=str(ruser.rider.id))
        try:
            self._one_job(rider)
        finally:
            try:
                rider.post("/v1/rider/presence", json={"online": False})
            except httpx.HTTPError:
                pass
            if self.ws is not None:
                self.ws.close()
        self.stdout.write(self.style.SUCCESS(f"Order {order['number']} delivered from {store.name} to {place['name']} ✓"))

    def _release_leftovers(self, rider) -> None:
        """A run that was stopped mid-ride leaves the test rider holding a job, and the rider app resumes the oldest
        job first, so the order placed below would never move. Dev-only: cancel those jobs, as dispatch would."""
        from delivery.models import DeliveryJob
        from delivery.services.dispatch import cancel_job
        from delivery.state import RIDER_HOLDS

        for job in DeliveryJob.objects.filter(rider=rider, status__in=RIDER_HOLDS).select_related("order"):
            cancel_job(job, actor="admin", reason="Left over from an interrupted simulation")
            self.say(f"released {job.order.number}, left over from an interrupted run")

    def _handoff(self, path: str, order: dict, cust_user, rider_id: str) -> None:
        """End-to-end tests open the admin map and the customer's tracking page with these sessions, then say go."""
        from pathlib import Path

        if not getattr(self, "_admin_token", None):
            self._admin_session()
        tok = self._full["sim-customer"]
        data = {"orderId": order["id"], "number": order["number"], "riderId": rider_id, "adminSession": self._admin_token,
                "customer": {"accessToken": tok["accessToken"], "refreshToken": tok.get("refreshToken"), "sessionId": tok.get("sessionId"), "user": {"id": str(cust_user.id), "name": cust_user.name, "phone": cust_user.phone}}}
        go = Path(path + ".go")
        go.unlink(missing_ok=True)
        Path(path).write_text(json.dumps(data))
        self.say(f"handoff written to {path} — waiting for {go.name}")
        deadline = time.monotonic() + 120
        while not go.exists():
            if time.monotonic() > deadline:
                raise CommandError("No go signal within 120 s")
            time.sleep(0.2)
        self.say("go")

    # ------------------------------------------------------------------ order at a gazetteer place
    def _pick_place(self, name: str | None, rng: random.Random):
        from django.contrib.gis.geos import Point
        from django.contrib.gis.measure import D

        from inventory.models import Store

        stores = list(Store.objects.filter(is_active=True, fulfils_delivery=True, location__isnull=False))
        if not stores:
            raise CommandError("No active delivering store — run the seed, or add one in Admin → Stores.")
        if name:
            hits = maps_simulation.autocomplete(name, session_token="", lat=None, lng=None)
            if not hits:
                raise CommandError(f"No gazetteer place matches {name!r}.")
            candidates = [maps_simulation.place_details(hits[0]["placeId"], session_token=None)]
        else:
            candidates = [maps_simulation.place_details(p["id"], session_token=None) for p in maps_simulation.places()]
            rng.shuffle(candidates)
        for p in candidates:
            pt = Point(p["lng"], p["lat"], srid=4326)
            if not any(Store.objects.filter(pk=s.pk, location__distance_lte=(pt, D(m=s.serviceable_radius_m or 15000))).exists() for s in stores):
                continue
            # A real trip, not a doorstep hop: at least 1.2 km from every store (checkout picks which one).
            if name or min(maps.haversine_m((s.location.y, s.location.x), (p["lat"], p["lng"])) for s in stores) > 1200:
                return p
        raise CommandError("No gazetteer place is inside a store's delivery radius — widen a store's radius in Admin → Stores.")

    def _order_at(self, place: dict) -> dict:
        from django.utils import timezone

        from accounts.models import AuthIdentity, User
        from catalog.models import ProductVariant
        from inventory.services import nearest_store_with_stock

        cust, _ = User.objects.get_or_create(phone="+255713000999", defaults={"name": "Demo Customer"})
        if not cust.phone_verified_at:
            cust.phone_verified_at = timezone.now()
            cust.save(update_fields=["phone_verified_at"])
        AuthIdentity.objects.get_or_create(provider="phone", subject=cust.phone, defaults={"user": cust})
        from core import ratelimit

        ratelimit.reset("orders", str(cust.id))  # the demo customer orders on every run; real customers keep the limit
        c = self._session(cust, "sim-customer")
        for v in ProductVariant.objects.filter(product__status="PUBLISHED", inventory__on_hand__gt=2).order_by("?")[:20]:
            if nearest_store_with_stock(place["lat"], place["lng"], [(v, 1)])[0] is not None:
                break
        else:
            raise CommandError("No in-stock product to order — run the seed first.")
        self._ok(c.post("/v1/cart/items", json={"variantId": str(v.id), "qty": 1}))
        q = self._ok(c.post("/v1/checkout/quote", json={"lat": place["lat"], "lng": place["lng"]}))
        if not q.get("canPlace"):
            raise CommandError(f"Checkout blocked: {q.get('problems')}")
        opt = next((x for x in q["options"] if x["kind"] == "standard"), q["options"][0])
        st = q.get("store") or {}
        self.say(f"Delivering from {st.get('name', '?')} — arrives in {opt.get('etaMinMinutes')}–{opt.get('etaMaxMinutes')} min")
        expected = q["cart"]["total"] - next(x["fee"] for x in q["options"] if x["id"] == q["selectedOptionId"]) + opt["fee"]
        o = self._ok(c.post("/v1/orders", json={"lat": place["lat"], "lng": place["lng"], "deliveryOptionId": opt["id"], "expectedTotal": expected, "landmarkNote": f"Simulator · {place['name']}"}, headers={"Idempotency-Key": str(uuid.uuid4())}))
        self.say(f"order {o['number']} placed for {o['total']:,} {o['currency']} (pay on delivery) → black dot at {place['name']}")
        return o

    def _wait_offer(self, rider: httpx.Client) -> dict:
        if getattr(self, "manual", False):  # already assigned by the admin — no offer to wait for
            me = self._ok(rider.get("/v1/rider/me"))
            if me.get("activeJob"):
                return {"job": me["activeJob"]}
        return super()._wait_offer(rider)

    # ------------------------------------------------------------------ location over the socket
    def _open_socket(self) -> None:
        if self.transport != "socket":
            return
        from websockets.sync.client import connect

        url = self.api.replace("https://", "wss://").replace("http://", "ws://") + f"/realtime/?token={self._tokens['sim-rider']}"
        try:
            self.ws = connect(url, open_timeout=5)
            hello = json.loads(self.ws.recv(timeout=5))
            self.say(f"socket connected ({hello.get('type')}: {hello.get('kind')}) — fixes stream over /realtime/")
        except Exception as e:  # noqa: BLE001
            self.ws = None
            self.stdout.write(self.style.WARNING(f"  socket unavailable ({e.__class__.__name__}: {e}) — falling back to HTTP"))

    def _send_fix(self, rider: httpx.Client, fix: dict) -> dict:
        if self.ws is not None:
            try:
                self.ws.send(json.dumps({"type": "rider.location", **fix, "at": datetime.now(UTC).isoformat()}))
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    msg = json.loads(self.ws.recv(timeout=5))
                    if msg.get("type") == "rider.location.ack":
                        if msg.get("ok") is False:
                            self.stdout.write(self.style.WARNING(f"  server rejected a fix: {msg.get('error')}"))
                        return msg
            except Exception as e:  # noqa: BLE001
                self.stdout.write(self.style.WARNING(f"  socket dropped ({e.__class__.__name__}) — continuing over HTTP"))
                self.ws = None
        return self._ok(rider.post("/v1/rider/location", json=fix))

    def _drive(self, rider: httpx.Client, a, b, label: str) -> None:
        from .simulate_rider import bearing, curved, decode_polyline

        rt = maps.get().route(a, b)
        path = decode_polyline(rt["polyline"]) if rt.get("polyline") else curved(a, b)
        src = {"routes": "Google Routes", "simulation": "the simulation provider"}.get(rt.get("source", ""), "an estimated curve")
        self.say(f"riding {label}: {rt['distanceMeters'] / 1000:.1f} km, ~{max(1, rt['durationSeconds'] // 60)} min via {src} ({'socket' if self.ws else 'HTTP'})")
        pts = [path[0]]
        for p0, p1 in zip(path, path[1:], strict=False):
            steps = max(1, int(maps.haversine_m(p0, p1) // 25) + 1)
            pts.extend((p0[0] + (p1[0] - p0[0]) * k / steps, p0[1] + (p1[1] - p0[1]) * k / steps) for k in range(1, steps + 1))
        speed = 7.0  # m/s ≈ 25 km/h in city traffic
        for i in range(1, len(pts)):
            gap = maps.haversine_m(pts[i - 1], pts[i])
            res = self._send_fix(rider, {"lat": round(pts[i][0], 6), "lng": round(pts[i][1], 6), "heading": round(bearing(pts[i - 1], pts[i]), 1), "speed": speed, "accuracy": 6, "battery": 0.74})
            self.pos = pts[i]
            if i % 12 == 0:
                left = maps.haversine_m(pts[i], b)
                self.say(f"  {left / 1000:.2f} km to go · next fix in {res.get('nextIntervalSeconds', 3)}s")
            time.sleep(gap / speed / self.speed)
