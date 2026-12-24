import os

from django.core.asgi import get_asgi_application

os.environ.setdefault("DJANGO_SETTINGS_MODULE", "smartwear.settings")
django_asgi = get_asgi_application()

from channels.routing import ProtocolTypeRouter, URLRouter  # noqa: E402

from monitoring import sentry, watchdog  # noqa: E402
from notifications.routing import websocket_urlpatterns  # noqa: E402
from notifications.ws_auth import authenticated_websocket  # noqa: E402

sentry.init("api")
watchdog.start()

application = ProtocolTypeRouter(
    {
        "http": django_asgi,
        "websocket": authenticated_websocket(URLRouter(websocket_urlpatterns)),
    }
)
