"""Builds the Rider app's test fixtures (test/fixtures/*.json) in the exact shape the API returns
(delivery/views.py RiderMeView / RiderHistoryView / RiderJobRouteView, dispatch.job_out), from the customer app's
captured fixtures: the same stores, riders, product photos and config.

    python3 apps/rider/tool/make_fixtures.py
"""
import json
import shutil
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
SRC = HERE.parent / "mobile" / "test" / "fixtures"
OUT = HERE / "test" / "fixtures"
OUT.mkdir(parents=True, exist_ok=True)
(OUT / "media").mkdir(exist_ok=True)


def load(n):
    return json.loads((SRC / f"{n}.json").read_text())


config = load("config")
config["riderApp"] = {
    "playStoreUrl": "https://play.google.com/store/apps/details?id=tz.co.roomofjeans.rider", "appStoreUrl": "", "minVersion": "", "latestVersion": "1.0.0",
    "supportPhone": "+255754100000", "assignmentSound": "chime",
}
products = load("products_women")["items"]
media_index = json.loads((SRC / "media_index.json").read_text())
used = {}



for p in products[:8]:
    url = p["cover"]["url"]
    from urllib.parse import urlparse
    folder = "/".join(urlparse(url).path.split("/")[:-1])
    if folder in media_index:
        used[folder] = media_index[folder]
        shutil.copy(SRC / "media" / media_index[folder], OUT / "media" / media_index[folder])
(OUT / "media_index.json").write_text(json.dumps(used, indent=1))

me = load("rider_me_job")
rider = me["rider"] | {"presence": "ASSIGNED", "ratingCount": 42, "rating": 4.8, "deliveries": 128,
                       "today": {"earnings": 9150, "deliveries": 3, "distanceMeters": 12400, "onlineMinutes": 214},
                       "payout": {"method": "mobile_money", "provider": "M-Pesa", "account": "•••0101"}}
stores = me["stores"]
mlimani = next(s for s in stores if "Mlimani" in s["name"])
masaki = next(s for s in stores if "Masaki" in s["name"])


def item(i, title, options, qty, unit):
    return {"title": title, "options": options, "qty": qty, "unitPrice": unit, "lineTotal": unit * qty, "image": products[i]["cover"]}


def job(jid, status, number, store, drop, area, label, customer, items, method, paid, fee, created, timeline, eta=None, route=None):
    sub = sum(x["lineTotal"] for x in items)
    total = sub + fee
    return {
        "id": jid, "status": status, "orderId": "o-" + jid, "orderNumber": number, "earning": 2586, "currency": "TZS", "distanceMeters": 2714,
        "store": {"id": store["id"], "name": store["name"], "address": "Mlimani City Mall, Sam Nujoma Rd" if store is mlimani else "Haile Selassie Rd, Masaki", "phone": "+255754100002", "location": store["location"]},
        "dropoff": {"location": drop, "label": label, "area": area, "landmark": "Blue gate opposite the Total station", "locationMode": "pin", "locationDetails": None, "deliveryNotes": "Call when you are at the gate"},
        "customer": {"firstName": customer.split(" ")[0], "name": customer, "phone": "+255713000999", "maskedPhone": "+255 71• ••• 999"},
        "payment": {"method": method, "status": "PAID" if paid else "PENDING", "collect": 0 if paid else total},
        "items": items, "totals": {"subtotal": sub, "discount": 0, "deliveryFee": fee, "total": total}, "createdAt": created,
        "route": route, "routeLeg": "to_client" if status in ("PICKED_UP", "EN_ROUTE", "ARRIVED") else "to_store", "etaSeconds": eta, "pinRequired": True,
        "cashConfirmRequired": not paid and method == "CASH_ON_DELIVERY", "photoRequired": False,
        "nextStep": {"ACCEPTED": "STARTED", "STARTED": "AT_STORE", "AT_STORE": "PICKED_UP", "PICKED_UP": "EN_ROUTE", "EN_ROUTE": "ARRIVED", "ARRIVED": "COMPLETED"}.get(status),
        "timeline": timeline, "navigationUrl": f"https://www.google.com/maps/dir/?api=1&destination={drop['lat']},{drop['lng']}&travelmode=driving",
    }


