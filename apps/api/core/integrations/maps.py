"""
The one entry point for maps: `maps.get()` returns the active provider module (Admin → Settings → Google Maps →
Provider). Both modules expose the same functions and return shapes:

    configured() · autocomplete() · place_details() · reverse_geocode() · geocode_text() · route()

Provider-independent helpers (distance, Plus Codes, the offline label) are re-exported here.
"""
from __future__ import annotations

from types import ModuleType

from core import settings_service
from core.exceptions import ApiError

from . import google_maps, maps_simulation
from .google_maps import DETOUR_FACTOR, haversine_m, is_plus_code, offline_place, plus_code, short_plus_code  # noqa: F401


def provider() -> str:
    return settings_service.get("maps.google").provider


class _Resilient:
    """Google, with the simulation provider standing in for any call made while that API's circuit breaker is open
    (Maps §7): customers can still search, pin and order; quotes use estimated routes. Anything the simulation
    doesn't offer passes the error on in plain language."""

    module = google_maps

    def __getattr__(self, name: str):
        attr = getattr(google_maps, name)
        if not callable(attr) or name.startswith("_"):
            return attr
        fallback = getattr(maps_simulation, name, None)

        def call(*a, **kw):
            try:
                return attr(*a, **kw)
            except google_maps.CircuitOpen as e:
                if fallback is None:
                    raise ApiError.upstream("Google Maps", f"{e} — try again in a minute.") from e
                return fallback(*a, **kw)

        call.__name__ = name
        return call


_resilient = _Resilient()


def get() -> ModuleType | _Resilient:
    return maps_simulation if provider() == "simulation" else _resilient


def is_simulation() -> bool:
    return provider() == "simulation"
