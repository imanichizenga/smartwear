"""Gunicorn settings for the API (M10 §3). Loaded by infra/systemd/smartwear-api.service:

    gunicorn -c /srv/smartwear/current/infra/gunicorn.conf.py smartwear.asgi:application

Each Uvicorn worker is async (HTTP + websockets on one event loop), so a few workers go a long way: start with
2 × CPU cores and watch the memory (~150–250 MB each). Override with GUNICORN_WORKERS in /etc/smartwear/api.env.
"""
import multiprocessing
import os

bind = os.environ.get("GUNICORN_BIND", "127.0.0.1:8000")
workers = int(os.environ.get("GUNICORN_WORKERS") or max(2, multiprocessing.cpu_count() * 2))
worker_class = "smartwear.workers.SmartWearWorker"
# Websockets live long; an HTTP request that takes longer than this is killed and logged.
timeout = int(os.environ.get("GUNICORN_TIMEOUT", "60"))
graceful_timeout = 30  # on reload/stop: finish in-flight requests, then close sockets (the apps reconnect)
keepalive = 5
# Recycle workers now and then so slow leaks never matter.
max_requests = 5000
max_requests_jitter = 500
forwarded_allow_ips = "127.0.0.1,::1"
proxy_allow_ips = "127.0.0.1,::1"
accesslog = "-"  # journald; Django also logs every request as JSON with its request id
errorlog = "-"
loglevel = os.environ.get("LOG_LEVEL", "info").lower()
proc_name = "smartwear-api"
# Imports the app once in the master so workers fork with it loaded (faster restarts, shared memory).
preload_app = False  # Channels/Redis clients must be created per worker, after the fork.
# Gunicorn 27's control socket defaults to ~/.gunicorn; the service user's home is read-only under systemd's
# ProtectHome, so it lives in the service's RuntimeDirectory instead.
_run = os.environ.get("RUNTIME_DIRECTORY", "/run/smartwear")
if os.environ.get("GUNICORN_CONTROL_SOCKET"):
    control_socket = os.environ["GUNICORN_CONTROL_SOCKET"]
elif os.access(_run, os.W_OK):
    control_socket = os.path.join(_run, "gunicorn.ctl")
