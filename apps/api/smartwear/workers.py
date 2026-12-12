"""Gunicorn worker for production (M10 §3): Uvicorn under Gunicorn's process manager, so the ASGI app keeps
websockets (Channels) while Gunicorn restarts crashed workers and reloads gracefully on SIGHUP.

Django's ASGI handler has no lifespan support, so lifespan is off (no warning per worker). Proxy headers are trusted
only from nginx on the same machine.
"""
from uvicorn.workers import UvicornWorker


class SmartWearWorker(UvicornWorker):
    CONFIG_KWARGS = {
        **UvicornWorker.CONFIG_KWARGS,
        "lifespan": "off",
        "proxy_headers": True,
        "forwarded_allow_ips": "127.0.0.1,::1",
        "ws_ping_interval": 20.0,
        "ws_ping_timeout": 20.0,
        "server_header": False,
    }