def encode(points):
    out, plat, plng = [], 0, 0
    for lat, lng in points:
        for v, prev in ((round(lat * 1e5), plat), (round(lng * 1e5), plng)):
            d = v - prev
            d = ~(d << 1) if d < 0 else d << 1
            while d >= 0x20:
                out.append(chr((0x20 | (d & 0x1F)) + 63))
                d >>= 5
            out.append(chr(d + 63))
        plat, plng = round(lat * 1e5), round(lng * 1e5)
    return "".join(out)


# A plausible road path Mlimani City → Mikocheni (with corners, not a straight line).
path = [(-6.7722, 39.2213), (-6.7735, 39.2262), (-6.7760, 39.2290), (-6.7748, 39.2335), (-6.7731, 39.2368), (-6.7712, 39.2399)]
t0 = "2026-12-10T08:02:33+00:00"
tl_new = {"accepted": t0, "started": None, "at_store": None, "picked_up": None, "en_route": None, "arrived": None, "completed": None}
tl_route = {"accepted": t0, "started": "2026-12-10T08:04:10+00:00", "at_store": "2026-12-10T08:12:40+00:00", "picked_up": "2026-12-10T08:15:02+00:00", "en_route": "2026-12-10T08:15:05+00:00", "arrived": None, "completed": None}
j_route = job("33628214-76d9-4a11-8dd4-06131d2a3ef1", "EN_ROUTE", "RJ-2322-28", mlimani, {"lat": -6.7712, "lng": 39.2399}, "Mikocheni", "Mikocheni B, Kinondoni", "Neema Mushi",
              [item(0, products[0]["title"], "Size M · Powder blue", 1, 85000), item(5, products[5]["title"], "Size 30 · Indigo", 2, 42000), item(2, products[2]["title"], "Size L", 1, 38000)],
              "CASH_ON_DELIVERY", False, 3000, t0, tl_route, eta=420, route=encode(path))
j_new = job("8a1f2c3d-4e5f-4a6b-9c7d-8e9f0a1b2c3d", "ACCEPTED", "RJ-2322-31", masaki, {"lat": -6.7605, "lng": 39.2701}, "Msasani", "Msasani Peninsula", "Baraka John",
            [item(4, products[4]["title"], "Size S · Olive", 1, 56000)], "MOBILE_MONEY", True, 2500, "2026-12-10T08:20:00+00:00", tl_new)
base = {"rider": rider, "stores": stores, "pendingOffer": None}
(OUT / "rider_me.json").write_text(json.dumps(base | {"jobs": [j_new, j_route], "activeJob": j_route}, indent=1))
(OUT / "rider_me_empty.json").write_text(json.dumps(base | {"rider": rider | {"presence": "IDLE"}, "jobs": [], "activeJob": None}, indent=1))
offline = rider | {"presence": "OFFLINE", "today": {"earnings": 0, "deliveries": 0, "distanceMeters": 0, "onlineMinutes": 0}}
(OUT / "rider_me_offline.json").write_text(json.dumps(base | {"rider": offline, "jobs": [], "activeJob": None}, indent=1))
arrived = j_route | {"status": "ARRIVED", "nextStep": "COMPLETED", "timeline": tl_route | {"arrived": "2026-12-10T08:27:44+00:00"}, "etaSeconds": None}
(OUT / "rider_me_arrived.json").write_text(json.dumps(base | {"jobs": [arrived], "activeJob": arrived}, indent=1))
(OUT / "rider_offer.json").write_text((SRC / "rider_offer.json").read_text())

hist = load("rider_history")
done = {"id": "87359460-c931-4fce-8e6b-155a885de926", "jobId": "87359460-c931-4fce-8e6b-155a885de926", "orderNumber": "RJ-2322-22", "status": "COMPLETED", "store": masaki["name"], "area": "Mikocheni",
        "earning": 3162, "distanceMeters": 4154, "completedAt": "2026-12-10T06:43:30+00:00", "at": "2026-12-10T06:43:30+00:00", "reason": None, "rating": 5, "thumbs": [products[1]["cover"]]}
