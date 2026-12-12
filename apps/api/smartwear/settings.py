from __future__ import annotations

from pathlib import Path
from urllib.parse import urlparse

from . import env as E

BASE_DIR = Path(__file__).resolve().parent.parent
DEBUG = E.NODE_ENV == "development"
# Django's SECRET_KEY is only used for signing framework internals (not our tokens); derive it from the master key.
SECRET_KEY = "sw-" + E.MASTER_ENCRYPTION_KEY.split(",")[0]
# During a key rotation (new key first, old after it) signatures made with the old key stay valid.
SECRET_KEY_FALLBACKS = ["sw-" + k.strip() for k in E.MASTER_ENCRYPTION_KEY.split(",")[1:] if k.strip()]
APP_ENV = E.APP_ENV
PRODUCTION = APP_ENV == "production"
_LOCAL_HOSTS = ["localhost", "127.0.0.1", "[::1]"]
if E.ALLOWED_HOSTS:
    ALLOWED_HOSTS = [*E.ALLOWED_HOSTS, *_LOCAL_HOSTS]
elif APP_ENV in ("production", "staging"):
    # The API host, plus the web and admin hosts: nginx forwards their same-origin /api/ calls with their own Host.
    ALLOWED_HOSTS = [h for h in [urlparse(u).hostname for u in [E.PUBLIC_API_URL, *E.ADMIN_ORIGINS]] if h] + _LOCAL_HOSTS
else:
    ALLOWED_HOSTS = ["*"]
if PRODUCTION and "*" in ALLOWED_HOSTS:
    raise RuntimeError("ALLOWED_HOSTS may not contain * in production")
CSRF_TRUSTED_ORIGINS = E.ADMIN_ORIGINS

INSTALLED_APPS = [
    "daphne",
    "django.contrib.contenttypes",
    "django.contrib.auth",
    "django.contrib.gis",
    "django.contrib.postgres",
    "django.contrib.staticfiles",
    "rest_framework",
    "drf_spectacular",
    "corsheaders",
    "django_filters",
    "django_celery_beat",
    "channels",
    "core",
    "accounts",
    "catalog",
    "inventory",
    "media",
    "commerce",
    "delivery",
    "marketing",
    "notifications",
    "social",
    "legal",
    "monitoring",
]

MIDDLEWARE = [
    "core.middleware.RequestIdMiddleware",
    "corsheaders.middleware.CorsMiddleware",
    "django.middleware.security.SecurityMiddleware",
    "whitenoise.middleware.WhiteNoiseMiddleware",
    "django.middleware.common.CommonMiddleware",
    "core.middleware.LocaleMiddleware",
    "core.middleware.MaintenanceMiddleware",
]

ROOT_URLCONF = "smartwear.urls"
ASGI_APPLICATION = "smartwear.asgi.application"
WSGI_APPLICATION = "smartwear.wsgi.application"
TEMPLATES = [{"BACKEND": "django.template.backends.django.DjangoTemplates", "DIRS": [BASE_DIR / "templates"], "APP_DIRS": True, "OPTIONS": {"context_processors": []}}]

_db = urlparse(E.DATABASE_URL)
DATABASES = {
    "default": {
        "ENGINE": "django.contrib.gis.db.backends.postgis",
        "NAME": _db.path.lstrip("/"),
        "USER": _db.username,
        "PASSWORD": _db.password,
        "HOST": _db.hostname,
        "PORT": _db.port or 5432,
        "CONN_MAX_AGE": 60,
        "CONN_HEALTH_CHECKS": True,
        "OPTIONS": {"options": "-c search_path=public"},
    }
}
# GDAL 3.8 on Ubuntu 24.04; we never parse untrusted spatial references (points come from validated floats).
SILENCED_SYSTEM_CHECKS = ["gis.W001"]
DEFAULT_AUTO_FIELD = "django.db.models.BigAutoField"
AUTH_USER_MODEL = "accounts.AdminUser"
PASSWORD_HASHERS = ["django.contrib.auth.hashers.Argon2PasswordHasher"]
AUTH_PASSWORD_VALIDATORS = [{"NAME": "django.contrib.auth.password_validation.MinimumLengthValidator", "OPTIONS": {"min_length": 10}}]

CACHES = {"default": {"BACKEND": "django.core.cache.backends.redis.RedisCache", "LOCATION": E.REDIS_URL, "KEY_PREFIX": "sw"}}
# redis-py ≥ 8 reads with a 5 s socket timeout by default, which races channels_redis' 5 s BZPOPMIN and kills idle
# sockets every few seconds ("Timeout reading from …"). Give the layer's reads room above the blocking pop.
CHANNEL_LAYERS = {"default": {"BACKEND": "channels_redis.core.RedisChannelLayer", "CONFIG": {"hosts": [{"address": E.REDIS_URL, "socket_timeout": 20, "socket_connect_timeout": 5, "health_check_interval": 30}], "prefix": "sw:ch"}}}