items = [
    done,
    done | {"id": "a1", "jobId": "a1", "orderNumber": "RJ-2322-19", "area": "Sinza", "store": mlimani["name"], "earning": 2780, "distanceMeters": 3620, "at": "2026-12-10T05:12:00+00:00", "completedAt": "2026-12-10T05:12:00+00:00", "rating": 4},
    {"id": "rel-7", "jobId": None, "orderNumber": "RJ-2322-17", "status": "RELEASED", "store": mlimani["name"], "area": "Kijitonyama", "earning": 0, "distanceMeters": None, "completedAt": None, "at": "2026-12-09T16:40:00+00:00", "reason": "vehicle", "rating": None, "thumbs": []},
    done | {"id": "a2", "jobId": "a2", "orderNumber": "RJ-2322-15", "status": "CANCELLED", "earning": 0, "area": "Oyster Bay", "at": "2026-12-09T11:05:00+00:00", "completedAt": None, "rating": None},
    done | {"id": "a3", "jobId": "a3", "orderNumber": "RJ-2322-11", "area": "Mbezi", "earning": 4210, "distanceMeters": 7800, "at": "2026-12-08T09:30:00+00:00", "completedAt": "2026-12-08T09:30:00+00:00", "rating": None},
]
history = {
    "items": items, "nextCursor": None,
    "week": [{"date": "2026-12-04", "earnings": 6200, "deliveries": 2}, {"date": "2026-12-05", "earnings": 8900, "deliveries": 3}, {"date": "2026-12-07", "earnings": 3100, "deliveries": 1},
             {"date": "2026-12-08", "earnings": 4210, "deliveries": 1}, {"date": "2026-12-09", "earnings": 7400, "deliveries": 2}, {"date": "2026-12-10", "earnings": 9150, "deliveries": 3}],
    "summary": {"today": {"earnings": 9150, "deliveries": 3, "distance": 12400}, "week": {"earnings": 23860, "deliveries": 7, "distance": 31800}, "month": {"earnings": 96400, "deliveries": 31, "distance": 142000}},
    "totals": {"earnings": 312000, "deliveries": 128},
    "ratings": [{"rating": 5, "tags": ["friendly"], "comment": "Fast and very polite, thank you!", "at": "2026-12-10T07:00:00+00:00"}, {"rating": 4, "tags": [], "comment": "Called before arriving — helpful.", "at": "2026-12-09T12:00:00+00:00"}],
    "rating": {"average": 4.8, "count": 42}, "balance": hist["balance"] | {"earned": 96400, "paid": 80000, "unpaid": 16400}, "payouts": hist["payouts"],
}
(OUT / "rider_history.json").write_text(json.dumps(history, indent=1))
detail = j_route | {"status": "COMPLETED", "id": done["id"], "orderNumber": "RJ-2322-22", "earning": 3162, "nextStep": None, "timeline": tl_route | {"arrived": "2026-12-10T06:40:10+00:00", "completed": "2026-12-10T06:43:30+00:00"}}
(OUT / "rider_job_done.json").write_text(json.dumps(detail, indent=1))
pts = []
for a, b in zip(path, path[1:]):
    for k in range(6):
        f = k / 6
        pts.append((a[0] + (b[0] - a[0]) * f, a[1] + (b[1] - a[1]) * f))
pts.append(path[-1])
route = {"points": [{"lat": la, "lng": ln, "heading": 80.0, "speed": 6.2, "at": f"2026-12-10T06:{20 + i // 2:02d}:{(i % 2) * 30:02d}+00:00"} for i, (la, ln) in enumerate(pts)],
         "store": mlimani["location"], "dropoff": {"lat": -6.7712, "lng": 39.2399}}
(OUT / "rider_route.json").write_text(json.dumps(route, indent=1))
docs = {"items": [
    {"id": 1, "kind": "licence", "number": "4821", "expiresAt": "2026-12-28", "verified": True, "media": None},
    {"id": 2, "kind": "insurance", "number": None, "expiresAt": "2026-11-30", "verified": True, "media": None},
    {"id": 3, "kind": "national_id", "number": "7710", "expiresAt": None, "verified": True, "media": None},
]}
(OUT / "rider_documents.json").write_text(json.dumps(docs, indent=1))
(OUT / "config.json").write_text(json.dumps(config, indent=1))
chat = {"thread": {"id": "t-1", "kind": "order", "canReply": True, "customer": {"firstName": "Neema"}}, "items": [
    {"id": 1, "sender": "customer", "body": "Hi! I'm at home, the blue gate.", "at": "2026-12-10T08:20:00+00:00"},
    {"id": 2, "sender": "rider", "body": "Great — I'm 5 minutes away.", "at": "2026-12-10T08:21:00+00:00"}], "nextCursor": None}
(OUT / "chat.json").write_text(json.dumps(chat, indent=1))
print("fixtures →", OUT, "media", len(used))