CELERY_BROKER_URL = E.REDIS_URL
CELERY_RESULT_BACKEND = E.REDIS_URL
CELERY_TASK_DEFAULT_QUEUE = "scheduled"
CELERY_TASK_ROUTES = {
    "media.tasks.*": {"queue": "media"},
    "notifications.tasks.*": {"queue": "notifications"},
    "delivery.tasks.*": {"queue": "dispatch"},
    "core.tasks.sms_*": {"queue": "sms"},
}
CELERY_TASK_ACKS_LATE = True
CELERY_WORKER_PREFETCH_MULTIPLIER = 1
CELERY_TASK_TIME_LIMIT = 15 * 60
CELERY_BEAT_SCHEDULER = "django_celery_beat.schedulers:DatabaseScheduler"
CELERY_TIMEZONE = "UTC"

REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": ["accounts.authentication.BearerJWTAuthentication", "accounts.authentication.AdminCookieAuthentication"],
    "DEFAULT_PERMISSION_CLASSES": ["rest_framework.permissions.AllowAny"],
    "DEFAULT_RENDERER_CLASSES": ["rest_framework.renderers.JSONRenderer"],
    "DEFAULT_PARSER_CLASSES": ["rest_framework.parsers.JSONParser"],
    "EXCEPTION_HANDLER": "core.exceptions.exception_handler",
    "DEFAULT_SCHEMA_CLASS": "drf_spectacular.openapi.AutoSchema",
    "DEFAULT_THROTTLE_CLASSES": [],
    "UNAUTHENTICATED_USER": None,
    # `?format=csv` is ours (orders and reports export CSV); DRF would otherwise read it as a renderer and 404.
    "URL_FORMAT_OVERRIDE": None,
}
SPECTACULAR_SETTINGS = {"TITLE": "SmartWear API", "DESCRIPTION": "Fashion & beauty commerce — customers, riders, admin.", "VERSION": "1.0.0", "SERVE_INCLUDE_SCHEMA": False, "SERVE_PERMISSIONS": ["rest_framework.permissions.AllowAny"], "SERVE_AUTHENTICATION": [], "COMPONENT_SPLIT_REQUEST": True}

# Any origin may call the API (mobile, web, tools). Native apps send no Origin at all; browser clients get CORS
# headers for any origin. Cookie auth stays safe: the admin cookie is SameSite=Lax and cookie-authenticated
# writes also require the custom header check in accounts.authentication.
CORS_ALLOW_ALL_ORIGINS = True
CORS_ALLOWED_ORIGINS = E.ADMIN_ORIGINS
CORS_ALLOW_CREDENTIALS = True
CORS_ALLOW_HEADERS = ["accept", "origin", "user-agent", "x-csrftoken", "cache-control", "content-type", "authorization", "x-device-id", "x-requested-with", "x-request-id", "if-none-match", "idempotency-key", "accept-language", "x-app-version"]
CORS_EXPOSE_HEADERS = ["ETag", "X-Request-Id"]
SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")
USE_X_FORWARDED_HOST = True
SESSION_COOKIE_SECURE = not DEBUG
CSRF_COOKIE_SECURE = not DEBUG
SESSION_COOKIE_HTTPONLY = True
# M10 §3 — HTTPS hardening behind nginx (which terminates TLS and sets X-Forwarded-Proto). Health checks from the
# box itself come over plain HTTP, so they're exempt from the redirect.
SECURE_CONTENT_TYPE_NOSNIFF = True
SECURE_REFERRER_POLICY = "strict-origin-when-cross-origin"
SECURE_CROSS_ORIGIN_OPENER_POLICY = "same-origin"
X_FRAME_OPTIONS = "DENY"
if APP_ENV in ("production", "staging"):
    SECURE_SSL_REDIRECT = True
    SECURE_REDIRECT_EXEMPT = [r"^healthz$", r"^readyz", r"^health$", r"^ready$"]
    SECURE_HSTS_SECONDS = E.HSTS_SECONDS
    SECURE_HSTS_INCLUDE_SUBDOMAINS = E.HSTS_SECONDS >= 31536000
    SECURE_HSTS_PRELOAD = E.HSTS_PRELOAD

LANGUAGE_CODE = "en"
TIME_ZONE = "UTC"
USE_I18N = True
USE_TZ = True
STATIC_URL = "static/"
import os as _os  # noqa: E402

STATIC_ROOT = _os.environ.get("STATIC_ROOT") or (BASE_DIR / "staticfiles")
STORAGES = {"staticfiles": {"BACKEND": "whitenoise.storage.CompressedStaticFilesStorage"}}

LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": {"json": {"()": "core.logging.JsonFormatter"}, "pretty": {"format": "%(asctime)s %(levelname)s %(name)s %(message)s", "datefmt": "%H:%M:%S"}},
    "handlers": {"console": {"class": "logging.StreamHandler", "formatter": "pretty" if DEBUG else "json"}},
    "root": {"handlers": ["console"], "level": E.LOG_LEVEL},
    "loggers": {"django.request": {"level": "WARNING"}, "django.db.backends": {"level": "WARNING"}},
}

PUBLIC_API_URL = E.PUBLIC_API_URL
ALLOW_SIMULATION = E.ALLOW_SIMULATION
ADMIN_ORIGINS = E.ADMIN_ORIGINS
MASTER_ENCRYPTION_KEY = E.MASTER_ENCRYPTION_KEY
REDIS_URL = E.REDIS_URL
